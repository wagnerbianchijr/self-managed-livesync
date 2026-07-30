"""Cleanup operations: drop schemas, publications, containers."""

from livesync_py.core.database import Database, DatabaseError
from livesync_py.core.docker import Docker, DockerError
from livesync_py.logger import get_logger


class CleanupError(Exception):
    """Cleanup operation failed."""
    pass


class Cleanup:
    """Cleanup livesync setup: drop schemas, publications, containers."""

    @staticmethod
    def drop_subscription(target: str, subscription: str) -> None:
        """Drop subscription on TARGET.

        Args:
            target: TARGET connection string
            subscription: Subscription name

        Raises:
            CleanupError: If drop fails
        """
        logger = get_logger()
        logger.info(f"Dropping subscription '{subscription}' on TARGET...")

        try:
            db = Database(target, retries=1)
            db.connect()

            # Check if exists
            exists = db.fetch_one_scalar(
                f"SELECT count(*) FROM pg_subscription WHERE subname = '{subscription}';"
            )

            if exists:
                db.execute(f"DROP SUBSCRIPTION {subscription};")
                logger.ok(f"Subscription '{subscription}' dropped")
            else:
                logger.info(f"Subscription '{subscription}' does not exist")

            db.disconnect()

        except DatabaseError as e:
            raise CleanupError(f"Failed to drop subscription: {e}")

    @staticmethod
    def drop_publication(source: str, publication: str) -> None:
        """Drop publication on SOURCE.

        Args:
            source: SOURCE connection string
            publication: Publication name

        Raises:
            CleanupError: If drop fails
        """
        logger = get_logger()
        logger.info(f"Dropping publication '{publication}' on SOURCE...")

        try:
            db = Database(source, retries=1)
            db.connect()

            # Check if exists
            exists = db.fetch_one_scalar(
                f"SELECT count(*) FROM pg_publication WHERE pubname = '{publication}';"
            )

            if exists:
                db.execute(f"DROP PUBLICATION {publication};")
                logger.ok(f"Publication '{publication}' dropped")
            else:
                logger.info(f"Publication '{publication}' does not exist")

            db.disconnect()

        except DatabaseError as e:
            raise CleanupError(f"Failed to drop publication: {e}")

    @staticmethod
    def drop_schemas(connstr: str, schemas: list, cascade: bool = False) -> None:
        """Drop schemas on TARGET.

        Args:
            connstr: TARGET connection string
            schemas: List of schema names to drop
            cascade: Use CASCADE to drop dependent objects

        Raises:
            CleanupError: If drop fails
        """
        logger = get_logger()
        cascade_str = "CASCADE" if cascade else "RESTRICT"

        try:
            db = Database(connstr, retries=1)
            db.connect()

            for schema in schemas:
                logger.info(f"Dropping schema '{schema}'...")

                # Check if exists
                exists = db.fetch_one_scalar(
                    f"""
                    SELECT count(*)
                    FROM information_schema.schemata
                    WHERE schema_name = '{schema}';
                    """
                )

                if exists:
                    try:
                        db.execute(f"DROP SCHEMA {schema} {cascade_str};")
                        logger.ok(f"Schema '{schema}' dropped")
                    except DatabaseError as e:
                        if "RESTRICT" in str(e) or "dependent" in str(e):
                            logger.warn(f"  Schema '{schema}' has dependent objects")
                            logger.warn(f"  Use CASCADE to force: DROP SCHEMA {schema} CASCADE;")
                        else:
                            raise
                else:
                    logger.info(f"Schema '{schema}' does not exist")

            db.disconnect()

        except DatabaseError as e:
            raise CleanupError(f"Failed to drop schemas: {e}")

    @staticmethod
    def stop_container(container_name: str) -> None:
        """Stop and remove livesync container.

        Args:
            container_name: Container name to stop

        Raises:
            CleanupError: If stop fails
        """
        logger = get_logger()
        logger.info(f"Stopping container '{container_name}'...")

        try:
            if Docker.is_running(container_name):
                Docker.stop(container_name, remove=True)
                logger.ok(f"Container '{container_name}' stopped and removed")
            else:
                logger.info(f"Container '{container_name}' is not running")

        except DockerError as e:
            raise CleanupError(f"Failed to stop container: {e}")
