"""Check connectivity command."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.connectivity import Connectivity, ConnectivityError
from livesync_py.utils.env import EnvManager


class CheckConnectivityCommand(BaseCommand):
    """Test connectivity to SOURCE and TARGET databases."""

    def add_arguments(self, parser) -> None:
        """Add --env-file argument."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )

    def execute(self, args) -> int:
        """Test connectivity.

        Returns:
            0 on success, 1 on failure
        """
        # Load configuration from env file
        try:
            self.config = EnvManager.load(args.env_file)
        except Exception as e:
            self.die(f"Failed to load env file: {e}")

        self.info("=" * 42)
        self.info("  Connectivity Check")
        self.info("=" * 42)

        failed = False

        # Test SOURCE
        try:
            db_name, pg_version = Connectivity.test(self.config.source, "SOURCE")
        except ConnectivityError:
            failed = True

        # Test TARGET
        try:
            db_name, pg_version = Connectivity.test(self.config.target, "TARGET")
        except ConnectivityError:
            failed = True

        if not failed:
            self.ok("Both SOURCE and TARGET are reachable")
            return 0
        else:
            self.error("One or more databases are unreachable")
            return 1
