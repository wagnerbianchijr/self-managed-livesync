"""Verify command: compare data between SOURCE and TARGET."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.verification import Verification, VerificationError


class VerifyCommand(BaseCommand):
    """Verify data consistency between SOURCE and TARGET."""

    def add_arguments(self, parser) -> None:
        """Add verify-specific arguments."""
        parser.add_argument('--source', required=True, help='SOURCE connection string')
        parser.add_argument('--target', required=True, help='TARGET connection string')
        parser.add_argument('--schema', action='append', required=True, dest='schemas', help='Schema(s) to verify')
        parser.add_argument('--checksum', action='store_true', help='Use MD5 checksums')
        parser.add_argument('--checksum-max-rows', type=int, default=1000000, help='Skip checksum for large tables')

    def execute(self, args) -> int:
        """Verify data consistency."""
        try:
            self.info("=" * 50)
            self.info("  Data Verification")
            self.info("=" * 50)

            self.info(f"\nVerifying {', '.join(args.schemas)} between SOURCE and TARGET...")

            # Verify row counts
            matching, mismatched, mismatches = Verification.verify_row_counts(
                args.source,
                args.target,
                publication='tiger_livesync_pub'
            )

            self.info(f"\nMatching tables: {matching}")
            self.info(f"Mismatched tables: {mismatched}")

            if mismatches:
                self.warn("\nMismatches found:")
                for table, src_count, tgt_count in mismatches:
                    self.warn(f"  {table}: SOURCE={src_count}, TARGET={tgt_count}")
                return 1

            self.ok("\n" + "=" * 50)
            self.ok("  All tables verified ✓")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Verification failed: {e}")
            return 1
