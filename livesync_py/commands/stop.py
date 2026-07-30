"""Stop container command."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.docker import Docker
from livesync_py.config import CONTAINER_NAME


class StopCommand(BaseCommand):
    """Stop the livesync container."""

    def add_arguments(self, parser) -> None:
        """No arguments for stop command."""
        pass

    def execute(self, args) -> int:
        """Stop container.

        Returns:
            0 always
        """
        if Docker.is_running(CONTAINER_NAME):
            self.info(f"Stopping container '{CONTAINER_NAME}'...")
            Docker.stop(CONTAINER_NAME, remove=True)
            self.ok("Container stopped and removed")
        else:
            self.warn(f"Container '{CONTAINER_NAME}' is not running")

        return 0
