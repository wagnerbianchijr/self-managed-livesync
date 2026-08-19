"""Start livesync container command."""

from pathlib import Path

from config import CONTAINER_NAME
from core.docker import Docker, DockerError
from utils.env import EnvManager

from commands.base import BaseCommand


class StartCommand(BaseCommand):
    """Start the livesync container (requires prior setup)."""

    def add_arguments(self, parser) -> None:
        """Add --env-file argument."""
        parser.add_argument(
            "--env-file",
            type=str,
            default=str(self.config.env_file),
            help="Path to .env file",
        )

    def execute(self, args) -> int:
        """Start container.

        Returns:
            0 on success, 1 on failure
        """
        # Load configuration from env file
        try:
            env_file = Path(args.env_file) if isinstance(args.env_file, str) else args.env_file
            self.config = EnvManager.load(env_file)
        except Exception as e:
            self.die(f"Failed to load env file: {e}")

        self.info("=" * 42)
        self.info("  Starting Livesync Container")
        self.info("=" * 42)

        try:
            # Build container arguments
            container_args = [
                "run",
                "--publication",
                self.config.publication,
                "--subscription",
                self.config.subscription,
                "--source",
                self.config.source,
                "--target",
                self.config.target,
            ]

            # Add optional arguments
            if self.config.table_sync_workers:
                container_args.extend(
                    [
                        "--table-sync-workers",
                        str(self.config.table_sync_workers),
                    ]
                )

            if not self.config.copy_data:
                container_args.extend(["--copy-data", "false"])

            if self.config.table_maps:
                for table_map in self.config.table_maps:
                    import json

                    container_args.extend(
                        [
                            "--table-map",
                            json.dumps(table_map),
                        ]
                    )

            # Start container
            Docker.run(
                image=self.config.livesync_image,
                name=CONTAINER_NAME,
                network="host",
                detach=True,
                args=container_args,
            )

            self.ok(f"Container '{CONTAINER_NAME}' started successfully")
            return 0

        except DockerError as e:
            self.error(f"Failed to start container: {e}")
            return 1
