"""Refresh publication command: pick up ALTER PUBLICATION ADD/DROP TABLE changes."""

from pathlib import Path

from config import DEFAULT_ENV_FILE
from utils.env import EnvManager
from utils.subprocess_helper import SubprocessError, run_docker

from commands.base import BaseCommand


class RefreshPublicationCommand(BaseCommand):
    """Refresh publication to pick up ALTER PUBLICATION ADD/DROP TABLE changes."""

    def add_arguments(self, parser) -> None:
        """Add refresh-publication-specific arguments."""
        parser.add_argument(
            "--env-file",
            type=Path,
            default=DEFAULT_ENV_FILE,
            help="Path to .env file (default: ~/.live-sync.env)",
        )

    def execute(self, args) -> int:
        """Execute publication refresh.

        Returns:
            0 on success, 1 on failure
        """
        try:
            self.info("=" * 50)
            self.info("  Refresh Publication")
            self.info("=" * 50)

            # Load configuration
            self.info(f"\n[Step 1] Loading configuration from {args.env_file}...")
            try:
                config = EnvManager.load(args.env_file)
                self.ok(f"  Loaded: {config.livesync_image}")
            except Exception as e:
                self.error(f"Failed to load config: {e}")
                return 1

            # Run live-sync refresh-publication
            self.info(f"\n[Step 2] Running live-sync refresh-publication...")
            try:
                cmd = [
                    "run",
                    "--rm",
                    "--network",
                    "host",
                    "-e",
                    f"SOURCE={config.source}",
                    "-e",
                    f"TARGET={config.target}",
                    "-e",
                    f"PUBLICATION={config.publication}",
                    "-e",
                    f"SUBSCRIPTION={config.subscription}",
                    config.livesync_image,
                    "refresh-publication",
                ]

                stdout, stderr, code = run_docker(cmd, check=False)

                if stdout:
                    self.info(stdout)
                if stderr:
                    self.warn(stderr)

                if code != 0:
                    self.error(f"refresh-publication failed with exit code {code}")
                    return 1

                self.ok("  Publication refreshed successfully")

            except SubprocessError as e:
                self.error(f"Failed to run refresh-publication: {e}")
                return 1

            self.ok("\n" + "=" * 50)
            self.ok("  Publication Refresh Complete")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Refresh publication failed: {e}")
            return 1
