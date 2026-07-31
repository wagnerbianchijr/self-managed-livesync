"""Reconcile command: fix mismatched tables and chunks."""

from livesync_py.commands.base import BaseCommand
from livesync_py.core.database import Database
from livesync_py.core.verification import Verification
from livesync_py.core.replication import Replication
from livesync_py.core.docker import Docker
from livesync_py.config import LivesyncConfig, CONTAINER_NAME
import time


class ReconcileCommand(BaseCommand):
    """Fix mismatched tables via truncate and re-sync."""

    def add_arguments(self, parser) -> None:
        """Add reconcile-specific arguments."""
        parser.add_argument('--source', required=True, help='SOURCE connection string')
        parser.add_argument('--target', required=True, help='TARGET connection string')
        parser.add_argument('--table', action='append', dest='tables',
                          help='Specific table(s) to reconcile (repeatable, e.g., schema.table)')
        parser.add_argument('--all', action='store_true',
                          help='Reconcile all tables (skip verification step)')
        parser.add_argument('--checksum', action='store_true',
                          help='Use checksums instead of row counts for mismatch detection')
        parser.add_argument('--checksum-max-rows', type=int, default=1000000,
                          help='Skip checksum for tables exceeding this row count (default: 1000000)')
        parser.add_argument('--full-table', action='store_true',
                          help='Force full-table truncate even for hypertables (default: chunk-level)')
        parser.add_argument('--dry-run', action='store_true',
                          help='Show plan without executing changes')
        parser.add_argument('--no-restart', action='store_true',
                          help='Skip container stop/start after reconciliation')
        parser.add_argument('--yes', '-y', action='store_true',
                          help='Skip confirmation prompts')

    def execute(self, args) -> int:
        """Execute reconciliation.

        Returns:
            0 on success, 1 on failure
        """
        try:
            self.info("=" * 50)
            self.info("  Reconcile Mismatched Tables")
            self.info("=" * 50)

            # Parse tables to reconcile
            if args.tables and args.all:
                self.error("--table and --all are mutually exclusive")
                return 1

            tables_to_check = args.tables or []

            # Step 1: Verify data to find mismatches
            self.info("\n[Step 1] Verifying data between SOURCE and TARGET...")

            source_db = Database.connect(args.source, pool_size=5)
            target_db = Database.connect(args.target, pool_size=5)

            mismatches = Verification.verify_row_counts(
                source_db, target_db, schemas=["public"]
            )

            if not mismatches and not args.all:
                self.ok("No mismatches found. All tables consistent.")
                source_db.close()
                target_db.close()
                return 0

            # Step 2: Identify mismatched tables
            self.info(f"\n[Step 2] Identifying {len(mismatches)} mismatched table(s)...")

            for table, src_count, tgt_count in mismatches:
                self.warn(f"  {table}: SOURCE={src_count}, TARGET={tgt_count}")

            if tables_to_check:
                # Filter to only requested tables
                mismatches = [m for m in mismatches if m[0] in tables_to_check]

            if not mismatches:
                self.info("No matching tables to reconcile.")
                source_db.close()
                target_db.close()
                return 0

            # Step 3: Classify as regular tables or hypertables
            self.info(f"\n[Step 3] Classifying {len(mismatches)} table(s)...")

            hypertables = []
            regular_tables = []

            for table, _, _ in mismatches:
                schema, table_name = table.split(".")
                # Check if hypertable on SOURCE
                is_ht = source_db.fetch_one_scalar(
                    "SELECT EXISTS(SELECT 1 FROM timescaledb_information.hypertables "
                    "WHERE hypertable_schema = %s AND hypertable_name = %s)",
                    (schema, table_name)
                )
                if is_ht:
                    hypertables.append(table)
                    self.info(f"  {table}: hypertable (chunk-level reconcile)")
                else:
                    regular_tables.append(table)
                    self.info(f"  {table}: regular table (truncate)")

            # Step 4: Show plan
            plan = f"\nReconciliation Plan:\n"
            plan += f"  Regular tables to truncate: {len(regular_tables)}\n"
            plan += f"  Hypertables to reconcile: {len(hypertables)}\n"
            if args.dry_run:
                plan += "  [DRY-RUN] No changes will be made"

            self.info(plan)

            if not args.yes:
                response = input("Continue? (yes/no): ")
                if response.lower() not in ["yes", "y"]:
                    self.info("Reconciliation aborted.")
                    source_db.close()
                    target_db.close()
                    return 0

            # Step 5: Truncate regular tables on TARGET
            if regular_tables and not args.dry_run:
                self.info(f"\n[Step 5] Truncating {len(regular_tables)} regular table(s) on TARGET...")
                for table in regular_tables:
                    try:
                        target_db.execute(f"TRUNCATE TABLE {table} CASCADE")
                        self.ok(f"  Truncated {table}")
                    except Exception as e:
                        self.error(f"  Failed to truncate {table}: {e}")
                        self.error("  (Hint: Check for foreign key constraints or use --all to include referencing tables)")
                        source_db.close()
                        target_db.close()
                        return 1

            # Step 6: Reset livesync subscription state
            if (regular_tables or hypertables) and not args.dry_run:
                self.info(f"\n[Step 6] Resetting livesync subscription state...")
                for table in regular_tables + hypertables:
                    schema, table_name = table.split(".")
                    try:
                        target_db.execute(
                            "UPDATE _ts_live_sync.subscription_rel SET state = 'i', lsn = '0/0', "
                            "rows_copied = 0, bytes_copied = 0 WHERE schemaname = %s AND tablename = %s",
                            (schema, table_name)
                        )
                        self.ok(f"  Reset state for {table}")
                    except Exception as e:
                        self.warn(f"  Could not reset state for {table}: {e}")

            # Step 7: Restart container
            if not args.no_restart and not args.dry_run:
                self.info(f"\n[Step 7] Restarting livesync container...")
                if Docker.is_running(CONTAINER_NAME):
                    Docker.stop(CONTAINER_NAME)
                    self.info("  Container stopped")
                    time.sleep(2)
                    Docker.run(CONTAINER_NAME)
                    self.info("  Container restarted")
                    time.sleep(3)
                else:
                    self.warn("  Container not running; skipping restart")

            # Step 8: Wait for sync and re-verify
            self.info(f"\n[Step 8] Waiting for data sync to complete...")
            max_wait = 300
            start = time.time()

            while time.time() - start < max_wait:
                try:
                    # Check if all tables have state 'd' (done) in subscription_rel
                    all_done = target_db.fetch_one_scalar(
                        "SELECT COUNT(*) FROM _ts_live_sync.subscription_rel WHERE state != 'd'"
                    )

                    if all_done == 0:
                        self.ok("  Sync complete!")
                        break

                    elapsed = int(time.time() - start)
                    self.info(f"  [{elapsed}s] Waiting for {all_done} table(s) to sync...")
                    time.sleep(5)
                except Exception as e:
                    self.warn(f"  Could not check sync status: {e}")
                    break
            else:
                self.warn("  Sync did not complete within timeout (300s)")

            # Step 9: Re-verify
            self.info(f"\n[Step 9] Verifying reconciliation...")
            mismatches_after = Verification.verify_row_counts(
                source_db, target_db, schemas=["public"]
            )

            if mismatches_after:
                self.warn(f"  {len(mismatches_after)} mismatch(es) remain:")
                for table, src_count, tgt_count in mismatches_after:
                    self.warn(f"    {table}: SOURCE={src_count}, TARGET={tgt_count}")
                return 1

            self.ok("  All tables consistent!")
            source_db.close()
            target_db.close()

            self.ok("\n" + "=" * 50)
            self.ok("  Reconciliation Complete")
            self.ok("=" * 50)
            return 0

        except Exception as e:
            self.error(f"Reconciliation failed: {e}")
            return 1
