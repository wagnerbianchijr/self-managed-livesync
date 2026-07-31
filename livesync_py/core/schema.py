"""Schema dump/restore and hypertable creation."""

import re
import subprocess
from pathlib import Path

from livesync_py.core.database import Database, DatabaseError
from livesync_py.logger import get_logger
from livesync_py.utils.subprocess_helper import (
    run_pg_dump,
    run_psql,
    SubprocessError,
)


class SchemaError(Exception):
    """Schema operation failed."""
    pass


class Schema:
    """Database schema operations."""

    @staticmethod
    def dump_structure(
        source: str,
        dump_file: Path,
        schemas: list,
    ) -> None:
        """Dump table structures from SOURCE (pre-data only).

        Args:
            source: SOURCE connection string
            dump_file: File to write dump to
            schemas: List of schema names to dump

        Raises:
            SchemaError: If dump fails
        """
        logger = get_logger()
        schema_list = ', '.join(schemas)
        logger.info(f"Dumping table structures from SOURCE (pre-data)...")

        try:
            dump_file.parent.mkdir(parents=True, exist_ok=True)

            for schema in schemas:
                run_pg_dump(
                    source,
                    dump_file,
                    schema=schema,
                    section='pre-data',
                    no_privileges=True,
                    no_owner=True,
                )

            logger.ok(f"Table structures dumped to {dump_file}")

        except SubprocessError as e:
            raise SchemaError(f"Failed to dump structures: {e}")

    @staticmethod
    def restore_structure(target: str, dump_file: Path) -> None:
        """Restore table structures to TARGET (pre-data only).

        Args:
            target: TARGET connection string
            dump_file: Dump file to restore from

        Raises:
            SchemaError: If restore fails
        """
        logger = get_logger()
        logger.info("Restoring table structures to TARGET...")

        try:
            db = Database(target, retries=1)
            db.connect()

            # Disable TimescaleDB background workers during restore
            try:
                db.execute("SELECT timescaledb_pre_restore();")
            except DatabaseError:
                pass

            db.disconnect()

            # Restore from dump using psql -f (handles multi-statement SQL)
            try:
                result = subprocess.run(
                    ['psql', target, '-f', str(dump_file)],
                    capture_output=True,
                    text=True,
                    encoding='utf-8',
                    check=False,
                )
                if result.returncode != 0:
                    logger.warn(f"Some DDL statements failed: {result.stderr}")
            except Exception as e:
                logger.warn(f"Failed to restore dump: {e}")

            # Re-enable background workers
            try:
                db = Database(target, retries=1)
                db.connect()
                db.execute("SELECT timescaledb_post_restore();")
                db.disconnect()
            except DatabaseError:
                pass

            logger.ok("Table structures restored to TARGET")

        except SubprocessError as e:
            raise SchemaError(f"Failed to restore structures: {e}")

    @staticmethod
    def dump_post_data(
        source: str,
        dump_file: Path,
        schemas: list,
    ) -> None:
        """Dump post-data DDL from SOURCE (indexes, constraints, triggers).

        Args:
            source: SOURCE connection string
            dump_file: File to write dump to
            schemas: List of schema names to dump

        Raises:
            SchemaError: If dump fails
        """
        logger = get_logger()
        logger.info("Dumping indexes, constraints, and triggers (post-data)...")

        try:
            dump_file.parent.mkdir(parents=True, exist_ok=True)

            for schema in schemas:
                run_pg_dump(
                    source,
                    dump_file,
                    schema=schema,
                    section='post-data',
                    no_privileges=True,
                    no_owner=True,
                )

            logger.ok(f"Post-data DDL dumped to {dump_file}")

        except SubprocessError as e:
            raise SchemaError(f"Failed to dump post-data DDL: {e}")

    @staticmethod
    def restore_post_data(target: str, dump_file: Path) -> None:
        """Restore post-data DDL to TARGET (indexes, constraints, triggers).

        Args:
            target: TARGET connection string
            dump_file: Dump file to restore from
        """
        logger = get_logger()
        logger.info("Applying indexes, constraints, and triggers to TARGET...")

        try:
            db = Database(target, retries=1)
            db.connect()

            # Disable background workers
            try:
                db.execute("SELECT timescaledb_pre_restore();")
            except DatabaseError:
                pass

            db.disconnect()

            # Restore post-data using psql -f (handles multi-statement SQL)
            result = subprocess.run(
                ['psql', target, '-f', str(dump_file)],
                capture_output=True,
                text=True,
                encoding='utf-8',
                check=False,
            )

            # Allow harmless errors (already exists, multiple PKs, etc.)
            if result.returncode != 0:
                error_msg = result.stderr
                harmless_patterns = [
                    'already exists',
                    'multiple primary keys',
                    'duplicate key value',
                    'ONLY option not supported',
                ]
                is_harmless = any(p in error_msg for p in harmless_patterns)
                if not is_harmless:
                    logger.warn(f"Post-data restore error: {error_msg}")

            # Re-enable background workers
            try:
                db = Database(target, retries=1)
                db.connect()
                db.execute("SELECT timescaledb_post_restore();")
                db.disconnect()
            except DatabaseError:
                pass

            logger.ok("Indexes, constraints, and triggers applied to TARGET")

        except Exception as e:
            raise SchemaError(f"Failed to restore post-data DDL: {e}")

    @staticmethod
    def create_hypertables(source: str, target: str, schemas: list) -> int:
        """Detect hypertables on SOURCE and create them on TARGET.

        Args:
            source: SOURCE connection string
            target: TARGET connection string
            schemas: List of schema names

        Returns:
            Number of hypertables created

        Raises:
            SchemaError: If operation fails
        """
        logger = get_logger()

        try:
            # Check if SOURCE has TimescaleDB
            src_db = Database(source, retries=1)
            src_db.connect()
            src_tsdb = src_db.fetch_one_scalar(
                "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';"
            )
            src_db.disconnect()

            if not src_tsdb:
                logger.info("SOURCE does not have TimescaleDB — skipping hypertable creation")
                return 0

            # Check if TARGET has TimescaleDB
            tgt_db = Database(target, retries=1)
            tgt_db.connect()
            tgt_tsdb = tgt_db.fetch_one_scalar(
                "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';"
            )
            tgt_db.disconnect()

            if not tgt_tsdb:
                logger.warn("TARGET does not have TimescaleDB — cannot create hypertables")
                return 0

            logger.info("Detecting hypertables on SOURCE...")

            # Build schema filter
            schema_list = "'{}'".format("','".join(schemas))

            # Get hypertables
            src_db = Database(source, retries=1)
            src_db.connect()

            query = f"""
            SELECT h.hypertable_schema,
                   h.hypertable_name,
                   d.column_name,
                   COALESCE(d.time_interval::text, d.integer_interval::text) AS chunk_interval
            FROM timescaledb_information.hypertables h
            JOIN timescaledb_information.dimensions d
              ON d.hypertable_schema = h.hypertable_schema
              AND d.hypertable_name = h.hypertable_name
            WHERE h.hypertable_schema = ANY(ARRAY[{schema_list}])
              AND d.dimension_number = 1
            ORDER BY h.hypertable_schema, h.hypertable_name;
            """

            rows = src_db.fetch_all(query)
            src_db.disconnect()

            if not rows:
                logger.info("No hypertables found in selected schema(s)")
                return 0

            # Create on TARGET
            tgt_db = Database(target, retries=1)
            tgt_db.connect()

            created = 0
            for schema, table, col_name, chunk_interval in rows:
                fqn = f"{schema}.{table}"

                # Check if already hypertable
                already = tgt_db.fetch_one_scalar(
                    f"""
                    SELECT count(*)
                    FROM timescaledb_information.hypertables
                    WHERE hypertable_schema = '{schema}'
                      AND hypertable_name = '{table}';
                    """
                )

                if already:
                    logger.info(f"  {fqn} — already a hypertable, skipping")
                    continue

                # Determine interval type
                if chunk_interval.isdigit():
                    interval_arg = chunk_interval
                else:
                    interval_arg = f"INTERVAL '{chunk_interval}'"

                try:
                    query = (
                        f"SELECT create_hypertable('{fqn}', '{col_name}', "
                        f"chunk_time_interval => {interval_arg});"
                    )
                    tgt_db.execute(query)
                    logger.ok(f"  Created hypertable {fqn} (column: {col_name}, interval: {chunk_interval})")
                    created += 1
                except DatabaseError as e:
                    logger.warn(f"  Failed to create hypertable {fqn}: {e}")

            tgt_db.disconnect()

            logger.ok(f"Hypertable creation complete ({created} created)")
            return created

        except DatabaseError as e:
            raise SchemaError(f"Failed to create hypertables: {e}")
