"""Base command class."""

from abc import ABC, abstractmethod
from typing import List, Optional

from livesync_py.config import LivesyncConfig
from livesync_py.logger import get_logger


class BaseCommand(ABC):
    """Abstract base class for all livesync commands."""

    def __init__(self, config: Optional[LivesyncConfig] = None):
        """Initialize command.

        Args:
            config: LivesyncConfig instance (optional)
        """
        self.config = config or LivesyncConfig()
        self.logger = get_logger()

    @abstractmethod
    def add_arguments(self, parser) -> None:
        """Add command-specific arguments to argparse parser.

        Args:
            parser: argparse.ArgumentParser or subparser
        """
        pass

    @abstractmethod
    def execute(self, args) -> int:
        """Execute the command.

        Args:
            args: Parsed arguments from argparse

        Returns:
            Exit code (0 for success)
        """
        pass

    def info(self, msg: str):
        """Log info message."""
        self.logger.info(msg)

    def ok(self, msg: str):
        """Log ok message."""
        self.logger.ok(msg)

    def warn(self, msg: str):
        """Log warning message."""
        self.logger.warn(msg)

    def error(self, msg: str):
        """Log error message."""
        self.logger.error(msg)

    def die(self, msg: str):
        """Log error and exit."""
        self.logger.die(msg)
