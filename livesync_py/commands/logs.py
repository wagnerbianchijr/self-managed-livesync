"""Show container logs command."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.docker import Docker, DockerError
from livesync_py.config import CONTAINER_NAME
from livesync_py.utils.env import EnvManager


class LogsCommand(BaseCommand):
    """Show livesync container logs."""

    def add_arguments(self, parser) -> None:
        """Add logs-specific arguments."""
        parser.add_argument(
            '--follow',
            action='store_true',
            help='Follow log output (like tail -f)',
        )
        parser.add_argument(
            '--errors',
            action='store_true',
            help='Filter for error messages only',
        )
        parser.add_argument(
            '--tail',
            type=int,
            default=200,
            help='Number of lines to show (default: 200)',
        )

    def execute(self, args) -> int:
        """Show container logs.

        Returns:
            0 on success, 1 if container not running or logs failed
        """
        try:
            logs = Docker.logs(
                CONTAINER_NAME,
                follow=args.follow,
                tail=args.tail if not args.follow else 0,
            )

            if args.errors:
                # Filter for error lines
                lines = [line for line in logs.split('\n') if 'error' in line.lower()]
                logs = '\n'.join(lines)

            print(logs)
            return 0

        except DockerError as e:
            self.error(f"Failed to get logs: {e}")
            return 1
