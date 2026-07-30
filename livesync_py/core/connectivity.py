"""Connectivity and version checks."""

import re
from typing import Tuple

from livesync_py.core.database import Database, DatabaseError
from livesync_py.logger import get_logger
from livesync_py.utils.uri import mask_uri


class ConnectivityError(Exception):
    """Connectivity check failed."""
    pass


class Connectivity:
    """Test and verify database connectivity."""

    @staticmethod
    def test(connstr: str, label: str = "DATABASE") -> Tuple[str, str]:
        """Test connectivity to a database.

        Args:
            connstr: PostgreSQL connection string
            label: Label for logging (e.g. SOURCE, TARGET)

        Returns:
            Tuple of (database_name, pg_version)

        Raises:
            ConnectivityError: If connection test fails
        """
        logger = get_logger()
        masked = mask_uri(connstr)
        logger.info(f"Testing connectivity to {label} ({masked})...")

        try:
            db = Database(connstr, retries=1)
            db.connect()

            query = "SELECT current_database(), version();"
            with db.conn.cursor() as cur:
                cur.execute(query)
                db_name, version = cur.fetchone()

            db.disconnect()

            # Extract PG version from version string
            # e.g. "PostgreSQL 14.10 on x86_64-pc-linux-gnu..."
            match = re.search(r'PostgreSQL (\d+\.\d+)', version)
            pg_version = match.group(1) if match else "unknown"

            logger.ok(f"{label} is reachable ({db_name}, PostgreSQL {pg_version})")
            return db_name, pg_version

        except DatabaseError as e:
            logger.error(f"Cannot connect to {label}")

            # Provide diagnosis based on error message
            error_str = str(e)
            if 'could not translate host name' in error_str or 'Name or service not known' in error_str:
                logger.error("  DNS resolution failed — hostname cannot be resolved")
            elif 'Connection refused' in error_str or 'could not connect to server' in error_str:
                logger.error("  Connection refused — PostgreSQL may not be running")
            elif 'timeout' in error_str.lower() or 'Operation timed out' in error_str:
                logger.error("  Connection timed out — check firewall/security groups")
            elif 'password authentication failed' in error_str:
                logger.error("  Authentication failed — check credentials")
            elif 'SSL' in error_str or 'TLS' in error_str:
                logger.error("  SSL/TLS error — check certificate settings")
            elif 'database' in error_str and 'does not exist' in error_str:
                logger.error("  Database does not exist")

            logger.error(f"  Full error: {e}")
            raise ConnectivityError(f"Cannot connect to {label}: {e}")
