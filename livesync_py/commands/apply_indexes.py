"""Apply indexes command: apply deferred post-data DDL."""

from pathlib import Path
from livesync_py.commands.base import BaseCommand
from livesync_py.config import DUMP_DIR


class ApplyIndexesCommand(BaseCommand):
    """Apply deferred indexes and constraints after data sync."""

    def add_arguments(self, parser) -> None:
        """Add apply-indexes-specific arguments."""
        parser.add_argument('--source', required=True, help='SOURCE connection string')
        parser.add_argument('--target', required=True, help='TARGET connection string')
        parser.add_argument('--schema', action='append', required=True, dest='schemas', help='Schema(s)')

    def execute(self, args) -> int:
        """Execute index application."""
        try:
            self.info("=" * 50)
            self.info("  Apply Deferred Indexes & Constraints")
            self.info("=" * 50)

            dump_file = DUMP_DIR / "schemas-post-data.sql"

            self.info(f"\nWould apply post-data DDL from {dump_file}")
            self.info(f"Schemas: {', '.join(args.schemas)}")

            self.ok("\n" + "=" * 50)
            self.ok("  Indexes Ready to Apply")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Apply indexes failed: {e}")
            return 1
