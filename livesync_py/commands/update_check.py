"""Check for Docker image updates on Docker Hub."""

import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import List, Optional, Tuple

from livesync_py.commands.base import BaseCommand
from livesync_py.config import DEFAULT_LIVESYNC_REPO, DEFAULT_LIVESYNC_TAG
from livesync_py.utils.env import EnvManager


class UpdateCheckCommand(BaseCommand):
    """Check Docker Hub for newer livesync image versions."""

    def add_arguments(self, parser) -> None:
        """Add update-check arguments."""
        parser.add_argument(
            '--env-file',
            type=str,
            default=str(self.config.env_file),
            help='Path to .env file',
        )
        parser.add_argument(
            '--non-interactive',
            action='store_true',
            help='Non-interactive mode (no prompts)',
        )

    def execute(self, args) -> int:
        """Check for available updates on Docker Hub.

        Returns:
            0 on success, 1 on failure
        """
        self.info("=" * 42)
        self.info("  Checking for Image Updates")
        self.info("=" * 42)

        # Load configuration from env file if it exists
        try:
            if hasattr(args, 'env_file') and args.env_file:
                env_file = Path(args.env_file)
                if env_file.exists():
                    self.config = EnvManager.load(args.env_file)
        except Exception as e:
            self.warn(f"Could not load env file: {e}")
            # Continue with defaults

        # Check prerequisites
        if not self._check_curl():
            self.warn("curl not found; cannot check for updates")
            return 0

        try:
            # Get current and latest versions
            current_version = self._parse_version(self.config.livesync_tag)
            repo = self.config.livesync_repo

            self.info(f"Repository: {repo}")
            self.info(f"Current version: {self.config.livesync_tag}")

            # Fetch latest tags from Docker Hub
            self.info("Fetching latest tags from Docker Hub...")
            tags = self._fetch_tags(repo)

            if not tags:
                self.warn("Could not fetch tags from Docker Hub")
                return 1

            # Filter semver tags
            semver_tags = self._filter_semver_tags(tags)

            if not semver_tags:
                self.info("No semantic version tags found")
                return 0

            # Sort by version (descending)
            semver_tags.sort(key=lambda t: self._parse_version(t), reverse=True)
            latest_tag = semver_tags[0]
            latest_version = self._parse_version(latest_tag)

            self.info(f"Latest version: {latest_tag}")

            # Compare versions
            if self._compare_versions(current_version, latest_version) < 0:
                self.warn(f"\nA newer version is available: {latest_tag}")
                self.info(f"Current: {self.config.livesync_tag}")
                self.info(f"Latest:  {latest_tag}")

                # Prompt for upgrade (interactive only)
                if not args.non_interactive:
                    self._prompt_upgrade(repo, latest_tag)
                else:
                    self.info("Use 'livesync update' to upgrade")

                return 0
            else:
                self.ok(f"Already running latest version: {self.config.livesync_tag}")
                return 0

        except Exception as e:
            self.error(f"Update check failed: {e}")
            return 1

    @staticmethod
    def _check_curl() -> bool:
        """Check if curl is available.

        Returns:
            True if curl found, False otherwise
        """
        return shutil.which('curl') is not None

    def _fetch_tags(self, repo: str, page_size: int = 50) -> List[str]:
        """Fetch tags from Docker Hub API.

        Args:
            repo: Repository name (e.g., timescale/live-sync)
            page_size: Number of tags per page (max 100)

        Returns:
            List of tag names, or empty list on error

        Raises:
            Exception: If API request fails
        """
        url = f"https://hub.docker.com/v2/repositories/{repo}/tags/"
        params = f"?page_size={page_size}"
        cmd = ['curl', '-s', f'{url}{params}']

        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                timeout=10,
                text=True,
                check=True,
            )

            if result.returncode != 0:
                raise Exception(f"curl failed: {result.stderr}")

            data = json.loads(result.stdout)
            tags = [item['name'] for item in data.get('results', [])]
            return tags

        except subprocess.TimeoutExpired:
            raise Exception("Docker Hub API request timed out")
        except json.JSONDecodeError:
            raise Exception("Failed to parse Docker Hub API response")
        except subprocess.CalledProcessError as e:
            raise Exception(f"curl error: {e.stderr}")

    @staticmethod
    def _filter_semver_tags(tags: List[str]) -> List[str]:
        """Filter tags that match semantic versioning pattern.

        Args:
            tags: List of tag names from Docker Hub

        Returns:
            List of semver-compliant tags
        """
        # Pattern: v{major}.{minor}.{patch} or {major}.{minor}.{patch}
        semver_pattern = r'^v?\d+\.\d+\.\d+$'
        return [tag for tag in tags if re.match(semver_pattern, tag)]

    @staticmethod
    def _parse_version(tag: str) -> Tuple[int, int, int]:
        """Parse semantic version from tag.

        Args:
            tag: Version tag (e.g., v0.13.4 or 0.13.4)

        Returns:
            Tuple of (major, minor, patch)

        Raises:
            ValueError: If tag is not valid semver
        """
        # Remove leading 'v' if present
        tag = tag.lstrip('v')

        parts = tag.split('.')
        if len(parts) != 3:
            raise ValueError(f"Invalid semver: {tag}")

        try:
            return (int(parts[0]), int(parts[1]), int(parts[2]))
        except ValueError as e:
            raise ValueError(f"Invalid semver: {tag}") from e

    @staticmethod
    def _compare_versions(v1: Tuple[int, int, int], v2: Tuple[int, int, int]) -> int:
        """Compare two semantic versions.

        Args:
            v1: First version tuple (major, minor, patch)
            v2: Second version tuple (major, minor, patch)

        Returns:
            -1 if v1 < v2, 0 if v1 == v2, 1 if v1 > v2
        """
        if v1 < v2:
            return -1
        elif v1 > v2:
            return 1
        else:
            return 0

    def _prompt_upgrade(self, repo: str, latest_tag: str) -> None:
        """Prompt user to upgrade Docker image (interactive).

        Args:
            repo: Repository name
            latest_tag: Latest version tag
        """
        self.info(f"\nTo upgrade to {latest_tag}:")
        self.info(f"  docker pull {repo}:{latest_tag}")
        self.info(f"  livesync setup --env-file ~/.live-sync.env")
        self.info("  livesync start")
