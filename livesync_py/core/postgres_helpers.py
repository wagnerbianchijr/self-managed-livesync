"""PostgreSQL helper classes for table and publication introspection.

Collaboration with Bruno Almeida (bruno@tigerdata.com)
Adapted from livesync.zip:lib/postgres.py
"""

import logging
from enum import Enum
from typing import Optional

import psycopg2
from psycopg2.extras import RealDictCursor, RealDictRow

logger = logging.getLogger(__name__)


class ReplicationIdentity(Enum):
    """Replica identity types for logical replication."""
    DEFAULT = "d"  # Uses primary key if exists; otherwise no replica identity
    NOTHING = "n"  # No replica identity is logged
    FULL = "f"  # All columns are logged as the replica identity
    INDEX = "i"  # A specific unique index is used as the replica identity


class PGTable:
    """Represents a PostgreSQL table with schema and name metadata."""

    def __init__(self, name: str, schema: str = "public") -> None:
        """Initialize PGTable.

        Args:
            name: Table name (or "schema.table" format)
            schema: Schema name (default: public)
        """
        if name and "." in name:
            self.schema, self.name = name.split(".", 1)
        else:
            self.schema = schema
            self.name = name

    def __repr__(self) -> str:
        return f"{self.schema}.{self.name}"

    def __eq__(self, other) -> bool:
        """Compare two PGTable objects for equality."""
        if isinstance(other, PGTable):
            return self.name == other.name and self.schema == other.schema
        elif isinstance(other, str):
            return self.name == other
        return False

    def full_name(self) -> str:
        """Return full qualified table name (schema.table)."""
        return f"{self.schema}.{self.name}"

    def oid(self, conn: psycopg2.extensions.connection) -> int:
        """Get the OID of the table.

        Args:
            conn: PostgreSQL connection

        Returns:
            OID or -1 if not found
        """
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT oid FROM pg_class WHERE relname = %s AND relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = %s);",
                (self.name, self.schema),
            )
            r = cur.fetchone()
        return r["oid"] if r else -1

    def primary_key(self, conn: psycopg2.extensions.connection) -> Optional[RealDictRow]:
        """Check if table has a primary key.

        Args:
            conn: PostgreSQL connection

        Returns:
            Primary key details or None
        """
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                """
                SELECT *
                FROM pg_index i
                JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
                WHERE i.indrelid = %s::regclass AND i.indisprimary;
                """,
                (self.full_name(),),
            )
            return cur.fetchone()

    def unique_indexes(self, conn: psycopg2.extensions.connection) -> Optional[RealDictRow]:
        """Check if table has unique indexes.

        Args:
            conn: PostgreSQL connection

        Returns:
            Unique index count or None
        """
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                """
                SELECT COUNT(*) as unique_count
                FROM pg_index i
                JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
                WHERE i.indrelid = %s::regclass AND i.indisunique;
                """,
                (self.full_name(),),
            )
            return cur.fetchone()

    def replica_identity(self, conn: psycopg2.extensions.connection) -> str:
        """Get the replica identity type.

        Args:
            conn: PostgreSQL connection

        Returns:
            Replica identity type name (DEFAULT, NOTHING, FULL, INDEX) or empty string
        """
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT relreplident FROM pg_class WHERE oid = %s::regclass;",
                (self.full_name(),),
            )
            r = cur.fetchone()

        if r:
            return ReplicationIdentity(r["relreplident"]).name
        else:
            return ""

    def has_pgtoast_columns(self, conn: psycopg2.extensions.connection) -> bool:
        """Check if table has TOAST (large object) columns.

        Args:
            conn: PostgreSQL connection

        Returns:
            True if table has TOAST columns
        """
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                """
                SELECT COUNT(*) as toast_count
                FROM pg_attribute
                WHERE attrelid = %s::regclass AND attstorage = 'x';
                """,
                (self.full_name(),),
            )
            r = cur.fetchone()
        return r.get("toast_count", 0) > 0 if r else False


class PGPublication:
    """Manage publications for logical replication."""

    def __init__(self, conn: psycopg2.extensions.connection, publication_name: str) -> None:
        """Initialize PGPublication.

        Args:
            conn: PostgreSQL connection
            publication_name: Name of the publication
        """
        self.conn = conn
        self.publication_name = publication_name

    def exists(self) -> bool:
        """Check if publication exists.

        Returns:
            True if publication exists
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT 1 FROM pg_publication WHERE pubname = %s",
                (self.publication_name,),
            )
            return cur.fetchone() is not None

    def create(self, options: str = "WITH (publish_via_partition_root=true)") -> None:
        """Create publication.

        Args:
            options: CREATE PUBLICATION options
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(f"CREATE PUBLICATION {self.publication_name} {options}")
        self.conn.commit()

    def drop(self) -> None:
        """Drop publication."""
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(f"DROP PUBLICATION {self.publication_name}")
        self.conn.commit()

    def add_table(self, table: str | PGTable) -> None:
        """Add table to publication.

        Args:
            table: Table name or PGTable object
        """
        table_name = table.full_name() if isinstance(table, PGTable) else table
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            try:
                cur.execute(f"ALTER PUBLICATION {self.publication_name} ADD TABLE {table_name}")
            except psycopg2.errors.DuplicateObject:
                logger.info(f"Table {table_name} already in publication {self.publication_name}")
                self.conn.rollback()
            except Exception as e:
                logger.error(f"Failed to add table {table_name}: {e}")
                raise
        self.conn.commit()

    def remove_table(self, table: str | PGTable) -> None:
        """Remove table from publication.

        Args:
            table: Table name or PGTable object
        """
        table_name = table.full_name() if isinstance(table, PGTable) else table
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            try:
                cur.execute(f"ALTER PUBLICATION {self.publication_name} DROP TABLE {table_name}")
            except (psycopg2.errors.UndefinedObject, psycopg2.errors.InvalidParameterValue):
                logger.info(f"Table {table_name} not in publication {self.publication_name}")
                self.conn.rollback()
            except Exception as e:
                logger.error(f"Failed to remove table {table_name}: {e}")
                raise
        self.conn.commit()

    def list_tables(self) -> list[PGTable]:
        """List all tables in publication.

        Returns:
            List of PGTable objects
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT schemaname, tablename FROM pg_publication_tables WHERE pubname = %s",
                (self.publication_name,),
            )
            return [PGTable(name=row["tablename"], schema=row["schemaname"]) for row in cur.fetchall()]


class PGReplicationSlot:
    """Manage replication slots for logical replication."""

    def __init__(self, conn: psycopg2.extensions.connection, slot_name: str) -> None:
        """Initialize PGReplicationSlot.

        Args:
            conn: PostgreSQL connection
            slot_name: Name of the replication slot
        """
        self.conn = conn
        self.slot_name = slot_name

    def exists(self) -> bool:
        """Check if replication slot exists.

        Returns:
            True if slot exists
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT 1 FROM pg_replication_slots WHERE slot_name = %s",
                (self.slot_name,),
            )
            return cur.fetchone() is not None

    def create(self, output_plugin: str = "pgoutput") -> None:
        """Create replication slot.

        Args:
            output_plugin: Output plugin name (default: pgoutput)
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT pg_create_logical_replication_slot(%s, %s)",
                (self.slot_name, output_plugin),
            )
        self.conn.commit()

    def drop(self) -> None:
        """Drop replication slot."""
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute("SELECT pg_drop_replication_slot(%s)", (self.slot_name,))
        self.conn.commit()

    def get_lag(self) -> Optional[int]:
        """Get replication lag in bytes.

        Returns:
            Lag in bytes or -1 if slot not found
        """
        with self.conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT pg_current_wal_lsn() - confirmed_flush_lsn as replication_lag FROM pg_replication_slots WHERE slot_name = %s",
                (self.slot_name,),
            )
            r = cur.fetchone()
        return r["replication_lag"] if r else -1
