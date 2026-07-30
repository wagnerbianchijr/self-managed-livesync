"""Show container status command."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.docker import Docker
from livesync_py.config import CONTAINER_NAME


class StatusCommand(BaseCommand):
    """Show livesync container status."""

    def add_arguments(self, parser) -> None:
        """No arguments for status command."""
        pass

    def execute(self, args) -> int:
        """Show container status.

        Returns:
            0 always
        """
        self.info("Container status:")

        containers = Docker.ps(CONTAINER_NAME)

        if containers:
            for container in containers:
                self.info(f"  Name:   {container['Names']}")
                self.info(f"  Status: {container['Status']}")
                self.info(f"  Image:  {container['Image']}")
        else:
            self.warn(f"Container '{CONTAINER_NAME}' is not running")

        return 0
