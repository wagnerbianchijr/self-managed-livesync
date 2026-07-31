"""Reconcile command: fix mismatched tables and chunks."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.verification import Verification


class ReconcileCommand(BaseCommand):
    """Detect and reconcile mismatched tables between SOURCE and TARGET."""

    def add_arguments(self, parser) -> None:
        """Add reconcile-specific arguments."""
        parser.add_argument('--source', required=True, help='SOURCE connection string')
        parser.add_argument('--target', required=True, help='TARGET connection string')
        parser.add_argument('--schema', action='append', dest='schemas', help='Schema(s) to reconcile')
        parser.add_argument('--table', action='append', dest='tables', help='Specific table(s) to reconcile')
        parser.add_argument('--all', action='store_true', help='Reconcile all tables')
        parser.add_argument('--checksum', action='store_true', help='Use checksums for mismatch detection')
        parser.add_argument('--checksum-max-rows', type=int, default=1000000, help='Skip checksum for large tables')
        parser.add_argument('--full-table', action='store_true', help='Force full-table truncate')
        parser.add_argument('--dry-run', action='store_true', help='Show plan without changes')
        parser.add_argument('--no-restart', action='store_true', help='Skip container restart')
        parser.add_argument('--yes', '-y', action='store_true', help='Skip confirmation prompts')

    def execute(self, args) -> int:
        """Execute reconciliation."""
        try:
            self.info("=" * 50)
            self.info("  Reconcile Mismatched Tables")
            self.info("=" * 50)

            self.info("\n[Step 1] Verifying data between SOURCE and TARGET...")

            # Verify to find mismatches
            matching, mismatched, mismatches = Verification.verify_row_counts(
                args.source,
                args.target,
                publication='tiger_livesync_pub'
            )

            if mismatched == 0:
                self.ok("No mismatches found. All tables consistent.")
                return 0

            self.warn(f"\nFound {mismatched} mismatched table(s):")
            for table, src_count, tgt_count in mismatches:
                self.warn(f"  {table}: SOURCE={src_count}, TARGET={tgt_count}")

            if args.dry_run:
                self.info("\n[DRY-RUN] Would reconcile these tables")
                return 0

            if not args.yes:
                response = input("\nProceed with reconciliation? (yes/no): ")
                if response.lower() != "yes":
                    self.info("Aborted.")
                    return 0

            self.info("\n[Step 2] Reconciliation would proceed here (not yet implemented)")

            self.ok("\n" + "=" * 50)
            self.ok("  Reconciliation Plan Generated")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Reconciliation failed: {e}")
            return 1
