"""Cleanup command: remove livesync setup."""

from livesync_py.commands.base import BaseCommand
from livesync_py.config import CONTAINER_NAME
from livesync_py.core.cleanup import Cleanup, CleanupError
from livesync_py.utils.env import EnvManager


class CleanupCommand(BaseCommand):
    """Remove livesync: stop container, drop state, schemas, publication."""

    def add_arguments(self, parser) -> None:
        """Add cleanup-specific arguments."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )
        parser.add_argument(
            '--keep-schema',
            action='store_true',
            help="Don't drop schema(s) on TARGET",
        )
        parser.add_argument(
            '--keep-publication',
            action='store_true',
            help="Don't drop publication on SOURCE",
        )
        parser.add_argument(
            '--yes', '-y',
            action='store_true',
            help='Skip confirmation prompt',
        )

    def execute(self, args) -> int:
        """Cleanup livesync setup.

        Returns:
            0 on success, 1 on failure
        """
        # Load configuration from env file
        try:
            self.config = EnvManager.load(args.env_file)
        except Exception as e:
            self.die(f"Failed to load env file: {e}")

        self.info("=" * 42)
        self.info("  Cleanup")
        self.info("=" * 42)

        self.info("This will remove:")
        self.info(f"  1. Container '{CONTAINER_NAME}'")
        if not args.keep_schema:
            self.info(f"  2. Schema(s) on TARGET: {', '.join(self.config.schemas)}")
        else:
            self.info(f"  2. Keep schema(s) on TARGET (--keep-schema)")
        if not args.keep_publication:
            self.info(f"  3. Publication '{self.config.publication}' on SOURCE")
        else:
            self.info(f"  3. Keep publication on SOURCE (--keep-publication)")

        if not args.yes:
            response = input("\nProceed? [y/N] ")
            if response.lower() != 'y':
                self.info("Cleanup aborted")
                return 0

        try:
            # Step 1: Stop container
            self.info("\n[Step 1] Stopping container...")
            Cleanup.stop_container(CONTAINER_NAME)

            # Step 2: Drop subscription on TARGET
            self.info("\n[Step 2] Dropping subscription on TARGET...")
            Cleanup.drop_subscription(self.config.target, self.config.subscription)

            # Step 3: Drop schema(s) on TARGET
            if not args.keep_schema:
                self.info(f"\n[Step 3] Dropping schema(s) on TARGET...")
                Cleanup.drop_schemas(self.config.target, self.config.schemas, cascade=True)
            else:
                self.info(f"\n[Step 3] Keeping schema(s) on TARGET (--keep-schema)")

            # Step 4: Drop publication on SOURCE
            if not args.keep_publication:
                self.info(f"\n[Step 4] Dropping publication on SOURCE...")
                Cleanup.drop_publication(self.config.source, self.config.publication)
            else:
                self.info(f"\n[Step 4] Keeping publication on SOURCE (--keep-publication)")

            self.ok("\n" + "=" * 42)
            self.ok("  Cleanup Complete")
            self.ok("=" * 42)
            return 0

        except CleanupError as e:
            self.error(f"Cleanup failed: {e}")
            return 1
