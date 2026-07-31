# Live Sync — PostgreSQL to TimescaleDB Replication Wrapper

[![bash](https://img.shields.io/badge/bash-5.1+-4EAA25?logo=gnu-bash)](bash/)
[![python](https://img.shields.io/badge/python-3.10+-3776AB?logo=python)](livesync_py/)
[![postgresql](https://img.shields.io/badge/postgresql-13.5+-336791?logo=postgresql)](https://www.postgresql.org/)
[![timescaledb](https://img.shields.io/badge/timescaledb-2.x+-00A9E0)](https://www.timescale.com/)

Manage PostgreSQL logical replication to TimescaleDB targets with either **bash** (original) or **Python OOP** (modern) implementations.

**Status:** ✅ Feature-parity achieved. Both versions fully tested against production databases (PostgreSQL 18.3 → TimescaleDB on Tiger Cloud).

---

## Quick Start

### Python Version (Recommended)

```bash
cd /root/livesync-repo

export SOURCE="postgres://user:PASSWORD@host:5432/dbname?sslmode=require"
export TARGET="postgres://user:PASSWORD@host:5432/dbname?sslmode=require"

# Setup replication
python3 -m livesync_py.main setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema \
  --skip-guc-config \
  --yes

# Verify data sync
python3 -m livesync_py.main verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema
```

### Bash Version (Legacy)

```bash
cd /root/livesync-repo

export SOURCE="postgres://user:PASSWORD@host:5432/dbname?sslmode=require"
export TARGET="postgres://user:PASSWORD@host:5432/dbname?sslmode=require"

# Setup replication
bash/livesync.sh setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema \
  --yes

# Verify data sync
bash/livesync.sh verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema
```

---

## Repository Structure

```
├── bash/                  # Original bash livesync.sh version
├── livesync_py/           # Python OOP port (recommended)
│   ├── README.md          # Python-specific documentation
│   ├── main.py            # CLI entry point
│   ├── config.py          # Configuration schema
│   ├── logger.py          # Logging system
│   ├── commands/          # Command implementations
│   ├── core/              # Business logic
│   └── utils/             # Utility functions
├── lib/                   # Shared utilities (PostgreSQL helpers)
├── scripts/               # Test and setup helper scripts
├── tests/                 # Test scenarios and fixtures
├── docs/                  # Documentation
├── livesync              # CLI wrapper (calls livesync_py.main)
└── README.md             # This file
```

---

## Testing Both Versions

Complete test sequence against real databases:

### Setup & Test Python Version

```bash
cd /root/livesync-repo

export SOURCE="postgres://postgres:PASSWORD@130.131.194.46:5432/fleet_service?sslmode=require"
export TARGET="postgres://tsdbadmin:PASSWORD@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"

# 1. Clean TARGET state
psql "$TARGET" <<'EOF'
DROP SCHEMA IF EXISTS bianchi CASCADE;
DELETE FROM _ts_live_sync.subscription_audit;
DELETE FROM _ts_live_sync.subscription_rel_copy_progress;
DELETE FROM _ts_live_sync.subscription_rel;
DELETE FROM _ts_live_sync.subscription;
EOF

# 2. Drop replication slot on SOURCE
psql "$SOURCE" -c "SELECT pg_drop_replication_slot('live_sync_tiger_livesync_sub');" 2>/dev/null || true

# 3. Stop container
docker stop $(docker ps | grep livesync | awk '{print $1}') 2>/dev/null || true

# 4. Clean pycache
find . -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null || true

# 5. Run Python setup
python3 -m livesync_py.main setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema bianchi \
  --skip-guc-config \
  --yes

# 6. Verify
python3 -m livesync_py.main verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema bianchi
```

### Setup & Test Bash Version

```bash
cd /root/livesync-repo

export SOURCE="postgres://postgres:PASSWORD@130.131.194.46:5432/fleet_service?sslmode=require"
export TARGET="postgres://tsdbadmin:PASSWORD@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"

# 1. Clean TARGET state
psql "$TARGET" <<'EOF'
DROP SCHEMA IF EXISTS bianchi CASCADE;
DELETE FROM _ts_live_sync.subscription_audit;
DELETE FROM _ts_live_sync.subscription_rel_copy_progress;
DELETE FROM _ts_live_sync.subscription_rel;
DELETE FROM _ts_live_sync.subscription;
EOF

# 2. Drop replication slot on SOURCE
psql "$SOURCE" -c "SELECT pg_drop_replication_slot('live_sync_tiger_livesync_sub');" 2>/dev/null || true

# 3. Stop container
docker stop $(docker ps | grep livesync | awk '{print $1}') 2>/dev/null || true

# 4. Run bash setup
bash/livesync.sh setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema bianchi \
  --yes

# 5. Verify
bash/livesync.sh verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema bianchi
```

---

## Bash Version Documentation

Below is comprehensive documentation for the bash version (`bash/livesync.sh`). The Python version has identical CLI interface — see [livesync_py/README.md](livesync_py/README.md) for Python-specific architecture details.

### Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Commands Reference](#commands-reference)
  - [setup](#setup)
  - [start](#start)
  - [stop](#stop)
  - [logs](#logs)
  - [status](#status)
  - [check](#check)
  - [check-connectivity](#check-connectivity)
  - [verify](#verify)
  - [reconcile](#reconcile)
  - [apply-indexes](#apply-indexes)
  - [refresh-publication](#refresh-publication)
  - [cutover](#cutover)
  - [cleanup](#cleanup)
  - [update-check](#update-check)
- [Global Options](#global-options)
- [Setup Flow](#setup-flow)
- [Hypertable Support](#hypertable-support)
- [Deferred Indexes](#deferred-indexes)
- [Multiple Schemas](#multiple-schemas)
- [Dry Run Mode](#dry-run-mode)
- [Data Verification](#data-verification)
- [Logging](#logging)
- [Environment File](#environment-file)
- [Docker Images](#docker-images)
- [Testing](#testing)
- [Changelog](#changelog)
- [Troubleshooting](#troubleshooting)

---

## Overview

`livesync.sh` automates the process of setting up logical replication from a self-managed PostgreSQL database (SOURCE) to a TimescaleDB instance (TARGET) using the [timescale/live-sync](https://hub.docker.com/r/timescale/live-sync) Docker image.

**What it does:**

1. Checks and installs prerequisites (Docker, psql, pg_dump, curl)
2. Checks for newer Docker image versions on Docker Hub
3. Configures SOURCE database GUCs for logical replication
4. Creates a publication on SOURCE for the specified schema(s)
5. Dumps the schema from SOURCE and restores it on TARGET (with optional deferred indexes)
6. Detects hypertables on SOURCE and creates them on TARGET (empty, before data sync)
7. Checks TimescaleDB version compatibility between SOURCE and TARGET
8. Starts the live-sync container to replicate data
9. Waits for initial sync and automatically verifies data consistency
10. Reconciles data mismatches surgically — **chunk-level** for hypertables, table-level for regular tables
11. Cleans up everything (container, state, schemas, publication) for a fresh start

---

## Architecture

```
┌──────────────────┐                          ┌──────────────────┐
│                  │    Logical Replication   │                  │
│  SOURCE          │ ──────────────────────►  │  TARGET          │
│  (PostgreSQL)    │                          │  (TimescaleDB)   │
│                  │                          │                  │
└──────────────────┘                          └──────────────────┘
         ▲                                             ▲
         │                                             │
         │           ┌──────────────────┐              │
         │           │                  │              │
         └───────────│  livesync        │──────────────┘
                     │  (Docker)        │
                     │                  │
                     └──────────────────┘
```

The live-sync container connects to both databases and manages the logical replication subscription, streaming changes from SOURCE to TARGET in real time.

---

## Prerequisites

The following tools are required. The `check` command will detect missing tools and offer to install them automatically.

| Tool | Required | Purpose | Auto-install |
|------|----------|---------|--------------|
| Docker | Yes | Runs the live-sync container and Postgres helper | Yes (brew/apt/dnf/yum) |
| psql | Yes | Database connectivity, GUC config, publication creation | Yes (client only, no server) |
| pg_dump | Yes | Schema-only dump from SOURCE | Yes (included with psql client) |
| curl | Optional | Docker Hub API queries for version checks | Yes |
| jq | Optional | JSON parsing for Docker Hub responses (falls back to grep) | No |

**Supported package managers:** Homebrew (macOS), apt (Debian/Ubuntu), dnf (Fedora), yum (RHEL/CentOS).

> **Note:** Only the PostgreSQL **client** tools are installed (psql, pg_dump). The PostgreSQL server is never installed or required locally.

---

## Quick Start

```bash
# 1. Check and install prerequisites
./livesync.sh check

# 2. Validate setup without making changes
./livesync.sh setup \
  --source "postgres://user:pass@source-host:5432/mydb?sslmode=require" \
  --target "postgres://user:pass@target-host:5432/tsdb?sslmode=require" \
  --schema public \
  --dry-run

# 3. Run the full setup (auto-verifies when sync completes)
./livesync.sh setup \
  --source "postgres://user:pass@source-host:5432/mydb?sslmode=require" \
  --target "postgres://user:pass@target-host:5432/tsdb?sslmode=require" \
  --schema public

# 4. Monitor replication
./livesync.sh logs --follow

# 5. Verify data consistency (with checksums)
./livesync.sh verify --checksum

# 6. Fix mismatches (if any)
./livesync.sh reconcile --table public.orders --yes

# 7. Tear down everything to start fresh
./livesync.sh cleanup --yes
```

---

## Commands Reference

### setup

Full setup: prerequisites check, GUC configuration, publication creation, schema dump/restore, and container start.

```bash
./livesync.sh setup --source <conn> --target <conn> --schema <name> [options]
```

**Required options:**

| Option | Description |
|--------|-------------|
| `--source <conn>` | SOURCE PostgreSQL connection string |
| `--target <conn>` | TARGET PostgreSQL connection string |
| `--schema <name>` | Schema to replicate (can be repeated for multiple schemas) |

**Optional options:**

| Option | Default | Description |
|--------|---------|-------------|
| `--publication <name>` | `tiger_livesync_pub` | Publication name on SOURCE |
| `--subscription <name>` | `tiger_livesync_sub` | Subscription name on TARGET |
| `--livesync-image <image>` | `timescale/live-sync:v0.13.4` | Live-sync Docker image |
| `--pg-image <image>` | `postgres:18-alpine` | Postgres helper image (for connectivity tests) |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |
| `--skip-guc-config` | | Skip SOURCE GUC configuration |
| `--skip-publication` | | Skip publication creation |
| `--skip-dump-restore` | | Skip schema dump/restore (alias: `--skip-schema-sync`) |
| `--skip-update-check` | | Skip Docker image version check |
| `--skip-verify` | | Skip automatic data verification after sync |
| `--skip-hypertable-creation` | | Skip automatic hypertable creation on TARGET |
| `--skip-replica-identity` | | Skip ensuring `REPLICA IDENTITY` on SOURCE tables without a primary key. UPDATE/DELETE replication will fail without this for non-PK tables. |
| `--skip-identity-relax` | | Skip relaxing `GENERATED ALWAYS AS IDENTITY` columns to `BY DEFAULT` on both ends. CDC UPDATE replication fails without this when ALWAYS columns are present. |
| `--defer-indexes` | | Defer secondary indexes and FK constraints until after data sync. **Speeds up initial sync by 50–80%** for large tables. Use `apply-indexes` command after sync completes. See [Deferred Indexes](#deferred-indexes) for details. |
| `--table-sync-workers <n>` | live-sync default (4) | Parallel workers for the initial table sync. Higher values trade target IOPS for throughput. |
| `--table-map <json>` | | Source-to-target table mapping. Repeatable. Example: `'{"source":{"schema":"public","table":"a"},"target":{"schema":"public","table":"b"}}'` |
| `--copy-data <bool>` | `true` | Set to `false` to skip the initial data copy (CDC-only mode, useful for dry runs). |
| `--publish-dml <list>` | all four | Comma-separated subset of `insert,update,delete,truncate`. Maps to `CREATE PUBLICATION ... WITH (publish = ...)`. |
| `--publish-via-partition-root` | | After creation, set `publish_via_partition_root = true` on the publication. Use this when SOURCE has declarative-partitioned tables. |
| `--with-roles` | | Dump roles via `pg_dumpall --roles-only` (with system roles stripped) and apply to TARGET. **Includes hashed passwords — review before applying.** |
| `--with-privileges` | | Export schema- and table-level `GRANT` statements from SOURCE via `aclexplode` and apply to TARGET after data sync. |
| `--with-db-settings` | | Export `ALTER DATABASE … SET` and `ALTER ROLE … IN DATABASE … SET` settings from `pg_db_role_setting` (search_path, statement_timeout, etc.) and apply to TARGET. Some settings (shared library paths, replication tuning) may not apply to a managed Tiger Cloud service — review first. |
| `--yes`, `-y` | | Skip confirmation prompts for `--with-roles` / `--with-privileges` / `--with-db-settings`. |
| `--dry-run` | | Validate everything without making changes |

**Example with all skip flags (re-running after partial setup):**

```bash
./livesync.sh setup \
  --source "postgres://user:pass@source:5432/db" \
  --target "postgres://user:pass@target:5432/db" \
  --schema public \
  --skip-guc-config \
  --skip-publication \
  --skip-schema-sync
```

---

### start

Start the livesync container using a previously saved environment file.

```bash
./livesync.sh start [--env-file <path>]
```

---

### stop

Stop the running livesync container.

```bash
./livesync.sh stop
```

---

### logs

Tail the livesync container logs.

```bash
./livesync.sh logs [--follow] [--errors]
```

| Option | Short | Description |
|--------|-------|-------------|
| `--follow` | `-f` | Follow log output in real time |
| `--errors` | `-e` | Filter for error messages only |

**Examples:**

```bash
# Tail last 200 lines
./livesync.sh logs

# Follow in real time
./livesync.sh logs --follow

# Follow errors only
./livesync.sh logs -f -e
```

---

### status

Show the livesync container status.

```bash
./livesync.sh status
```

---

### check

Verify that all prerequisites are installed. If any are missing, the script detects your package manager and offers to install them automatically.

```bash
./livesync.sh check
```

**Example output:**

```
[INFO]  Checking prerequisites...
[OK]    docker found: /usr/local/bin/docker
[OK]    Docker daemon is running
[OK]    psql found: /opt/homebrew/opt/libpq/bin/psql
[OK]    pg_dump found: /opt/homebrew/opt/libpq/bin/pg_dump
[OK]    All prerequisites satisfied
```

**Auto-install flow (when tools are missing):**

```
[INFO]  Checking prerequisites...
[OK]    docker found: /usr/local/bin/docker
[OK]    Docker daemon is running
[ERROR] psql is NOT installed
[ERROR] pg_dump is NOT installed

[INFO]  Missing tools: psql, pg_dump
[INFO]  Package manager detected: brew
[INFO]  Install missing prerequisites? [Y/n]
```

---

### check-connectivity

Test network connectivity to both SOURCE and TARGET databases.

```bash
./livesync.sh check-connectivity [--env-file <path>]
```

Loads the connection strings from the environment file and runs a `SELECT current_database(), now()` against each database using Docker.

**Example output:**

```
[INFO]  ==========================================
[INFO]    Connectivity Check
[INFO]  ==========================================

[INFO]  Testing connectivity to SOURCE...
[OK]    SOURCE is reachable
 current_database | now
------------------+-------------------------------
 mydb             | 2026-03-21 15:30:00.123456+00

[INFO]  Testing connectivity to TARGET...
[OK]    TARGET is reachable
 current_database | now
------------------+-------------------------------
 tsdb             | 2026-03-21 15:30:01.654321+00

[OK]    Both SOURCE and TARGET are reachable
```

---

### verify

Compare data between SOURCE and TARGET to confirm replication consistency.

```bash
./livesync.sh verify [--checksum] [--checksum-max-rows <n>] [--env-file <path>]
```

| Option | Default | Description |
|--------|---------|-------------|
| `--checksum` | disabled | Enable per-table md5 checksum comparison |
| `--checksum-max-rows <n>` | `1000000` | Skip checksum for tables exceeding n rows |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |

**Row count comparison (default):**

```bash
./livesync.sh verify
```

```
  TABLE                                              SOURCE          TARGET       DIFF
  ─────────────────────────────────────────────  ───────────────  ───────────────  ──────────
  public.orders                                       148,230          148,230          0
  public.customers                                     12,001           12,001          0
  analytics.events                                  1,002,400        1,002,400          0

[OK]    All 3 table(s) verified — data is consistent
```

**With checksum verification:**

```bash
./livesync.sh verify --checksum
```

```
  TABLE                                              SOURCE          TARGET       DIFF CHECKSUM
  ─────────────────────────────────────────────  ───────────────  ───────────────  ────────── ────────
  public.orders                                       148,230          148,230          0 MATCH
  public.customers                                     12,001           12,001          0 MATCH
  analytics.events                                  1,002,400        1,002,400          0 SKIP (>1000000 rows)

[OK]    All 3 table(s) verified — data is consistent
```

**How checksums work:**

The checksum is computed by hashing each row independently (`md5(row::text)`), sorting the hashes, and aggregating them into a single md5. This is **order-independent**, so it works correctly even when SOURCE and TARGET have different physical row ordering.

Tables exceeding `--checksum-max-rows` are skipped to avoid long-running queries. Adjust this threshold based on your tolerance for verification time.

---

### reconcile

Fix data mismatches between SOURCE and TARGET by surgically re-syncing only the affected tables. Other tables continue streaming normally without interruption.

```bash
./livesync.sh reconcile [options]
```

| Option | Default | Description |
|--------|---------|-------------|
| `--checksum` | disabled | Use checksums to detect mismatches (more accurate) |
| `--checksum-max-rows <n>` | `1000000` | Skip checksum for tables exceeding n rows |
| `--table <schema.table>` | | Reconcile specific table(s) — can be repeated |
| `--all` | | Reconcile all tables (skips the verification step) |
| `--full-table` | | Force full-table reconcile even for hypertables (default: chunk-level) |
| `--dry-run` | | Show what would happen without making changes |
| `--no-restart` | | Skip container stop/start |
| `--yes`, `-y` | | Skip confirmation prompt |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |

> **Note:** `--table` and `--all` are mutually exclusive.

**How it works — regular tables:**

1. **Detect mismatches** — runs `verify` to find tables with row count or checksum differences (or uses `--table`/`--all` to skip this step)
2. **Stop the livesync container** — pauses replication (the replication slot on SOURCE keeps tracking WAL changes)
3. **Clean livesync internal state** — deletes the affected table rows from `_ts_live_sync.subscription_rel` on TARGET
4. **Truncate mismatched tables** on TARGET — clears the inconsistent data
5. **Restart the livesync container** — reconnects to the existing replication slot, detects the missing state, and re-copies only those tables
6. **Wait and verify** — polls sync progress and runs automatic data verification once complete

**How it works — hypertables (chunk-level reconcile):**

For TimescaleDB hypertables, reconcile drills down to individual chunks to minimize data re-sync:

1. **Match chunks by time range** — chunk names differ between SOURCE and TARGET (`_hyper_1_2_chunk` vs `_hyper_24_112615_chunk`), so chunks are matched by their `range_start`/`range_end`, not by name
2. **Compare each chunk** — row counts (and optionally checksums) are compared per-chunk
3. **For mismatched chunks:** TRUNCATE the TARGET chunk and reset its `subscription_rel` state to `'i'` (using the SOURCE chunk name, which is what livesync stores)
4. **For missing chunks** (exist on SOURCE but not TARGET): create the empty chunk on TARGET using TimescaleDB's internal API, then let livesync sync into it
5. **Livesync re-syncs only affected chunks** — all other chunks remain untouched

Use `--full-table` to force full-table reconcile for hypertables (truncate entire table instead of individual chunks).

This surgical approach avoids re-syncing tables/chunks that are already consistent. The replication slot is preserved, so livesync resumes streaming for untouched data without any data loss.

**Examples:**

```bash
# Auto-detect mismatches and reconcile
./livesync.sh reconcile

# Reconcile with checksum-based mismatch detection
./livesync.sh reconcile --checksum

# Reconcile a specific table
./livesync.sh reconcile --table public.orders --yes

# Reconcile multiple specific tables
./livesync.sh reconcile --table public.orders --table public.customers

# Re-sync all tables without checking for mismatches
./livesync.sh reconcile --all --yes

# Preview what would happen
./livesync.sh reconcile --dry-run --checksum
```

**Example output:**

```
[INFO]  ==========================================
[INFO]    Live-Sync Reconciliation
[INFO]  ==========================================

[INFO]  SOURCE: postgres://user:***@source-host:5432/mydb
[INFO]  TARGET: postgres://tsdbadmin:***@target-host:38529/tsdb

[INFO]  Tables to reconcile (1):
    public.orders  (SOURCE: 148230 rows, TARGET: 148112 rows)

This will clean livesync state for 1 table(s), TRUNCATE them on TARGET, and restart livesync.
Livesync will re-copy only the affected table(s). Other tables remain untouched.
Continue? (y/N) y

[INFO]  Stopping container 'livesync'...
[OK]    Container stopped

[INFO]  Cleaning livesync internal state for 1 table(s) on TARGET...
[INFO]    Cleared 1 row(s) for public.orders (including chunks)

[INFO]  Truncating 1 table(s) on TARGET...
[OK]    Tables truncated successfully

[INFO]  Restarting livesync container (will re-copy 1 table(s))...
[OK]    Container 'livesync' is running

[INFO]  Waiting for initial sync to complete before verifying...
[INFO]  Polling livesync status (this may take a while for large tables)...

[INFO]    3 table(s)/chunk(s) still syncing... (0s elapsed)
[OK]    Initial sync complete

  TABLE                                              SOURCE          TARGET       DIFF
  public.orders                                       148,230          148,230          0
  public.customers                                     12,001           12,001          0

[OK]    All 2 table(s) verified — data is consistent

[OK]    Reconciliation complete!
```

---

### apply-indexes

Apply deferred indexes, constraints, and triggers to TARGET. Used after data sync when `--defer-indexes` was specified during setup.

```bash
./livesync.sh apply-indexes [--env-file <path>]
```

If a cached post-data dump exists (from the setup run), it is applied directly. Otherwise, it dumps post-data DDL from SOURCE and applies it to TARGET. Objects that already exist are silently skipped.

---

### refresh-publication

Pick up `ALTER PUBLICATION … ADD TABLE` / `DROP TABLE` changes without restarting the main livesync container. Wraps the `live-sync refresh-publication` subcommand.

```bash
./livesync.sh refresh-publication [--env-file <path>]
```

Use this when you've added or removed tables in the publication on SOURCE and want livesync to start (or stop) replicating them. Without this, publication changes are only picked up on a full container stop/start.

---

### cutover

Perform the cutover from SOURCE to TARGET: wait for replication lag to drain, reset sequences on TARGET, then stop the livesync container so the application can switch its connection string.

```bash
./livesync.sh cutover [options]
```

| Option | Default | Description |
|--------|---------|-------------|
| `--lag-threshold <size>` | `1MB` | Wait until replication lag drops below this size. Accepts plain bytes or `kB`/`MB`/`GB`. |
| `--max-wait <seconds>` | `600` | Abort if lag does not reach the threshold in this many seconds. |
| `--skip-lag-wait` | | Skip the lag-watch step entirely. |
| `--skip-identity-restore` | | Skip restoring `GENERATED ALWAYS` on TARGET (only relevant if setup ran the auto-relax). |
| `--yes`, `-y` | | Skip confirmation prompt. |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file. |

**How it works:**

1. **Lag watch** — polls `pg_current_wal_flush_lsn() - confirmed_flush_lsn` against the `live_sync_*` logical replication slot on SOURCE every 5 seconds until the lag drops below `--lag-threshold` or `--max-wait` is hit.
2. **Sequence reset** — runs `live-sync copy-sequences` against `$SUBSCRIPTION` so identity/serial columns on TARGET pick up where SOURCE left off. **Critical**: skipping this step causes primary key collisions after cutover.
3. **Stop livesync** — stops and removes the livesync container so no further changes flow from SOURCE.
4. **Restore `GENERATED ALWAYS`** — if `setup` recorded any `GENERATED ALWAYS AS IDENTITY` columns in `${DUMP_DIR}/generated_always.tsv`, re-applies `SET GENERATED ALWAYS` on TARGET so the post-cutover schema matches the original SOURCE constraints.

After cutover succeeds, update your application's connection string to point at TARGET. Run `cleanup` later (after a confidence period) to drop the publication and replication slot.

**Examples:**

```bash
# Full cutover with default lag threshold (1MB) and 10-minute max wait
./livesync.sh cutover --yes

# Tighter threshold, longer wait
./livesync.sh cutover --lag-threshold 64kB --max-wait 1800 --yes

# Skip the lag wait if you've already verified it manually
./livesync.sh cutover --skip-lag-wait --yes
```

---

### cleanup

Remove all livesync resources: stop the container, clean internal state and replication slot, drop schemas on TARGET, and drop the publication on SOURCE.

```bash
./livesync.sh cleanup [options]
```

| Option | Default | Description |
|--------|---------|-------------|
| `--keep-schema` | | Don't drop schema(s) on TARGET |
| `--keep-publication` | | Don't drop publication on SOURCE |
| `--yes`, `-y` | | Skip confirmation prompt |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |

**How it works:**

1. **Stop the livesync container**
2. **Run `livesync --drop`** — uses the livesync container's built-in cleanup to remove `_ts_live_sync` catalog data on TARGET and the replication slot on SOURCE
3. **Drop schema(s) on TARGET** (`CASCADE`) — removes all replicated tables and objects
4. **Drop publication on SOURCE** — removes the logical replication publication

**Examples:**

```bash
# Full teardown
./livesync.sh cleanup --yes

# Keep schemas on TARGET (only clean livesync state)
./livesync.sh cleanup --keep-schema --yes

# Keep publication on SOURCE
./livesync.sh cleanup --keep-publication --yes

# Keep both — only stops container and cleans internal state
./livesync.sh cleanup --keep-schema --keep-publication --yes
```

**Example output:**

```
[INFO]  ==========================================
[INFO]    Live-Sync Cleanup
[INFO]  ==========================================

[INFO]  This will:
[INFO]    1. Stop and remove the livesync container
[INFO]    2. Run livesync --drop to clean internal state and replication slot
[INFO]    3. Drop schema(s) on TARGET (CASCADE)
[INFO]    4. Drop publication 'tiger_livesync_pub' on SOURCE

[INFO]  Stopping container 'livesync'...
[OK]    Container stopped

[INFO]  Running livesync --drop to clean internal state...
[OK]    Internal state cleaned

[INFO]  Dropping schema 'public' on TARGET (CASCADE)...
[OK]    Schema(s) dropped on TARGET

[INFO]  Dropping publication 'tiger_livesync_pub' on SOURCE...
[OK]    Publication dropped on SOURCE

[OK]    ==========================================
[OK]      Cleanup complete!
[OK]    ==========================================
```

---

### update-check

Check Docker Hub for newer versions of the live-sync and Postgres images.

```bash
./livesync.sh update-check [--env-file <path>]
```

**Example output:**

```
[INFO]  Checking for Docker image updates...

[WARN]  A newer live-sync image is available!
  Current: timescale/live-sync:v0.13.0
  Latest:  timescale/live-sync:v0.13.1

[OK]    Postgres image is up to date (18-alpine)

[INFO]  Use latest image versions? [Y/n]
```

---

## Global Options

Global options must appear **before** the command name.

```bash
./livesync.sh [--log-file <path>] <command> [options]
```

| Option | Description |
|--------|-------------|
| `--log-file <path>` | Log all output to a file with Apache-style timestamps and no ANSI colors |

**Example:**

```bash
./livesync.sh --log-file /var/log/livesync.log setup \
  --source "..." --target "..." --schema public
```

---

## Setup Flow

The `setup` command executes the following steps in order:

```
Step 1    check prerequisites (auto-install if missing)
  │
Step 1.5  check for Docker image updates (optional)
  │
Step 2    write environment file (~/.live-sync.env)
  │
Step 3    pull Docker images
  │
Step 4    test connectivity to SOURCE and TARGET
  │
Step 4.5  check TimescaleDB version compatibility
  │
Step 5    configure SOURCE GUCs (wal_level=logical, etc.)
  │         ⚠ requires PostgreSQL restart
  │
Step 6    create publication on SOURCE
  │
Step 7    dump schema from SOURCE, restore on TARGET
  │         (--defer-indexes: structure only, indexes applied later)
  │
Step 7.5  create hypertables on TARGET (empty, before data sync)
  │
Step 8    start livesync container
  │
Step 9    wait for sync + verify data consistency (--skip-verify to skip)
  │
Step 10   apply deferred indexes (if --defer-indexes was used)
```

Each step can be skipped individually with the corresponding `--skip-*` flag if it was already completed in a previous run.

---

## Hypertable Support

`livesync.sh` has native support for TimescaleDB hypertables:

**During setup:**
- Detects hypertables on SOURCE and creates them on TARGET as **empty hypertables** (before data sync starts)
- Matches the dimension column and chunk interval from SOURCE
- Checks TimescaleDB version compatibility — warns about version mismatches that can cause catalog incompatibilities

**During reconcile:**
- **Chunk-level reconcile** — drills down to individual chunks instead of re-syncing the entire hypertable
- Chunks are matched by **time range** (not by name, since names differ between SOURCE and TARGET)
- Only mismatched or missing chunks are re-synced
- For a 152-chunk hypertable with 1 bad chunk, only that chunk's data is re-copied

**Key design decisions:**
- Hypertables are created empty on TARGET; livesync handles the data copy
- `TRUNCATE` is used instead of `DROP TABLE` to preserve TimescaleDB's internal catalog
- `subscription_rel` stores SOURCE chunk names, so state cleanup uses SOURCE names
- State is reset to `'i'` (init) via `UPDATE`, not `DELETE`, to trigger re-sync

---

## Multiple Schemas

The `--schema` flag can be specified multiple times to replicate more than one schema:

```bash
./livesync.sh setup \
  --source "postgres://..." \
  --target "postgres://..." \
  --schema public \
  --schema analytics \
  --schema billing
```

**How it works internally:**

- **Publication:** `CREATE PUBLICATION ... FOR TABLES IN SCHEMA public, analytics, billing` (PostgreSQL supports multiple schemas natively)
- **Schema dump:** `pg_dump --schema=public --schema=analytics --schema=billing` (single dump file with all schemas)
- **Verification:** All tables across all schemas are checked
- **Environment file:** Stored as comma-separated: `SCHEMAS=public,analytics,billing`

---

## Deferred Indexes

Use `--defer-indexes` to speed up initial data sync by deferring secondary indexes and foreign key constraints until **after** data replication completes.

### Why defer indexes?

**Performance:** Creating indexes during the initial data copy significantly **slows down the sync**. Indexes consume:
- **CPU** — every INSERT must update the index
- **Memory** — large indexes require sort buffers
- **I/O** — random writes to index pages fragment SSD performance
- **Lock contention** — writers (live-sync) compete with index builders

**By deferring:**
- Initial data copy runs **without index overhead** (direct table inserts only)
- Once all data is synced, indexes are created **in parallel** on idle target
- Can reduce sync time by **50–80%** for large tables

### How it works

```bash
./livesync.sh setup \
  --source "postgres://..." \
  --target "postgres://..." \
  --schema public \
  --defer-indexes
```

**During setup (steps 1–9):**
1. Schema dump from SOURCE includes **table definitions only** (structure, columns, PKs, NOT indexes/FKs)
2. TARGET receives tables with primary keys but **no secondary indexes or foreign keys**
3. Live-sync replicates data at full speed without index overhead
4. Data verification (`--skip-verify`) compares only row counts, not index consistency

**After sync (step 10):**
```bash
./livesync.sh apply-indexes [--env-file <path>]
```

This separate command:
1. Dumps post-data DDL from SOURCE (indexes, FKs, triggers, constraints)
2. Applies it to TARGET in parallel
3. Handles harmless errors (indexes already existing, etc.)

### When to use

| Scenario | Use `--defer-indexes`? | Why |
|----------|------------------------|-----|
| Table < 10M rows | No | Indexes apply quickly, complexity not worth it |
| Table 10M–1B rows | **Yes** | 50–80% sync speedup |
| Many foreign keys | **Yes** | FKs validate every INSERT; deferring helps massively |
| Read-only target during sync | No | Target is offline anyway; just wait for indexes |
| Time-sensitive cutover | **Yes** | Minimize SOURCE's downtime window |

### Example: full flow with deferred indexes

```bash
# Step 1: Setup with deferred indexes
./livesync.sh setup \
  --source "postgres://source:5432/db" \
  --target "postgres://target:5432/db" \
  --schema public \
  --defer-indexes

# Step 2: Monitor progress
./livesync.sh logs --follow

# Step 3: Verify data once sync completes (optional)
./livesync.sh verify --checksum

# Step 4: Apply indexes on TARGET
./livesync.sh apply-indexes

# Step 5: Cutover to TARGET
./livesync.sh cutover
```

### Caveats

- **Foreign key validation** is deferred, so data integrity is not checked until indexes/FKs are applied
- **Unique constraints** (other than PK) are deferred — duplicates won't be caught until `apply-indexes` runs
- If the `apply-indexes` step fails, TARGET is left without constraints; you must either fix the error and retry, or drop and re-sync
- Use `--skip-verify` with caution when deferring indexes; at least verify row counts

---

## Dry Run Mode

Use `--dry-run` to validate the entire setup without making any changes:

```bash
./livesync.sh setup \
  --source "postgres://..." \
  --target "postgres://..." \
  --schema public \
  --dry-run
```

**What runs in dry-run mode:**

| Step | Behavior |
|------|----------|
| Prerequisites | Runs (auto-installs if needed) |
| Image update check | Runs (informational) |
| Pull Docker images | Runs (needed for connectivity test) |
| Connectivity test | Runs (validates SOURCE and TARGET) |
| Write .env file | Skipped (logs what it would write) |
| GUC configuration | Skipped (logs what it would configure) |
| Publication creation | Skipped (logs what it would create) |
| Schema dump/restore | Skipped (logs what it would dump/restore) |
| Start container | Skipped (logs what it would start) |

**Example output:**

```
[INFO]  ==========================================
[INFO]    Live-Sync Setup (DRY RUN)
[INFO]  ==========================================

[INFO]  SOURCE:          postgres://user:pass@***
[INFO]  TARGET:          postgres://user:pass@***
[INFO]  SCHEMA(S):       public
[INFO]  MODE:            dry-run (no changes will be made)

[INFO]  Checking prerequisites...
[OK]    All prerequisites satisfied

...

[INFO]  [dry-run] Would write env file to /home/user/.live-sync.env
[INFO]  [dry-run] Would configure SOURCE GUCs (wal_level=logical, max_wal_senders=30, max_replication_slots=30, max_locks_per_transaction=1200, wal_sender_timeout=0)
[INFO]  [dry-run] Would create publication 'tiger_livesync_pub' for schema(s): public
[INFO]  [dry-run] Would dump schema(s) 'public' from SOURCE and restore to TARGET
[INFO]  [dry-run] Would start livesync with image timescale/live-sync:v0.13.0

[OK]    ==========================================
[OK]      Dry run complete — all validations passed
[OK]    ==========================================

[INFO]  Run again without --dry-run to execute setup.
```

---

## Data Verification

After replication is running, use `verify` to confirm data consistency:

```bash
# Quick check — row counts only
./livesync.sh verify

# Thorough check — row counts + checksums
./livesync.sh verify --checksum

# Adjust checksum threshold for large tables
./livesync.sh verify --checksum --checksum-max-rows 500000
```

The verify command:

1. Lists all tables in the replicated schema(s) on SOURCE
2. For each table, compares `COUNT(*)` on both SOURCE and TARGET
3. With `--checksum`: computes an order-independent md5 hash of all rows and compares
4. Reports mismatches with color-coded output
5. Exits with code `0` if all tables match, `1` if any mismatches are found

---

## Logging

Use `--log-file` to capture all output to a file. The log file uses Apache Common Log Format timestamps and strips ANSI color codes for clean, parseable output.

```bash
./livesync.sh --log-file /var/log/livesync.log setup --source "..." --target "..." --schema public
```

**Terminal output** (colored):

```
[INFO]  Checking prerequisites...
[OK]    docker found: /usr/local/bin/docker
```

**Log file** (timestamped, no colors):

```
──── livesync.sh log started at 21/Mar/2026:15:03:14 +0000 ────
[21/Mar/2026:15:03:15 -0300] [INFO]  Checking prerequisites...
[21/Mar/2026:15:03:15 -0300] [OK]    docker found: /usr/local/bin/docker
```

The log file is **appended** to, so multiple runs accumulate in the same file with clear session headers.

---

## Environment File

The `setup` command saves all configuration to an environment file (default: `~/.live-sync.env`). Subsequent commands (`start`, `check-connectivity`, `verify`) load this file automatically.

**Format:**

```bash
SOURCE=postgres://user:pass@source-host:5432/mydb?sslmode=require
TARGET=postgres://user:pass@target-host:5432/tsdb?sslmode=require
SCHEMAS=public,analytics
LIVESYNC_IMAGE=timescale/live-sync:v0.13.1
PG_IMAGE=postgres:18-alpine
PUBLICATION=tiger_livesync_pub
SUBSCRIPTION=tiger_livesync_sub
LIVESYNC_REPO=timescale/live-sync
LIVESYNC_TAG=v0.13.1
PG_REPO=postgres
PG_TAG=18-alpine
```

The file is created with `chmod 600` (owner read/write only) since it contains database credentials.

Use `--env-file <path>` on any command to specify a different location.

### Tuning the post-sync wait

Two environment variables control how `setup` waits for the initial sync to complete before running data verification:

| Variable | Default | Description |
|----------|---------|-------------|
| `LIVESYNC_MAX_WAIT` | `600` | Total seconds to wait for all relations to reach the `r` (ready) state. |
| `LIVESYNC_STUCK_THRESHOLD` | `300` | Seconds with no progress (no change in pending count, no state transitions, no growth in TARGET row totals) before the script declares the sync stuck and skips verification. |

Progress is detected by polling three signals every 10s and resetting the stuck timer if any of them change: the count of non-`r` relations in `_ts_live_sync.subscription_rel`, the per-state breakdown, and the sum of `count(*)` on TARGET across the still-syncing relations. Hypertables that stay in `finalize` state for minutes while chunk data continues to stream in are correctly recognised as making progress.

If the wait times out or stalls, `setup` exits non-zero **without** running data verification — a stalled sync would otherwise produce a misleading "0 rows on target" diff. Investigate with `./livesync.sh logs --errors` and increase `LIVESYNC_MAX_WAIT` if your dataset legitimately needs more time.

---

## Docker Images

The script uses two Docker images:

| Image | Default | Purpose |
|-------|---------|---------|
| `timescale/live-sync` | `v0.13.4` (pinned by sha256 digest) | Logical replication engine |
| `postgres` | `18-alpine` | Helper image for connectivity tests |

The `update-check` command (and the setup flow) queries Docker Hub to check for newer versions and offers to upgrade. Version comparison uses semantic versioning, filtering out alpha/pre-release and architecture-specific tags.

---

## Testing

The test suite validates all commands, options, functions, and design invariants without requiring databases or network access (except for `update-check` which queries Docker Hub).

```bash
# Run the full test suite
bash test_livesync.sh
```

**Coverage (303 tests across 40 categories):**

| Category | Tests | Description |
|----------|-------|-------------|
| Syntax | 1 | `bash -n` parse validation |
| Help/usage | 16 | All help flags, all sections present |
| Help: commands | 11 | Every command listed in help |
| Help: options | 27 | Every option keyword present |
| Unknown args | 12 | Every subcommand rejects unknown flags |
| Setup validation | 4 | Missing required parameters |
| Parameter display | 11 | Schemas, credentials masking, defaults |
| Dry-run | 5 | Header, mode, early output, phase messages |
| Skip flags | 12 | All `--skip-*` combinations, skip messages |
| Start/Stop/Status | 4 | Env validation, no container |
| Logs | 7 | All flag combos, `-f`/`-e` aliases |
| Check | 3 | Prerequisite detection (Docker-aware) |
| Check-connectivity | 2 | Missing env, unknown options |
| Verify | 8 | Env loading, checksum flags, SOURCE/TARGET display |
| Reconcile | 15 | All flags, mutual exclusion, dry-run, multiple tables |
| Apply-indexes | 3 | Missing env, unknown options, env loading |
| Cleanup | 12 | All flags, plan display, keep-schema/publication |
| Update-check | 3 | Docker Hub query, env file loading |
| Log-file | 6 | Timestamps, no ANSI, session header, append behavior |
| Env round-trip | 9 | CSV schemas, export prefix, single/multi schema |
| Semver compare | 19 | Versions, suffixes, edge cases |
| mask_uri | 4 | URI masking, passthrough |
| format_number | 5 | Thousand separators |
| Defaults | 7 | Publication, subscription, container, repo, tags |
| Hypertable creation | 2 | create_hypertable present, no migrate_data |
| Chunk reconcile design | 10 | TRUNCATE not DROP, SOURCE names, state reset, time-range matching |
| Script structure | 53 | All routes, cmd_ functions, helper functions |
| Safety | 1 | `set -euo pipefail` |
| Log-file position | 1 | `--log-file` must precede command |
| Subcommand help | 18 | `-h`/`--help` on every subcommand |
| Edge cases | 2 | Missing option values |
| Cleanup steps | 5 | Plan display, destructive warning |
| Flag combinations | 2 | Mutual exclusion, multi-table |
| Password masking | 3 | No password leak in output |

---

## Branch protection

The `.github/workflows/pr-checks.yml` workflow gives every PR four status checks (syntax, ShellCheck, --help smoke tests, bogus-flag rejection). To make those checks **required for merge**, run the protection script once:

```bash
export GITHUB_TOKEN=ghp_xxxxxxxxxxxxxxxxxxxx   # token with `repo` scope
./scripts/protect-main.sh
```

What it applies to `main`:

- All four PR Checks jobs must pass before merge.
- Branches must be up-to-date with `main` before merge (so checks run on the latest base).
- PRs are required — no direct pushes to `main`, even for admins.
- No approving review is required (sole-contributor friendly).
- Conversation resolution is required.
- Force pushes and deletion of `main` are blocked.

The script is idempotent. To loosen any setting (e.g. require an approving review), edit the JSON payload at the top of `scripts/protect-main.sh` and re-run.

---

## Changelog

### v1.0

First tagged release. Aligns with the 2026-04-02 Tiger Cloud LiveSync runbook.

**Cutover correctness**

- `max_wal_senders` and `max_replication_slots` raised from 10 → 30
- New `max_locks_per_transaction = 1200` (large schemas hit the lock ceiling at the old default)
- `--table-sync-workers`, `--table-map`, `--copy-data` flags forwarded to the live-sync container
- New `cutover` subcommand: lag-watch → `live-sync copy-sequences` → stop container

**CDC correctness**

- `ensure_replica_identity` for non-PK tables, with `timescaledb_pre_restore` / `timescaledb_post_restore` wrap for compressed hypertables
- `GENERATED ALWAYS AS IDENTITY` columns auto-relaxed to `BY DEFAULT` during setup, restored to `ALWAYS` on cutover

**Post-sync completeness**

- Opt-in `--with-roles`, `--with-privileges`, `--with-db-settings`
- Publication tuning: `--publish-dml`, `--publish-via-partition-root`
- New `refresh-publication` subcommand for picking up `ALTER PUBLICATION ADD/DROP TABLE` without restarting the container

**Reliability**

- `wait_and_verify` now tracks TARGET row counts as a progress signal, failing loudly without running verify when the sync is genuinely stalled (no more misleading 0-vs-N row diffs from a half-loaded TARGET)
- Tunable via `LIVESYNC_MAX_WAIT` and `LIVESYNC_STUCK_THRESHOLD` env vars

**Tooling**

- GitHub Actions PR Checks workflow: bash syntax, ShellCheck (errors only), `--help` smoke tests, bogus-flag rejection
- `scripts/protect-main.sh` to apply branch protection via the API (requires GitHub Pro for private repos)

---

## Troubleshooting

### Docker daemon not running

```
[ERROR] Docker is installed but the daemon is not running or current user lacks permissions
```

**Fix:**
- macOS: `open -a Docker`
- Linux: `sudo systemctl start docker`

### Permission denied on Docker

Add your user to the `docker` group:

```bash
sudo usermod -aG docker $USER
# Log out and back in for the change to take effect
```

### GUC changes require restart

After the `setup` command configures SOURCE GUCs (`wal_level = 'logical'`, etc.), PostgreSQL must be restarted:

- **Self-managed:** `sudo systemctl restart postgresql`
- **Managed services:** The restart may happen automatically or through the provider's console

The script will pause and wait for you to confirm the restart before continuing.

### Connectivity failures

The `test_connectivity` function retries 3 times (interactive) or fails fast (non-interactive) and provides specific diagnostics:

| Error | Diagnosis |
|-------|-----------|
| DNS resolution failed | Hostname cannot be resolved — check the URI |
| Connection refused | Host reached but port not listening — check PostgreSQL is running |
| Connection timed out | Firewall, security group, or VPC peering issue |
| Authentication failed | Wrong username/password or pg_hba.conf restriction |
| SSL/TLS error | Certificate issue or wrong sslmode |
| Database not found | Server reached but database doesn't exist |

### Container fails to start

Check the container logs:

```bash
./livesync.sh logs
```

Common issues:
- Invalid connection strings (check SOURCE/TARGET URLs)
- Publication doesn't exist on SOURCE
- Schema mismatch between SOURCE and TARGET
- Network connectivity (use `./livesync.sh check-connectivity` to diagnose)

### Verify shows mismatches

If `verify` reports row count or checksum mismatches:

1. Check if replication is still catching up: `./livesync.sh logs --follow`
2. Wait for replication lag to reach zero, then re-run `./livesync.sh verify`
3. If mismatches persist, use `./livesync.sh reconcile --table <schema.table>` to surgically re-sync only the affected tables
4. If reconcile fails with FK constraint errors, use `./livesync.sh reconcile --all` to re-sync all tables together
5. For a complete reset: `./livesync.sh cleanup --yes` followed by `./livesync.sh setup ...`

### Re-running setup after failure

Use `--skip-*` flags to skip already-completed steps:

```bash
./livesync.sh setup \
  --source "..." --target "..." --schema public \
  --skip-guc-config \      # GUCs already configured
  --skip-publication \      # Publication already exists
  --skip-schema-sync        # Schema already restored
```
