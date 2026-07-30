"""Verify command: compare data between SOURCE and TARGET."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.verification import Verification, VerificationError
from livesync_py.utils.env import EnvManager


class VerifyCommand(BaseCommand):
    """Verify data consistency between SOURCE and TARGET (row counts and checksums)."""

    def add_arguments(self, parser) -> None:
        """Add verify-specific arguments."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )
        parser.add_argument(
            '--checksum',
            action='store_true',
            help='Enable per-table MD5 checksum comparison',
        )
        parser.add_argument(
            '--checksum-max-rows',
            type=int,
            default=1000000,
            help='Skip checksum for tables with more than N rows (default: 1000000)',
        )

    def execute(self, args) -> int:
        """Verify data.

        Returns:
            0 if verification passed, 1 if mismatches found
        """
        # Load configuration from env file
        try:
            self.config = EnvManager.load(args.env_file)
        except Exception as e:
            self.die(f"Failed to load env file: {e}")

        self.info("=" * 42)
        self.info("  Data Verification")
        self.info("=" * 42)

        try:
            # Verify row counts
            matching, mismatched, mismatches = Verification.verify_row_counts(
                self.config.source,
                self.config.target,
                self.config.publication,
            )

            if mismatched > 0:
                self.error(f"\n{mismatched} table(s) have mismatched row counts")
                return 1

            # Optionally verify checksums
            if args.checksum:
                self.info("\n" + "=" * 42)
                matching_cs, mismatched_cs, mismatches_cs = Verification.verify_checksums(
                    self.config.source,
                    self.config.target,
                    self.config.publication,
                    args.checksum_max_rows,
                )

                if mismatched_cs > 0:
                    self.error(f"\n{mismatched_cs} table(s) have mismatched checksums")
                    return 1

            self.ok("\n" + "=" * 42)
            self.ok("  Verification Passed")
            self.ok("=" * 42)
            return 0

        except VerificationError as e:
            self.error(f"Verification failed: {e}")
            return 1
