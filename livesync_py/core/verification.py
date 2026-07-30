"""Data verification and reconciliation."""

import hashlib
from typing import Tuple, List, Optional

from livesync_py.core.database import Database, DatabaseError
from livesync_py.logger import get_logger


class VerificationError(Exception):
    """Verification operation failed."""
    pass


class Verification:
    """Verify data consistency between SOURCE and TARGET."""

    @staticmethod
    def get_row_count(connstr: str, table: str) -> int:
        """Get row count for a table.

        Args:
            connstr: Connection string
            table: Table name (schema.table)

        Returns:
            Number of rows

        Raises:
            VerificationError: If query fails
        """
        try:
            db = Database(connstr, retries=1)
            db.connect()
            count = db.fetch_one_scalar(f"SELECT count(*) FROM {table};")
            db.disconnect()
            return count or 0
        except DatabaseError as e:
            raise VerificationError(f"Failed to get row count for {table}: {e}")

    @staticmethod
    def get_table_checksum(
        connstr: str,
        table: str,
        max_rows: int = 1000000,
    ) -> Optional[str]:
        """Get MD5 checksum of table data.

        Args:
            connstr: Connection string
            table: Table name (schema.table)
            max_rows: Skip checksum if table exceeds this many rows

        Returns:
            MD5 checksum string, or None if skipped

        Raises:
            VerificationError: If query fails
        """
        try:
            db = Database(connstr, retries=1)
            db.connect()

            # Check row count
            count = db.fetch_one_scalar(f"SELECT count(*) FROM {table};")
            if count and count > max_rows:
                db.disconnect()
                return None

            # Get all rows and compute checksum
            rows = db.fetch_all(f"SELECT * FROM {table} ORDER BY 1;")
            db.disconnect()

            if not rows:
                return hashlib.md5(b'').hexdigest()

            # Convert rows to string and hash
            row_strings = '\n'.join(str(row) for row in rows)
            return hashlib.md5(row_strings.encode()).hexdigest()

        except DatabaseError as e:
            raise VerificationError(f"Failed to get checksum for {table}: {e}")

    @staticmethod
    def list_published_tables(source: str, publication: str) -> List[str]:
        """List all tables in a publication on SOURCE.

        Args:
            source: SOURCE connection string
            publication: Publication name

        Returns:
            List of table names (schema.table)

        Raises:
            VerificationError: If query fails
        """
        try:
            db = Database(source, retries=1)
            db.connect()
            tables = db.fetch_all_scalar(
                f"""
                SELECT schemaname || '.' || tablename
                FROM pg_publication_tables
                WHERE pubname = '{publication}'
                ORDER BY 1;
                """
            )
            db.disconnect()
            return tables or []
        except DatabaseError as e:
            raise VerificationError(f"Failed to list published tables: {e}")

    @staticmethod
    def verify_row_counts(
        source: str,
        target: str,
        publication: str,
    ) -> Tuple[int, int, List[Tuple[str, int, int]]]:
        """Verify row counts match between SOURCE and TARGET.

        Args:
            source: SOURCE connection string
            target: TARGET connection string
            publication: Publication name

        Returns:
            Tuple of (matching_count, mismatched_count, mismatches_list)
            where mismatches_list is [(table, source_count, target_count), ...]

        Raises:
            VerificationError: If verification fails
        """
        logger = get_logger()
        logger.info("Verifying row counts between SOURCE and TARGET...")

        try:
            tables = Verification.list_published_tables(source, publication)

            matching = 0
            mismatches = []

            for table in tables:
                src_count = Verification.get_row_count(source, table)
                tgt_count = Verification.get_row_count(target, table)

                if src_count == tgt_count:
                    logger.ok(f"  {table}: {src_count} rows")
                    matching += 1
                else:
                    logger.warn(f"  {table}: SOURCE={src_count}, TARGET={tgt_count}")
                    mismatches.append((table, src_count, tgt_count))

            total_mismatched = len(mismatches)
            if total_mismatched == 0:
                logger.ok(f"All {matching} table(s) match")
            else:
                logger.error(f"{total_mismatched} table(s) have mismatched row counts")

            return matching, total_mismatched, mismatches

        except VerificationError as e:
            raise VerificationError(f"Row count verification failed: {e}")

    @staticmethod
    def verify_checksums(
        source: str,
        target: str,
        publication: str,
        max_rows: int = 1000000,
    ) -> Tuple[int, int, List[Tuple[str, str, str]]]:
        """Verify data checksums match between SOURCE and TARGET.

        Args:
            source: SOURCE connection string
            target: TARGET connection string
            publication: Publication name
            max_rows: Skip checksum for tables exceeding this many rows

        Returns:
            Tuple of (matching_count, mismatched_count, mismatches_list)
            where mismatches_list is [(table, source_checksum, target_checksum), ...]

        Raises:
            VerificationError: If verification fails
        """
        logger = get_logger()
        logger.info(f"Verifying data checksums (skipping tables > {max_rows} rows)...")

        try:
            tables = Verification.list_published_tables(source, publication)

            matching = 0
            skipped = 0
            mismatches = []

            for table in tables:
                src_checksum = Verification.get_table_checksum(source, table, max_rows)
                if src_checksum is None:
                    logger.info(f"  {table}: skipped (exceeds max_rows)")
                    skipped += 1
                    continue

                tgt_checksum = Verification.get_table_checksum(target, table, max_rows)

                if src_checksum == tgt_checksum:
                    logger.ok(f"  {table}: {src_checksum[:8]}...")
                    matching += 1
                else:
                    logger.warn(
                        f"  {table}: SOURCE={src_checksum[:8]}... "
                        f"TARGET={tgt_checksum[:8] if tgt_checksum else 'None'}..."
                    )
                    mismatches.append((table, src_checksum, tgt_checksum))

            total_mismatched = len(mismatches)
            logger.info(f"Checksums: {matching} matched, {skipped} skipped, {total_mismatched} mismatched")

            return matching, total_mismatched, mismatches

        except VerificationError as e:
            raise VerificationError(f"Checksum verification failed: {e}")
