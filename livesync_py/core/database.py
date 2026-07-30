"""PostgreSQL database operations wrapper."""

import time
from typing import Any, List, Optional, Tuple

try:
    import psycopg2
    import psycopg2.extras
except ImportError:
    psycopg2 = None

from livesync_py.logger import get_logger


class DatabaseError(Exception):
    """Database operation failed."""
    pass


class Database:
    """Wrapper around psycopg2 connection for safe database operations."""

    def __init__(self, connstr: str, retries: int = 3, retry_delay: int = 3):
        """Initialize database connection (lazy).

        Args:
            connstr: PostgreSQL connection string
            retries: Number of connection retries
            retry_delay: Delay between retries in seconds
        """
        if psycopg2 is None:
            raise DatabaseError("psycopg2 not installed. Run: pip install psycopg2-binary")

        self.connstr = connstr
        self.retries = retries
        self.retry_delay = retry_delay
        self.conn: Optional[psycopg2.extensions.connection] = None

    def connect(self) -> None:
        """Connect to database with retries.

        Raises:
            DatabaseError: If connection fails after retries
        """
        logger = get_logger()
        attempt = 1

        while attempt <= self.retries:
            try:
                self.conn = psycopg2.connect(self.connstr)
                logger.ok("Database connected")
                return
            except psycopg2.Error as e:
                if attempt < self.retries:
                    logger.warn(
                        f"Connection attempt {attempt}/{self.retries} failed. "
                        f"Retrying in {self.retry_delay}s..."
                    )
                    time.sleep(self.retry_delay)
                else:
                    logger.error(f"Database connection failed: {e}")
                    raise DatabaseError(f"Failed to connect: {e}")
                attempt += 1

    def disconnect(self) -> None:
        """Close database connection."""
        if self.conn:
            self.conn.close()
            self.conn = None

    def _ensure_connected(self) -> None:
        """Ensure connection is open."""
        if self.conn is None:
            self.connect()

    def execute(self, query: str, params: Optional[Tuple] = None) -> None:
        """Execute a query without returning results.

        Args:
            query: SQL query
            params: Query parameters (optional)
        """
        self._ensure_connected()
        try:
            with self.conn.cursor() as cur:
                cur.execute(query, params or ())
            self.conn.commit()
        except psycopg2.Error as e:
            self.conn.rollback()
            raise DatabaseError(f"Query execution failed: {e}")

    def fetch_one(
        self, query: str, params: Optional[Tuple] = None
    ) -> Optional[Tuple]:
        """Execute query and return first row.

        Args:
            query: SQL query
            params: Query parameters (optional)

        Returns:
            First row as tuple, or None if no results
        """
        self._ensure_connected()
        try:
            with self.conn.cursor() as cur:
                cur.execute(query, params or ())
                return cur.fetchone()
        except psycopg2.Error as e:
            raise DatabaseError(f"Query execution failed: {e}")

    def fetch_all(
        self, query: str, params: Optional[Tuple] = None
    ) -> List[Tuple]:
        """Execute query and return all rows.

        Args:
            query: SQL query
            params: Query parameters (optional)

        Returns:
            List of rows as tuples
        """
        self._ensure_connected()
        try:
            with self.conn.cursor() as cur:
                cur.execute(query, params or ())
                return cur.fetchall()
        except psycopg2.Error as e:
            raise DatabaseError(f"Query execution failed: {e}")

    def fetch_one_scalar(
        self, query: str, params: Optional[Tuple] = None
    ) -> Optional[Any]:
        """Execute query and return first column of first row.

        Args:
            query: SQL query
            params: Query parameters (optional)

        Returns:
            First column value, or None if no results
        """
        row = self.fetch_one(query, params)
        return row[0] if row else None

    def fetch_all_scalar(
        self, query: str, params: Optional[Tuple] = None
    ) -> List[Any]:
        """Execute query and return first column of all rows.

        Args:
            query: SQL query
            params: Query parameters (optional)

        Returns:
            List of first column values
        """
        rows = self.fetch_all(query, params)
        return [row[0] for row in rows]

    def __enter__(self):
        """Context manager entry."""
        self.connect()
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        """Context manager exit."""
        self.disconnect()
