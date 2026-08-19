"""Stop container command."""

from config import CONTAINER_NAME
from core.docker import Docker

from commands.base import BaseCommand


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
