# livesync.sh

Automated setup and management for [TimescaleDB Live-Sync](https://docs.timescale.com/migrate/latest/live-migration/) (logical replication) between a self-managed PostgreSQL source and a TimescaleDB target.

This single-file Bash script handles the full lifecycle: prerequisite installation, database configuration, schema migration, Docker container management, and post-migration data verification.

---

## Table of Contents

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
  - [cleanup](#cleanup)
  - [update-check](#update-check)
- [Global Options](#global-options)
- [Setup Flow](#setup-flow)
- [Multiple Schemas](#multiple-schemas)
- [Dry Run Mode](#dry-run-mode)
- [Data Verification](#data-verification)
- [Logging](#logging)
- [Environment File](#environment-file)
- [Docker Images](#docker-images)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)

---

## Overview

`livesync.sh` automates the process of setting up logical replication from a self-managed PostgreSQL database (SOURCE) to a TimescaleDB instance (TARGET) using the [timescale/live-sync](https://hub.docker.com/r/timescale/live-sync) Docker image.

**What it does:**

1. Checks and installs prerequisites (Docker, psql, pg_dump, curl)
2. Checks for newer Docker image versions on Docker Hub
3. Configures SOURCE database GUCs for logical replication
4. Creates a publication on SOURCE for the specified schema(s)
5. Dumps the schema from SOURCE and restores it on TARGET
6. Starts the live-sync container to replicate data
7. Waits for initial sync and automatically verifies data consistency
8. Reconciles data mismatches by surgically re-syncing only affected tables
9. Cleans up everything (container, state, schemas, publication) for a fresh start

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
| `--livesync-image <image>` | `timescale/live-sync:v0.13.0` | Live-sync Docker image |
| `--pg-image <image>` | `postgres:18-alpine` | Postgres helper image (for connectivity tests) |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |
| `--skip-guc-config` | | Skip SOURCE GUC configuration |
| `--skip-publication` | | Skip publication creation |
| `--skip-schema-sync` | | Skip schema dump/restore |
| `--skip-update-check` | | Skip Docker image version check |
| `--skip-verify` | | Skip automatic data verification after sync |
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
| `--dry-run` | | Show what would happen without making changes |
| `--no-restart` | | Skip container stop/start |
| `--yes`, `-y` | | Skip confirmation prompt |
| `--env-file <path>` | `~/.live-sync.env` | Path to environment file |

> **Note:** `--table` and `--all` are mutually exclusive.

**How it works:**

1. **Detect mismatches** — runs `verify` to find tables with row count or checksum differences (or uses `--table`/`--all` to skip this step)
2. **Stop the livesync container** — pauses replication (the replication slot on SOURCE keeps tracking WAL changes)
3. **Clean livesync internal state** — deletes only the affected table rows from `_ts_live_sync.subscription_rel` on TARGET. For hypertables, all associated chunk rows are also removed (matched via `parent_rrelid`)
4. **Truncate mismatched tables** on TARGET — clears the inconsistent data
5. **Restart the livesync container** — reconnects to the existing replication slot at its current LSN, detects the missing state for the cleaned tables, and re-copies only those tables
6. **Wait and verify** — polls sync progress and runs automatic data verification once complete

This surgical approach avoids re-syncing tables that are already consistent. The replication slot is preserved, so livesync resumes streaming for untouched tables without any data loss.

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
Step 5    configure SOURCE GUCs (wal_level=logical, etc.)
  │         ⚠ requires PostgreSQL restart
  │
Step 6    create publication on SOURCE
  │
Step 7    dump schema from SOURCE, restore on TARGET
  │
Step 8    start livesync container
  │
Step 9    wait for sync + verify data consistency (--skip-verify to skip)
```

Each step can be skipped individually with the corresponding `--skip-*` flag if it was already completed in a previous run.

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
[INFO]  [dry-run] Would configure SOURCE GUCs (wal_level=logical, max_wal_senders=10, etc.)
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

---

## Docker Images

The script uses two Docker images:

| Image | Default | Purpose |
|-------|---------|---------|
| `timescale/live-sync` | `v0.13.0` (pinned by sha256 digest) | Logical replication engine |
| `postgres` | `18-alpine` | Helper image for connectivity tests |

The `update-check` command (and the setup flow) queries Docker Hub to check for newer versions and offers to upgrade. Version comparison uses semantic versioning, filtering out alpha/pre-release and architecture-specific tags.

---

## Testing

The test suite validates all commands, options, and edge cases without requiring Docker, databases, or network access (except for `update-check` which queries Docker Hub).

```bash
# Run the full test suite
bash test_livesync.sh
```

**Coverage (69 tests across 19 categories):**

| Category | Tests | Description |
|----------|-------|-------------|
| Syntax | 1 | `bash -n` parse validation |
| Help/usage | 11 | All help flags, section presence |
| Unknown args | 2 | Reject unknown commands and options |
| Setup validation | 4 | Missing required parameters |
| Parameter display | 8 | Single/multi schema, custom options, masked credentials |
| Dry-run | 2 | Header and mode display |
| Skip flags | 2 | All `--skip-*` combinations |
| Start | 2 | Missing env, unknown options |
| Stop | 1 | No container running |
| Status | 1 | No container running |
| Logs | 5 | All flag combinations, no container |
| Check | 3 | Prerequisite detection |
| Check-connectivity | 2 | Missing env, unknown options |
| Verify | 2 | Missing env, unknown options |
| Update-check | 2 | Docker Hub query, unknown options |
| Log-file | 4 | File creation, timestamps, color stripping, session header |
| Env round-trip | 2 | Save and load SCHEMAS as CSV |
| Semver compare | 10 | Equal, greater, less, alpha suffixes, mixed prefixes |
| Reconcile | 5 | Help, unknown option, mutual exclusion, missing env, dry-run |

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
