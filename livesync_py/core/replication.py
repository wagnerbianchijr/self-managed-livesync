"""Replication setup: GUC config, publication, replica identity.

Includes publication management helpers adapted from livesync.zip
Collaboration with Bruno Almeida (bruno@tigerdata.com)
"""

from typing import List

from livesync_py.core.database import Database, DatabaseError
from livesync_py.core.postgres_helpers import PGPublication, PGTable
from livesync_py.logger import get_logger


class ReplicationError(Exception):
    """Replication setup failed."""
    pass


class Replication:
    """Setup logical replication on SOURCE database."""

    @staticmethod
    def configure_gucs(connstr: str) -> None:
        """Configure SOURCE database GUCs for logical replication.

        Sets: wal_level, max_wal_senders, max_replication_slots,
        wal_sender_timeout, max_locks_per_transaction.

        Args:
            connstr: SOURCE connection string

        Raises:
            ReplicationError: If GUC configuration fails
        """
        logger = get_logger()
        logger.info("Configuring SOURCE database GUCs for logical replication...")

        try:
            db = Database(connstr, retries=1)
            db.connect()

            # Set GUCs
            gucs = [
                "ALTER SYSTEM SET wal_level = 'logical';",
                "ALTER SYSTEM SET max_wal_senders = 30;",
                "ALTER SYSTEM SET wal_sender_timeout = 0;",
                "ALTER SYSTEM SET max_replication_slots = 30;",
                "ALTER SYSTEM SET max_locks_per_transaction = 1200;",
            ]

            for guc in gucs:
                db.execute(guc)

            db.disconnect()

            logger.warn("GUC changes applied. PostgreSQL restart required.")
            logger.warn("If SOURCE is managed, restart may happen automatically.")
            logger.warn("If self-managed, run: systemctl restart postgresql")

        except DatabaseError as e:
            raise ReplicationError(f"Failed to configure GUCs: {e}")

    @staticmethod
    def verify_gucs(connstr: str) -> dict:
        """Verify that SOURCE GUCs are correctly set.

        Args:
            connstr: SOURCE connection string

        Returns:
            Dict of {guc_name: value}

        Raises:
            ReplicationError: If verification fails
        """
        logger = get_logger()
        logger.info("Verifying SOURCE GUC values...")

        try:
            db = Database(connstr, retries=1)
            db.connect()

            expected = {
                'wal_level': 'logical',
                'max_wal_senders': '30',
                'max_replication_slots': '30',
                'wal_sender_timeout': '0',
                'max_locks_per_transaction': '1200',
            }

            actual = {}
            for guc in expected.keys():
                value = db.fetch_one_scalar(f"SHOW {guc};")
                actual[guc] = str(value) if value else ''

            db.disconnect()

            # Check for mismatches
            mismatches = []
            for guc, expected_val in expected.items():
                actual_val = actual.get(guc, '')
                # For timeout, 0 is same as unset
                if guc == 'wal_sender_timeout' and not actual_val:
                    actual_val = '0'
                if actual_val != expected_val:
                    mismatches.append(f"{guc}: expected {expected_val}, got {actual_val}")

            if mismatches:
                for mismatch in mismatches:
                    logger.warn(f"  {mismatch}")
                raise ReplicationError("GUC values do not match expected")

            logger.ok(f"GUCs verified: {', '.join(f'{k}={v}' for k, v in actual.items())}")
            return actual

        except DatabaseError as e:
            raise ReplicationError(f"Failed to verify GUCs: {e}")

    @staticmethod
    def create_publication(
        connstr: str,
        pub_name: str,
        schemas: list,
        publish_dml: str = '',
        publish_via_partition_root: bool = False,
    ) -> None:
        """Create a publication on SOURCE.

        Args:
            connstr: SOURCE connection string
            pub_name: Publication name
            schemas: List of schema names to include
            publish_dml: Comma-separated subset of insert,update,delete,truncate
            publish_via_partition_root: Set publish_via_partition_root flag

        Raises:
            ReplicationError: If publication creation fails
        """
        logger = get_logger()
        schema_list = ', '.join(schemas)
        logger.info(f"Creating publication '{pub_name}' for schema(s) {schema_list}...")

        try:
            db = Database(connstr, retries=1)
            db.connect()

            # Build CREATE PUBLICATION statement
            with_clause = ''
            if publish_dml:
                with_clause = f" WITH (publish = '{publish_dml}')"

            query = f"CREATE PUBLICATION {pub_name} FOR TABLES IN SCHEMA {schema_list}{with_clause};"
            db.execute(query)

            # Set publish_via_partition_root if requested
            if publish_via_partition_root:
                logger.info(f"Setting publish_via_partition_root = true on '{pub_name}'...")
                db.execute(f"ALTER PUBLICATION {pub_name} SET (publish_via_partition_root = true);")

            # Verify publication and count tables
            table_count = db.fetch_one_scalar(
                f"SELECT count(*) FROM pg_publication_tables WHERE pubname = '{pub_name}';"
            )

            db.disconnect()

            logger.ok(
                f"Publication '{pub_name}' created "
                f"({table_count} table(s) in schema(s): {schema_list})"
            )

        except DatabaseError as e:
            raise ReplicationError(f"Failed to create publication: {e}")

    @staticmethod
    def publication_exists(connstr: str, pub_name: str) -> bool:
        """Check if a publication exists on SOURCE.

        Args:
            connstr: SOURCE connection string
            pub_name: Publication name

        Returns:
            True if exists, False otherwise
        """
        try:
            db = Database(connstr, retries=1)
            db.connect()

            count = db.fetch_one_scalar(
                f"SELECT count(*) FROM pg_publication WHERE pubname = '{pub_name}';"
            )

            db.disconnect()
            return count > 0

        except DatabaseError:
            return False

    @staticmethod
    def ensure_replica_identity(connstr: str, schemas: list) -> int:
        """Ensure REPLICA IDENTITY on tables without a primary key.

        Tables without PKs need explicit REPLICA IDENTITY for UPDATE/DELETE replication.
        Uses USING INDEX if unique index exists, otherwise FULL.

        Args:
            connstr: SOURCE connection string
            schemas: List of schema names

        Returns:
            Number of tables modified

        Raises:
            ReplicationError: If operation fails
        """
        logger = get_logger()
        logger.info("Ensuring REPLICA IDENTITY on SOURCE tables without a primary key...")

        try:
            db = Database(connstr, retries=1)
            db.connect()

            # Build schema filter
            schema_list = "'{}'".format("','".join(schemas))

            # Get tables without PK that need REPLICA IDENTITY
            query = f"""
            SELECT n.nspname, c.relname,
                   CASE
                     WHEN i.indexrelid IS NOT NULL THEN
                       format('ALTER TABLE %I.%I REPLICA IDENTITY USING INDEX %I;',
                         n.nspname, c.relname, ic.relname)
                     ELSE
                       format('ALTER TABLE %I.%I REPLICA IDENTITY FULL;',
                         n.nspname, c.relname)
                   END as stmt
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_constraint pk ON pk.conrelid = c.oid AND pk.contype = 'p'
            LEFT JOIN LATERAL (
              SELECT i.indexrelid
              FROM pg_index i
              WHERE i.indrelid = c.oid
                AND i.indisunique AND i.indisvalid AND i.indpred IS NULL
              LIMIT 1
            ) i ON true
            LEFT JOIN pg_class ic ON ic.oid = i.indexrelid
            WHERE c.relkind = 'r'
              AND pk.oid IS NULL
              AND c.relreplident = 'd'
              AND n.nspname = ANY(ARRAY[{schema_list}])
            ORDER BY n.nspname, c.relname;
            """

            rows = db.fetch_all(query)
            modified = 0

            for row in rows:
                schema, table, stmt = row
                try:
                    db.execute(stmt)
                    modified += 1
                except DatabaseError as e:
                    logger.warn(f"  Failed to set REPLICA IDENTITY on {schema}.{table}: {e}")

            db.disconnect()

            if modified > 0:
                logger.ok(f"Set REPLICA IDENTITY on {modified} table(s)")
            else:
                logger.info("No tables need REPLICA IDENTITY changes")

            return modified

        except DatabaseError as e:
            raise ReplicationError(f"Failed to ensure REPLICA IDENTITY: {e}")

    # Publication management helpers (adapted from livesync.zip:lib/postgres.py)
    # Collaboration with Bruno Almeida (bruno@tigerdata.com)

    @staticmethod
    def get_publication_tables(connstr: str, pub_name: str) -> List[PGTable]:
        """Get list of tables in a publication.

        Args:
            connstr: SOURCE connection string
            pub_name: Publication name

        Returns:
            List of PGTable objects

        Raises:
            ReplicationError: If query fails
        """
        logger = get_logger()
        try:
            db = Database(connstr, retries=1)
            db.connect()

            rows = db.fetch_all(
                f"""
                SELECT schemaname, tablename
                FROM pg_publication_tables
                WHERE pubname = '{pub_name}'
                ORDER BY schemaname, tablename;
                """
            )

            db.disconnect()

            tables = [PGTable(name=row[1], schema=row[0]) for row in rows]
            logger.debug(f"Found {len(tables)} table(s) in publication '{pub_name}'")
            return tables

        except DatabaseError as e:
            raise ReplicationError(f"Failed to get publication tables: {e}")

    @staticmethod
    def add_table_to_publication(connstr: str, pub_name: str, table: PGTable) -> None:
        """Add a table to a publication.

        Args:
            connstr: SOURCE connection string
            pub_name: Publication name
            table: PGTable object to add

        Raises:
            ReplicationError: If operation fails
        """
        logger = get_logger()
        try:
            db = Database(connstr, retries=1)
            db.connect()

            db.execute(
                f"ALTER PUBLICATION {pub_name} ADD TABLE {table.full_name()};"
            )

            db.disconnect()
            logger.ok(f"Added table {table} to publication '{pub_name}'")

        except DatabaseError as e:
            if "already" in str(e).lower():
                logger.debug(f"Table {table} already in publication '{pub_name}'")
            else:
                raise ReplicationError(f"Failed to add table {table}: {e}")

    @staticmethod
    def remove_table_from_publication(connstr: str, pub_name: str, table: PGTable) -> None:
        """Remove a table from a publication.

        Args:
            connstr: SOURCE connection string
            pub_name: Publication name
            table: PGTable object to remove

        Raises:
            ReplicationError: If operation fails
        """
        logger = get_logger()
        try:
            db = Database(connstr, retries=1)
            db.connect()

            db.execute(
                f"ALTER PUBLICATION {pub_name} DROP TABLE {table.full_name()};"
            )

            db.disconnect()
            logger.ok(f"Removed table {table} from publication '{pub_name}'")

        except DatabaseError as e:
            if "does not exist" in str(e).lower() or "not part" in str(e).lower():
                logger.debug(f"Table {table} not in publication '{pub_name}'")
            else:
                raise ReplicationError(f"Failed to remove table {table}: {e}")
