"""PostgreSQL logical replication prerequisites validation.

Collaboration with Bruno Almeida (bruno@tigerdata.com)
GUC validation adapted from livesync.zip:livesync-checks.py
"""

from typing import Dict, Tuple

from livesync_py.core.database import Database, DatabaseError
from livesync_py.logger import get_logger


class PrerequisitesError(Exception):
    """Prerequisites validation failed."""
    pass


class Prerequisites:
    """Validate PostgreSQL GUC settings for logical replication."""

    @staticmethod
    def check_guc_settings(connstr: str) -> Dict[str, Tuple[str, bool]]:
        """Check logical replication GUC settings on SOURCE.

        Validates:
        - wal_level = logical
        - max_wal_senders >= 30
        - max_replication_slots >= 30
        - max_locks_per_transaction >= 1200
        - server_version_num >= 130000 (PostgreSQL 13+)

        Args:
            connstr: SOURCE connection string

        Returns:
            Dict of {setting_name: (current_value, is_valid)}

        Raises:
            PrerequisitesError: If GUC check fails
        """
        logger = get_logger()
        logger.info("Checking logical replication GUC settings...")

        optimal_settings = {
            "wal_level": "logical",
            "max_wal_senders": 30,
            "max_replication_slots": 30,
            "max_locks_per_transaction": 1200,
        }

        try:
            db = Database(connstr, retries=1)
            db.connect()

            # Query settings
            query = """
            SELECT name, setting
            FROM pg_settings
            WHERE name IN ('wal_level', 'max_locks_per_transaction', 'max_wal_senders',
                          'max_replication_slots', 'server_version_num');
            """

            rows = db.fetch_all(query)
            db.disconnect()

            results = {}
            all_valid = True

            for row in rows:
                name, setting = row
                is_valid = True
                expected = optimal_settings.get(name)

                # Check wal_level
                if name == "wal_level" and setting != "logical":
                    logger.error(f"  {name}: {setting} (expected: logical)")
                    is_valid = False
                    all_valid = False
                elif name == "wal_level":
                    logger.ok(f"  {name}: {setting}")

                # Check numeric settings
                elif name in optimal_settings and expected is not None:
                    try:
                        current = int(setting)
                        if current < expected:
                            logger.error(f"  {name}: {setting} (expected: >= {expected})")
                            is_valid = False
                            all_valid = False
                        else:
                            logger.ok(f"  {name}: {setting}")
                    except ValueError:
                        logger.error(f"  {name}: {setting} (invalid numeric value)")
                        is_valid = False
                        all_valid = False

                # Check PG version (minimum 13.5)
                elif name == "server_version_num":
                    try:
                        version_num = int(setting)
                        # PostgreSQL 13.5 = 130005
                        min_version_num = 130005
                        if version_num < min_version_num:
                            version = f"{version_num // 10000}.{(version_num // 100) % 100}.{version_num % 100}"
                            logger.error(f"  server_version: {version} (minimum required: 13.5)")
                            is_valid = False
                            all_valid = False
                        else:
                            version = f"{version_num // 10000}.{(version_num // 100) % 100}.{version_num % 100}"
                            logger.ok(f"  server_version: {version} (meets minimum: 13.5)")
                    except ValueError:
                        logger.error(f"  server_version_num: {setting} (invalid)")
                        is_valid = False
                        all_valid = False

                results[name] = (setting, is_valid)

            if not all_valid:
                raise PrerequisitesError("One or more GUC settings are invalid")

            return results

        except DatabaseError as e:
            raise PrerequisitesError(f"Failed to check GUC settings: {e}")

    @staticmethod
    def check_active_connections(connstr: str) -> bool:
        """Check for long-running connections and warn about connection pooler.

        Queries pg_stat_activity for active connections running > 10 seconds
        and recommends a connection pooler if found.

        Args:
            connstr: Connection string

        Returns:
            True if warning issued, False otherwise

        Raises:
            PrerequisitesError: If check fails
        """
        logger = get_logger()

        try:
            db = Database(connstr, retries=1)
            db.connect()

            query = """
            SELECT state,
                   MIN(EXTRACT(epoch FROM (NOW() - query_start))) as min_duration_seconds,
                   MAX(EXTRACT(epoch FROM (NOW() - query_start))) as max_duration_seconds,
                   COUNT(*) as connection_count
            FROM pg_stat_activity
            WHERE state IS NOT NULL
            GROUP BY state;
            """

            rows = db.fetch_all(query)
            db.disconnect()

            has_long_connections = False
            for row in rows:
                state, min_dur, max_dur, count = row
                if min_dur and min_dur > 10:  # 10 seconds
                    has_long_connections = True
                    logger.warn(
                        f"Active connections in '{state}' state: {count} connections, "
                        f"duration: {min_dur:.1f}s to {max_dur:.1f}s"
                    )

            if has_long_connections:
                logger.warn(
                    "Consider using a connection pooler (PgBouncer, pgpool-II) "
                    "to manage connections during replication"
                )

            return has_long_connections

        except DatabaseError as e:
            raise PrerequisitesError(f"Failed to check active connections: {e}")

    @staticmethod
    def validate_all(connstr: str) -> bool:
        """Run all prerequisite checks.

        Args:
            connstr: Connection string

        Returns:
            True if all checks pass, False otherwise
        """
        try:
            Prerequisites.check_guc_settings(connstr)
            Prerequisites.check_active_connections(connstr)
            return True
        except PrerequisitesError as e:
            get_logger().error(f"Prerequisites validation failed: {e}")
            return False
