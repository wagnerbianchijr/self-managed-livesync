"""Check prerequisites command."""

import shutil
import subprocess
from typing import List, Optional

from livesync_py.commands.base import BaseCommand
from livesync_py.config import LivesyncConfig


class CheckCommand(BaseCommand):
    """Check for required prerequisites (Docker, psql, pg_dump, curl)."""

    def add_arguments(self, parser) -> None:
        """No arguments for check command."""
        pass

    def execute(self, args) -> int:
        """Check prerequisites.

        Returns:
            0 if all prerequisites satisfied, 1 otherwise
        """
        self.info("Checking prerequisites...")

        missing = []
        tools = ['docker', 'psql', 'pg_dump', 'curl']

        for tool in tools:
            if self._check_command(tool):
                self.ok(f"{tool} found")
            else:
                self.error(f"{tool} is NOT installed")
                missing.append(tool)

        # Special check for Docker daemon
        if 'docker' not in missing:
            if not self._check_docker_daemon():
                self.error("Docker is installed but the daemon is not running")
                missing.append('docker-daemon')

        if not missing:
            self.ok("All prerequisites satisfied")
            return 0

        self.error("Missing prerequisites. Install them before continuing:")
        for tool in missing:
            self._suggest_install(tool)

        return 1

    @staticmethod
    def _check_command(cmd: str) -> bool:
        """Check if a command exists in PATH.

        Args:
            cmd: Command name

        Returns:
            True if found, False otherwise
        """
        return shutil.which(cmd) is not None

    @staticmethod
    def _check_docker_daemon() -> bool:
        """Check if Docker daemon is running.

        Returns:
            True if running, False otherwise
        """
        try:
            subprocess.run(
                ['docker', 'info'],
                capture_output=True,
                timeout=5,
                check=True,
            )
            return True
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            return False

    def _suggest_install(self, tool: str) -> None:
        """Suggest installation method for a tool.

        Args:
            tool: Tool name
        """
        suggestions = {
            'docker': 'https://docs.docker.com/engine/install/',
            'psql': 'apt install postgresql-client  OR  brew install libpq',
            'pg_dump': '(usually included with postgresql-client)',
            'curl': 'apt install curl  OR  brew install curl',
            'docker-daemon': 'macOS: open -a Docker    Linux: sudo systemctl start docker',
        }
        if tool in suggestions:
            self.info(f"  {tool}: {suggestions[tool]}")
