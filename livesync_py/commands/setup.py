"""Setup command: orchestrate full livesync setup."""

import sys
from pathlib import Path

from livesync_py.commands.base import BaseCommand
from livesync_py.commands.start import StartCommand
from livesync_py.config import LivesyncConfig, DEFAULT_ENV_FILE, DUMP_DIR
from livesync_py.core.connectivity import Connectivity, ConnectivityError
from livesync_py.core.docker import Docker
from livesync_py.core.replication import Replication, ReplicationError
from livesync_py.core.schema import Schema, SchemaError
from livesync_py.utils.env import EnvManager
from livesync_py.utils.uri import mask_uri


class SetupCommand(BaseCommand):
    """Full setup: prerequisites, GUCs, publication, schema sync, hypertable creation, container start."""

    def add_arguments(self, parser) -> None:
        """Add setup-specific arguments."""
        parser.add_argument('--source', required=True, help='SOURCE connection string')
        parser.add_argument('--target', required=True, help='TARGET connection string')
        parser.add_argument('--schema', action='append', required=True, dest='schemas',
                          help='Schema to replicate (repeatable)')
        parser.add_argument('--publication', default='tiger_livesync_pub',
                          help='Publication name (default: tiger_livesync_pub)')
        parser.add_argument('--subscription', default='tiger_livesync_sub',
                          help='Subscription name (default: tiger_livesync_sub)')
        parser.add_argument('--env-file', type=Path, default=DEFAULT_ENV_FILE,
                          help='Path to .env file')
        parser.add_argument('--skip-guc-config', action='store_true',
                          help='Skip SOURCE GUC configuration')
        parser.add_argument('--skip-publication', action='store_true',
                          help='Skip publication creation')
        parser.add_argument('--skip-schema-sync', action='store_true',
                          help='Skip schema dump/restore')
        parser.add_argument('--skip-hypertable-creation', action='store_true',
                          help='Skip hypertable creation on TARGET')
        parser.add_argument('--defer-indexes', action='store_true',
                          help='Defer indexes/constraints until after data sync')
        parser.add_argument('--skip-livesync-docker', action='store_true',
                          help='Skip starting livesync container (if already running)')
        parser.add_argument('--dry-run', action='store_true',
                          help='Validate without making changes')
        parser.add_argument('--yes', '-y', action='store_true',
                          help='Skip confirmation prompts')

    def execute(self, args) -> int:
        """Execute setup.

        Returns:
            0 on success, 1 on failure
        """
        # Build config
        self.config = LivesyncConfig(
            source=args.source,
            target=args.target,
            schemas=args.schemas,
            publication=args.publication,
            subscription=args.subscription,
            env_file=args.env_file,
            skip_guc=args.skip_guc_config,
            skip_pub=args.skip_publication,
            skip_schema=args.skip_schema_sync,
            skip_hypertable=args.skip_hypertable_creation,
            defer_indexes=args.defer_indexes,
            skip_docker=args.skip_livesync_docker,
            dry_run=args.dry_run,
            yes=args.yes,
        )

        self.info("=" * 42)
        self.info("  Live-Sync Setup")
        self.info("=" * 42)

        self.info(f"SOURCE:       {mask_uri(self.config.source)}")
        self.info(f"TARGET:       {mask_uri(self.config.target)}")
        self.info(f"SCHEMA(S):    {', '.join(self.config.schemas)}")
        self.info(f"PUBLICATION:  {self.config.publication}")
        self.info(f"ENV FILE:     {self.config.env_file}")

        if self.config.dry_run:
            self.info("MODE:         dry-run (no changes will be made)")

        try:
            # Step 1: Test connectivity
            self.info("\n[Step 1] Testing connectivity...")
            Connectivity.test(self.config.source, "SOURCE")
            Connectivity.test(self.config.target, "TARGET")

            # Step 2: Write .env file
            self.info("\n[Step 2] Writing environment file...")
            if self.config.dry_run:
                self.info(f"[dry-run] Would write env file to {self.config.env_file}")
            else:
                EnvManager.save(self.config, self.config.env_file)

            # Step 3: Pull Docker images
            self.info("\n[Step 3] Pulling Docker images...")
            Docker.pull_image(self.config.livesync_image)

            # Step 4: Configure SOURCE GUCs
            if self.config.skip_guc:
                self.info("\n[Step 4] Skipping GUC configuration (--skip-guc-config)")
            else:
                self.info("\n[Step 4] Configuring SOURCE GUCs...")
                if self.config.dry_run:
                    self.info("[dry-run] Would configure wal_level=logical, max_wal_senders=30, etc.")
                else:
                    try:
                        Replication.configure_gucs(self.config.source)
                        self.warn("PostgreSQL restart required. Press ENTER when ready, or Ctrl+C to abort.")
                        if not self.config.yes:
                            input()
                        Replication.verify_gucs(self.config.source)
                    except ReplicationError as e:
                        self.error(f"GUC configuration failed: {e}")
                        return 1

            # Step 5: Create publication
            if self.config.skip_pub:
                self.info("\n[Step 5] Skipping publication creation (--skip-publication)")
            else:
                self.info("\n[Step 5] Creating publication...")
                if self.config.dry_run:
                    self.info(f"[dry-run] Would create publication '{self.config.publication}'")
                else:
                    try:
                        Replication.create_publication(
                            self.config.source,
                            self.config.publication,
                            self.config.schemas,
                        )
                    except ReplicationError as e:
                        self.error(f"Publication creation failed: {e}")
                        return 1

            # Step 6: Ensure replica identity
            self.info("\n[Step 6] Ensuring REPLICA IDENTITY on tables...")
            if self.config.dry_run:
                self.info("[dry-run] Would check and set REPLICA IDENTITY on tables without PKs")
            else:
                try:
                    Replication.ensure_replica_identity(self.config.source, self.config.schemas)
                except ReplicationError as e:
                    self.warn(f"REPLICA IDENTITY setup failed: {e}")

            # Step 7: Dump and restore schema
            if self.config.skip_schema:
                self.info("\n[Step 7] Skipping schema sync (--skip-schema-sync)")
            else:
                self.info("\n[Step 7] Syncing schema structure...")
                if self.config.dry_run:
                    self.info("[dry-run] Would dump and restore table structures")
                else:
                    dump_file = DUMP_DIR / "schemas-pre-data.sql"
                    try:
                        Schema.dump_structure(self.config.source, dump_file, self.config.schemas)
                        Schema.restore_structure(self.config.target, dump_file)
                    except SchemaError as e:
                        self.error(f"Schema sync failed: {e}")
                        return 1

            # Step 8: Create hypertables on TARGET
            if self.config.skip_hypertable:
                self.info("\n[Step 8] Skipping hypertable creation (--skip-hypertable-creation)")
            else:
                self.info("\n[Step 8] Creating hypertables on TARGET...")
                if self.config.dry_run:
                    self.info("[dry-run] Would detect and create hypertables")
                else:
                    try:
                        Schema.create_hypertables(
                            self.config.source,
                            self.config.target,
                            self.config.schemas,
                        )
                    except SchemaError as e:
                        self.error(f"Hypertable creation failed: {e}")
                        return 1

            # Step 9: Apply post-data DDL (unless deferred)
            if not self.config.defer_indexes:
                self.info("\n[Step 9] Applying indexes and constraints...")
                if self.config.dry_run:
                    self.info("[dry-run] Would apply post-data DDL")
                else:
                    dump_file = DUMP_DIR / "schemas-post-data.sql"
                    try:
                        Schema.dump_post_data(self.config.source, dump_file, self.config.schemas)
                        Schema.restore_post_data(self.config.target, dump_file)
                    except SchemaError as e:
                        self.warn(f"Post-data DDL application failed: {e}")
            else:
                self.info("\n[Step 9] Skipping indexes/constraints (--defer-indexes)")

            # Step 10: Start container
            if self.config.skip_docker:
                self.info("\n[Step 10] Skipping livesync container start (--skip-livesync-docker)")
            else:
                self.info("\n[Step 10] Starting livesync container...")
                if self.config.dry_run:
                    self.info("[dry-run] Would start livesync container")
                else:
                    start_cmd = StartCommand(self.config)
                    start_cmd.config = self.config
                    # Create mock args with env_file
                    class MockArgs:
                        env_file = str(self.config.env_file)
                    exit_code = start_cmd.execute(MockArgs())
                    if exit_code != 0:
                        return exit_code

            self.ok("\n" + "=" * 42)
            self.ok("  Setup Complete")
            self.ok("=" * 42)
            return 0

        except Exception as e:
            self.error(f"Setup failed: {e}")
            return 1
