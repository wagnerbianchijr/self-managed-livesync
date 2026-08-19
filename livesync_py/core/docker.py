"""Docker container operations."""

import time
from typing import List, Optional

from logger import get_logger
from utils.subprocess_helper import SubprocessError, run_docker


class DockerError(Exception):
    """Docker operation failed."""

    pass


class Docker:
    """Wrapper around docker CLI for container management."""

    @staticmethod
    def pull_image(image: str) -> None:
        """Pull a Docker image.

        Args:
            image: Image name (e.g. timescale/live-sync:v0.13.4)

        Raises:
            DockerError: If pull fails
        """
        logger = get_logger()
        logger.info(f"Pulling Docker image {image}...")
        try:
            stdout, stderr, code = run_docker(["pull", image], check=False)
            if code != 0:
                raise DockerError(f"Failed to pull {image}: {stderr}")
            logger.ok(f"Image pulled: {image}")
        except SubprocessError as e:
            raise DockerError(f"Docker pull failed: {e}")

    @staticmethod
    def run(
        image: str,
        name: str,
        network: str = "host",
        detach: bool = True,
        args: Optional[List[str]] = None,
        mounts: Optional[dict] = None,
        env_vars: Optional[dict] = None,
    ) -> None:
        """Run a Docker container.

        Args:
            image: Container image name
            name: Container name
            network: Network mode (default: host)
            detach: Run in background
            args: Additional arguments to pass to container
            mounts: Dict of {host_path: container_path}
            env_vars: Dict of environment variables

        Raises:
            DockerError: If run fails
        """
        logger = get_logger()
        logger.info(f"Starting container '{name}'...")

        # Stop existing container if running
        Docker.stop(name, remove=True)

        cmd = ["run"]
        if detach:
            cmd.append("-d")
        cmd.extend(["--name", name])
        cmd.extend(["--network", network])

        if mounts:
            for host_path, container_path in mounts.items():
                cmd.extend(["-v", f"{host_path}:{container_path}"])

        if env_vars:
            for key, value in env_vars.items():
                cmd.extend(["-e", f"{key}={value}"])

        cmd.append(image)

        if args:
            cmd.extend(args)

        try:
            stdout, stderr, code = run_docker(cmd, check=False)
            if code != 0:
                raise DockerError(f"Failed to start container: {stderr}")
            logger.ok(f"Container '{name}' started")
            time.sleep(2)  # Give container time to start
        except SubprocessError as e:
            raise DockerError(f"Docker run failed: {e}")

    @staticmethod
    def stop(name: str, remove: bool = False) -> None:
        """Stop a Docker container.

        Args:
            name: Container name
            remove: Also remove the container
        """
        logger = get_logger()

        # Check if running
        try:
            stdout, stderr, code = run_docker(["ps", "-q", "-f", f"name={name}"], check=False)
            if code == 0 and stdout.strip():
                logger.info(f"Stopping container '{name}'...")
                run_docker(["stop", name], check=False)
        except SubprocessError:
            pass

        if remove:
            try:
                run_docker(["rm", name], check=False)
            except SubprocessError:
                pass

    @staticmethod
    def logs(name: str, follow: bool = False, tail: int = 200) -> str:
        """Get container logs.

        Args:
            name: Container name
            follow: Follow log output (stream)
            tail: Number of lines to tail

        Returns:
            Log output as string
        """
        cmd = ["logs"]
        if follow:
            cmd.append("-f")
        else:
            cmd.extend(["--tail", str(tail)])
        cmd.append(name)

        try:
            stdout, stderr, code = run_docker(cmd, check=False)
            return stdout if code == 0 else stderr
        except SubprocessError as e:
            raise DockerError(f"Failed to get logs: {e}")

    @staticmethod
    def ps(name: Optional[str] = None) -> List[dict]:
        """List running containers.

        Args:
            name: Filter by container name

        Returns:
            List of container dicts with keys: Names, Status, Image
        """
        cmd = ["ps", "--format", "table {{.Names}}\t{{.Status}}\t{{.Image}}"]
        if name:
            cmd.extend(["-f", f"name={name}"])

        try:
            stdout, stderr, code = run_docker(cmd, check=False)
            if code != 0:
                return []

            containers = []
            for line in stdout.split("\n")[1:]:  # Skip header
                if not line.strip():
                    continue
                parts = line.split("\t")
                if len(parts) >= 3:
                    containers.append(
                        {
                            "Names": parts[0],
                            "Status": parts[1],
                            "Image": parts[2],
                        }
                    )
            return containers
        except SubprocessError:
            return []

    @staticmethod
    def is_running(name: str) -> bool:
        """Check if a container is running.

        Args:
            name: Container name

        Returns:
            True if running, False otherwise
        """
        containers = Docker.ps(name)
        return len(containers) > 0
