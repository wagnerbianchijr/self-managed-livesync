"""Apply indexes command: apply deferred post-data DDL."""

from pathlib import Path
from livesync_py.commands.base import BaseCommand
from livesync_py.core.schema import Schema, SchemaError
from livesync_py.config import DUMP_DIR
from livesync_py.utils.env import EnvManager


class ApplyIndexesCommand(BaseCommand):
    """Apply deferred indexes and constraints after data sync.

    Loads env file → dumps post-data DDL from SOURCE → applies to TARGET
    with timescaledb_pre_restore() and timescaledb_post_restore() hooks
    and harmless-error suppression.
    """

    def add_arguments(self, parser) -> None:
        """Add apply-indexes-specific arguments."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )

    def execute(self, args) -> int:
        """Execute index application.

        Returns:
            0 on success, 1 on failure
        """
        try:
            # Load configuration from env file
            try:
                self.config = EnvManager.load(Path(args.env_file))
            except Exception as e:
                self.die(f"Failed to load env file: {e}")

            self.info("=" * 50)
            self.info("  Apply Deferred Indexes & Constraints")
            self.info("=" * 50)

            # Validate required config
            if not self.config.source:
                self.error("SOURCE not set in env file")
                return 1
            if not self.config.target:
                self.error("TARGET not set in env file")
                return 1
            if not self.config.schemas:
                self.error("SCHEMAS not set in env file")
                return 1

            # Step 1: Dump post-data DDL from SOURCE
            self.info(f"\n[Step 1] Dumping post-data DDL from SOURCE...")
            dump_file = DUMP_DIR / "schemas-post-data.sql"

            try:
                Schema.dump_post_data(
                    self.config.source,
                    dump_file,
                    self.config.schemas,
                )
                self.ok(f"  Dumped to {dump_file}")
            except SchemaError as e:
                self.error(f"Failed to dump post-data DDL: {e}")
                return 1

            # Step 2: Apply indexes on TARGET (includes pre/post-restore hooks)
            self.info(f"\n[Step 2] Applying indexes, constraints, and triggers to TARGET...")
            try:
                Schema.restore_post_data(self.config.target, dump_file)
                self.ok("  Indexes, constraints, and triggers applied")
            except SchemaError as e:
                self.error(f"Failed to apply indexes: {e}")
                return 1

            self.ok("\n" + "=" * 50)
            self.ok("  Indexes Applied Successfully")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Apply indexes failed: {e}")
            return 1
