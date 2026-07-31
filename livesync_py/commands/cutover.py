"""Cutover command: final switchover to TARGET database."""

import time
from pathlib import Path

import psycopg2

from livesync_py.commands.base import BaseCommand
from livesync_py.config import CONTAINER_NAME, DUMP_DIR
from livesync_py.core.database import Database, DatabaseError
from livesync_py.core.docker import Docker, DockerError
from livesync_py.core.postgres_helpers import PGReplicationSlot
from livesync_py.utils.env import EnvManager
from livesync_py.utils.uri import mask_uri


class CutoverError(Exception):
    """Cutover operation failed."""
    pass


class CutoverCommand(BaseCommand):
    """Final switchover: wait for lag, reset sequences, stop container."""

    def add_arguments(self, parser) -> None:
        """Add cutover-specific arguments."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )
        parser.add_argument(
            '--lag-threshold',
            type=str,
            default='1MB',
            help='Replication lag threshold (default: 1MB, e.g., 1MB, 5242880)',
        )
        parser.add_argument(
            '--max-wait',
            type=int,
            default=600,
            help='Maximum time to wait for lag to drop (seconds, default: 600)',
        )
        parser.add_argument(
            '--skip-lag-wait',
            action='store_true',
            help='Skip waiting for replication lag to drop',
        )
        parser.add_argument(
            '--skip-identity-restore',
            action='store_true',
            help='Skip restoring GENERATED ALWAYS on TARGET after cutover',
        )
        parser.add_argument(
            '--yes',
            '-y',
            action='store_true',
            help='Skip confirmation prompt',
        )

    def execute(self, args) -> int:
        """Execute cutover.

        Returns:
            0 on success, 1 on failure
        """
        try:
            # Load configuration from env file
            self.config = EnvManager.load(args.env_file)
        except Exception as e:
            self.die(f"Failed to load env file: {e}")

        self.info("=" * 42)
        self.info("  Live-Sync Cutover")
        self.info("=" * 42)
        self.info(f"SOURCE:        {mask_uri(self.config.source)}")
        self.info(f"TARGET:        {mask_uri(self.config.target)}")
        self.info(f"SUBSCRIPTION:  {self.config.subscription}")
        self.info(f"LAG THRESHOLD: {args.lag_threshold}")
        self.info(f"MAX WAIT:      {args.max_wait}s")

        # Confirm before proceeding
        if not args.yes:
            self.warn("Cutover will reset sequences on TARGET and stop the livesync container.")
            self.warn("Stop application writes to SOURCE before continuing.")
            try:
                confirm = input("Continue? (y/N) ")
                if confirm.lower() != 'y':
                    self.info("Aborted")
                    return 0
            except (EOFError, KeyboardInterrupt):
                self.info("\nAborted")
                return 0

        try:
            # Step 1: Wait for replication lag
            if not args.skip_lag_wait:
                if not self._wait_for_lag(
                    args.lag_threshold,
                    args.max_wait,
                ):
                    return 1

            # Step 2: Run copy-sequences
            if not self._run_copy_sequences():
                return 1

            # Step 3: Stop container
            self._stop_container()

            # Step 4: Restore GENERATED ALWAYS
            if not args.skip_identity_restore:
                self._restore_generated_always()

            self.ok("=" * 42)
            self.ok("  Cutover complete!")
            self.ok("=" * 42)
            self.info("Update your application connection strings to point at TARGET:")
            self.info(f"  {mask_uri(self.config.target)}")

            return 0

        except CutoverError as e:
            self.error(str(e))
            return 1
        except Exception as e:
            self.die(f"Unexpected error during cutover: {e}")

    def _wait_for_lag(self, lag_threshold: str, max_wait: int) -> bool:
        """Wait for replication lag to drop below threshold.

        Args:
            lag_threshold: Threshold as string (e.g., '1MB', '5242880')
            max_wait: Maximum seconds to wait

        Returns:
            True if lag dropped below threshold, False otherwise
        """
        # Convert threshold to bytes
        threshold_bytes = self._to_bytes(lag_threshold)
        if threshold_bytes < 0:
            raise CutoverError(f"Invalid lag threshold: {lag_threshold}")

        self.info(
            f"Waiting for replication lag to drop below {lag_threshold} "
            f"({threshold_bytes} bytes)..."
        )

        interval = 5
        elapsed = 0

        while True:
            # Get current lag
            lag_bytes = self._get_replication_lag()

            if lag_bytes is None:
                self.warn(
                    "No live_sync_* logical replication slot found on SOURCE "
                    "— skipping lag wait"
                )
                return True

            if lag_bytes <= threshold_bytes:
                self.ok(f"Replication lag is {lag_bytes} bytes (threshold {threshold_bytes})")
                return True

            if elapsed >= max_wait:
                self.error(
                    f"Replication lag still {lag_bytes} bytes after {max_wait}s — "
                    f"aborting cutover. Re-run with a larger --max-wait or "
                    f"--skip-lag-wait."
                )
                return False

            self.info(f"  lag={lag_bytes} bytes  elapsed={elapsed}s — sleeping {interval}s")
            time.sleep(interval)
            elapsed += interval

    def _get_replication_lag(self) -> int:
        """Get current replication lag in bytes.

        Returns:
            Lag in bytes, or None if no slot found
        """
        try:
            conn = psycopg2.connect(self.config.source)
            slot = PGReplicationSlot(conn, self.config.subscription)
            lag = slot.get_lag()
            conn.close()

            if lag == -1:
                return None

            return lag
        except psycopg2.Error as e:
            self.warn(f"Failed to query replication lag: {e}")
            return None

    def _to_bytes(self, value: str) -> int:
        """Convert a size string to bytes.

        Examples:
            '1MB' -> 1048576
            '1GB' -> 1073741824
            '1024' -> 1024

        Args:
            value: Size string

        Returns:
            Size in bytes, or -1 if invalid
        """
        value = value.strip().upper()

        # Try direct integer parse
        try:
            return int(value)
        except ValueError:
            pass

        # Parse with unit suffix
        units = {
            'B': 1,
            'KB': 1024,
            'MB': 1024 ** 2,
            'GB': 1024 ** 3,
            'TB': 1024 ** 4,
        }

        for unit, multiplier in units.items():
            if value.endswith(unit):
                try:
                    number = float(value[:-len(unit)])
                    return int(number * multiplier)
                except ValueError:
                    return -1

        return -1

    def _run_copy_sequences(self) -> bool:
        """Run live-sync copy-sequences to reset sequences on TARGET.

        Returns:
            True on success, False on failure
        """
        self.info("Running live-sync copy-sequences to advance sequences on TARGET...")

        try:
            # Run docker command
            Docker.run(
                image=self.config.livesync_image,
                name=f"{CONTAINER_NAME}-copy-sequences",
                network='host',
                detach=False,
                args=[
                    'copy-sequences',
                    '--subscription', self.config.subscription,
                    '--source', self.config.source,
                    '--target', self.config.target,
                ],
            )

            self.ok("Sequences reset on TARGET")
            return True

        except DockerError as e:
            self.error(
                f"live-sync copy-sequences failed. Sequences NOT reset — "
                f"aborting before stopping the container."
            )
            self.error(f"Details: {e}")
            return False

    def _stop_container(self) -> None:
        """Stop the livesync container."""
        self.info(f"Stopping container '{CONTAINER_NAME}'...")
        Docker.stop(CONTAINER_NAME, remove=True)
        self.ok("Container stopped and removed")

    def _restore_generated_always(self) -> None:
        """Restore GENERATED ALWAYS AS IDENTITY columns on TARGET.

        Reads from DUMP_DIR/generated_always.tsv file saved during setup.
        """
        tsv_file = DUMP_DIR / "generated_always.tsv"

        if not tsv_file.exists():
            self.info("No GENERATED ALWAYS columns recorded — nothing to restore")
            return

        if tsv_file.stat().st_size == 0:
            self.info("No GENERATED ALWAYS columns recorded — nothing to restore")
            return

        self.info(f"Restoring GENERATED ALWAYS on TARGET from {tsv_file}...")

        try:
            db = Database(self.config.target, retries=1)
            db.connect()

            restored = 0
            failed = 0

            with open(tsv_file, 'r') as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue

                    parts = line.split('\t')
                    if len(parts) < 3:
                        continue

                    schema_name = parts[0]
                    table_name = parts[1]
                    column_name = parts[2]

                    stmt = (
                        f'ALTER TABLE "{schema_name}"."{table_name}" '
                        f'ALTER COLUMN "{column_name}" SET GENERATED ALWAYS;'
                    )

                    try:
                        db.execute(stmt)
                        restored += 1
                    except DatabaseError as e:
                        self.warn(f"Failed: {stmt}")
                        self.warn(f"  Error: {e}")
                        failed += 1

            db.disconnect()

            self.ok(f"Restored GENERATED ALWAYS on {restored} column(s) on TARGET")
            if failed > 0:
                self.warn(f"Failed to restore {failed} column(s)")

        except Exception as e:
            self.error(f"Failed to restore GENERATED ALWAYS: {e}")
