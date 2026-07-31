# livesync.sh — Bash Implementation

Original bash implementation of PostgreSQL to TimescaleDB logical replication wrapper.

**Status:** ✅ Production-tested. Feature-parity with Python OOP port. Archive reference for edge cases.

## Quick Start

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

# Check status
bash/livesync.sh status

# View logs
bash/livesync.sh logs --follow
```

## Commands

| Command | Purpose |
|---------|---------|
| `setup` | Full setup: GUCs, publication, schema dump/restore, container start |
| `verify` | Compare row counts & checksums between SOURCE and TARGET |
| `reconcile` | Fix mismatched tables (chunk-level for hypertables) |
| `start` | Start livesync container |
| `stop` | Stop livesync container |
| `status` | Show container status |
| `logs` | Stream container logs |
| `check` | Verify prerequisites installed |
| `check-connectivity` | Test database connections |
| `apply-indexes` | Apply deferred post-data DDL |
| `refresh-publication` | Update publication table list |
| `cutover` | Monitor lag, reset sequences, stop container |
| `cleanup` | Drop publication, schemas, container |
| `update-check` | Check for new Docker image versions |

## Setup Flow

```
Step 1    check prerequisites (auto-install if missing)
Step 1.5  check for Docker image updates (optional)
Step 2    write environment file (~/.live-sync.env)
Step 3    pull Docker images
Step 4    test connectivity to SOURCE and TARGET
Step 4.5  check TimescaleDB version compatibility
Step 5    configure SOURCE GUCs (wal_level=logical, etc.)
Step 6    create publication on SOURCE
Step 7    dump schema from SOURCE, restore on TARGET
Step 7.5  create hypertables on TARGET (empty, before data sync)
Step 8    start livesync container
Step 9    wait for sync + verify data consistency
Step 10   apply deferred indexes (if --defer-indexes was used)
```

## Key Features

### Surgical Reconciliation
- **Chunk-level** for TimescaleDB hypertables (minimize re-sync)
- **Table-level** for regular tables
- Replication slot preserved; no data loss

### Deferred Indexes
- Skip indexes/constraints during initial data copy
- **50–80% sync speedup** for large tables
- Apply with `./livesync.sh apply-indexes` after sync

### Data Verification
- Row count comparison (default)
- MD5 checksums (optional, order-independent)
- Checksum threshold for large tables

### Hypertable Support
- Auto-detect hypertables on SOURCE
- Create empty hypertables on TARGET
- Chunk-level reconciliation (not full table re-sync)

## Global Options

```bash
./livesync.sh [--log-file <path>] <command> [options]
```

| Option | Description |
|--------|-------------|
| `--log-file <path>` | Log all output to file (Apache format, no ANSI colors) |

## Environment File

Configuration stored in `.env` after setup (default: `~/.live-sync.env`):

```bash
SOURCE=postgres://...
TARGET=postgres://...
SCHEMAS=schema1,schema2
PUBLICATION=tiger_livesync_pub
SUBSCRIPTION=tiger_livesync_sub
LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
TABLE_SYNC_WORKERS=4
COPY_DATA=true
```

File created with `chmod 600` (credentials protected).

## Setup Options

### Required Parameters

```bash
./livesync.sh setup \
  --source <conn>           # SOURCE PostgreSQL connection string
  --target <conn>           # TARGET PostgreSQL connection string
  --schema <name>           # Schema to replicate (repeatable for multiple)
```

### Optional Flags

| Flag | Default | Purpose |
|------|---------|---------|
| `--publication <name>` | `tiger_livesync_pub` | Publication name |
| `--subscription <name>` | `tiger_livesync_sub` | Subscription name |
| `--livesync-image <img>` | `timescale/live-sync:v0.13.4` | Live-sync Docker image |
| `--skip-guc-config` | | Skip SOURCE GUC configuration |
| `--skip-publication` | | Skip publication creation |
| `--skip-dump-restore` | | Skip schema dump/restore |
| `--defer-indexes` | | Speed up sync by deferring indexes |
| `--with-roles` | | Export roles (includes hashed passwords — review!) |
| `--with-privileges` | | Export table-level GRANT statements |
| `--with-db-settings` | | Export `ALTER DATABASE SET` settings |
| `--skip-verify` | | Skip automatic data verification |
| `--yes` / `-y` | | Skip confirmation prompts |
| `--dry-run` | | Validate without making changes |

### Multiple Schemas

```bash
./livesync.sh setup \
  --source "..." \
  --target "..." \
  --schema public \
  --schema analytics \
  --schema billing
```

### Re-running After Partial Setup

```bash
./livesync.sh setup \
  --source "..." \
  --target "..." \
  --schema public \
  --skip-guc-config \      # Already configured
  --skip-publication \      # Already exists
  --skip-dump-restore       # Already restored
```

## Verify Command

```bash
# Row count comparison only
./livesync.sh verify

# With MD5 checksums (order-independent)
./livesync.sh verify --checksum

# Adjust threshold for large tables
./livesync.sh verify --checksum --checksum-max-rows 500000
```

**Output example:**

```
TABLE                                     SOURCE     TARGET    DIFF CHECKSUM
────────────────────────────────────    ─────────  ─────────  ──── ────────
public.orders                               148230    148230     0   MATCH
public.customers                             12001     12001     0   MATCH
analytics.events                           1002400   1002400     0   SKIP (>1000000 rows)

All 3 table(s) verified — data is consistent
```

## Reconcile Command

Fix data mismatches surgically:

```bash
# Auto-detect mismatches and reconcile
./livesync.sh reconcile

# Reconcile specific table
./livesync.sh reconcile --table public.orders --yes

# Reconcile all tables (skip detection step)
./livesync.sh reconcile --all --yes

# Preview without changes
./livesync.sh reconcile --dry-run
```

**How it works:**
1. Detect mismatches (row counts or checksums)
2. Stop livesync container
3. Clean internal state on TARGET
4. Truncate mismatched tables
5. Restart container (detects missing state, re-syncs only those tables)
6. Verify data consistency

**For hypertables:** Drills down to individual chunks, matching by time range (not name).

## Cutover Command

Perform final switchover to TARGET:

```bash
./livesync.sh cutover \
  --lag-threshold 1MB \     # Wait until replication lag < 1MB
  --max-wait 600 \          # Give up if lag doesn't drain in 10 minutes
  --yes
```

**What it does:**
1. Waits for replication lag to drain below threshold
2. Resets sequences on TARGET (via `live-sync copy-sequences`)
3. Stops livesync container
4. Restores `GENERATED ALWAYS` if needed

After cutover succeeds, update application connection string to TARGET.

## Cleanup Command

Remove all livesync resources:

```bash
# Full teardown
./livesync.sh cleanup --yes

# Keep schemas on TARGET
./livesync.sh cleanup --keep-schema --yes

# Keep publication on SOURCE
./livesync.sh cleanup --keep-publication --yes
```

**What it does:**
1. Stop livesync container
2. Run `livesync --drop` (cleans `_ts_live_sync` catalog)
3. Drop schema(s) on TARGET
4. Drop publication on SOURCE

## Testing

Verify setup against real databases:

```bash
# Complete reset and test
export SOURCE="postgres://postgres:PASSWORD@host:5432/db?sslmode=require"
export TARGET="postgres://tsdbadmin:PASSWORD@host:5432/db?sslmode=require"

# 1. Clean state
psql "$TARGET" <<'EOF'
DROP SCHEMA IF EXISTS myschema CASCADE;
DELETE FROM _ts_live_sync.subscription_audit;
DELETE FROM _ts_live_sync.subscription_rel_copy_progress;
DELETE FROM _ts_live_sync.subscription_rel;
DELETE FROM _ts_live_sync.subscription;
EOF

# 2. Drop replication slot
psql "$SOURCE" -c "SELECT pg_drop_replication_slot('live_sync_tiger_livesync_sub');" 2>/dev/null || true

# 3. Stop container
docker stop $(docker ps | grep livesync | awk '{print $1}') 2>/dev/null || true

# 4. Run setup
bash/livesync.sh setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema \
  --yes

# 5. Verify
bash/livesync.sh verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema myschema
```

## Known Issues

### Tiger Cloud Managed Subscriptions
- Uses `_ts_live_sync` catalog (not native `pg_subscription`)
- **Solution:** Clean subscription audit tables before fresh setup

### Non-ASCII Characters in Schema
- Dump files with international characters require UTF-8 handling
- **Fixed in Python version:** Explicit encoding specification

## Prerequisites

| Tool | Required | Purpose |
|------|----------|---------|
| Docker | Yes | Runs live-sync container |
| psql | Yes | Database connectivity |
| pg_dump | Yes | Schema dump |
| curl | Optional | Docker Hub version checks |

The `check` command auto-installs missing tools via your package manager (brew/apt/dnf/yum).

## Troubleshooting

### GUC changes require restart
After setup configures SOURCE GUCs, PostgreSQL must restart:
```bash
sudo systemctl restart postgresql
```

### Connectivity failures
Run connectivity test:
```bash
./livesync.sh check-connectivity
```

Specific diagnostics for DNS, connection refused, timeout, auth, SSL, database not found.

### Verify shows mismatches
1. Check if replication still catching up: `./livesync.sh logs --follow`
2. Wait for lag to reach zero, re-run verify
3. Use `./livesync.sh reconcile` to fix mismatches
4. For complete reset: `./livesync.sh cleanup --yes` then re-run setup

### Container fails to start
Check logs: `./livesync.sh logs`

Common causes:
- Invalid connection strings
- Publication doesn't exist on SOURCE
- Schema mismatch between SOURCE/TARGET
- Network connectivity issues

## Attribution

Original bash implementation for TimescaleDB Live-Sync wrapper. Now part of unified bash + Python OOP framework.

## See Also

- [Python OOP Port](../livesync_py/README.md) — Recommended for new deployments
- [Root README](../README.md) — Repository overview, both versions
- [Documentation](../docs/) — Test suites, setup guides
