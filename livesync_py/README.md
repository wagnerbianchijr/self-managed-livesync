# livesync_py — Python OOP Port

Python object-oriented implementation of the bash `livesync.sh` script for managing PostgreSQL logical replication to TimescaleDB targets.

**Status:** ✅ Feature-parity with bash version. Tested against production databases (PostgreSQL 18.3 → TimescaleDB on Tiger Cloud).

## Quick Start

```bash
# Setup replication
python3 -m livesync_py.main setup \
  --source "postgres://user:pass@host:5432/dbname?sslmode=require" \
  --target "postgres://user:pass@host:5432/dbname?sslmode=require" \
  --schema myschema \
  --skip-guc-config \
  --yes

# Verify data sync
python3 -m livesync_py.main verify \
  --source "postgres://user:pass@host:5432/dbname" \
  --target "postgres://user:pass@host:5432/dbname" \
  --schema myschema

# Stop replication
python3 -m livesync_py.main stop

# Check status
python3 -m livesync_py.main status
```

## Commands

| Command | Purpose |
|---------|---------|
| `setup` | Configure GUCs, create publication/subscription, sync schema & data |
| `verify` | Compare row counts between SOURCE and TARGET |
| `reconcile` | Detect and fix mismatched tables |
| `start` | Start livesync Docker container |
| `stop` | Stop livesync Docker container |
| `status` | Show replication status |
| `logs` | Stream container logs |
| `check` | Pre-flight validation (GUCs, connectivity) |
| `check-connectivity` | Test database connections |
| `apply-indexes` | Apply deferred post-data DDL (indexes, constraints) |
| `refresh-publication` | Update publication table list |
| `cutover` | Monitor lag before final switchover |
| `cleanup` | Drop publication, schemas, container |
| `update-check` | Check for new livesync versions |

## Architecture

```
livesync_py/
├── main.py              # CLI entry point (argparse dispatcher)
├── config.py            # Configuration schema (dataclasses)
├── logger.py            # Colored logging + file tee
├── commands/            # Command implementations
│   ├── base.py          # BaseCommand abstract class
│   ├── setup.py         # SetupCommand orchestrator
│   ├── verify.py        # VerifyCommand
│   ├── reconcile.py     # ReconcileCommand
│   ├── start.py         # StartCommand
│   ├── stop.py          # StopCommand
│   └── ...
├── core/                # Business logic
│   ├── database.py      # PostgreSQL wrapper (psycopg2)
│   ├── docker.py        # Docker container management
│   ├── connectivity.py  # Connection testing & version checks
│   ├── replication.py   # GUC config, publication, subscriptions
│   ├── schema.py        # pg_dump/restore, hypertable creation
│   ├── verification.py  # Data consistency checks
│   └── cleanup.py       # Teardown operations
└── utils/               # Utilities
    ├── env.py           # .env file load/save
    ├── subprocess_helper.py  # Safe subprocess execution
    ├── uri.py           # URI parsing & masking
    └── semver.py        # Version comparison
```

## Configuration

Configuration stored in `.env` file after setup:

```bash
export SOURCE=postgres://...
export TARGET=postgres://...
export SCHEMAS=schema1,schema2
export PUBLICATION=tiger_livesync_pub
export SUBSCRIPTION=tiger_livesync_sub
export LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
export TABLE_SYNC_WORKERS=4
export COPY_DATA=true
```

## Error Handling

**UTF-8 Encoding:** All file operations explicitly specify `encoding='utf-8'` to handle non-ASCII characters in schema definitions.

**Subprocess Execution:** Direct file reads use `psql -f` for multi-statement SQL (dump/restore), bypassing single-statement limitations of database wrappers.

**Tiger Cloud Managed Subscriptions:** Subscription state managed via `_ts_live_sync` catalog tables. Clean subscription audit logs before fresh setup to prevent Tiger Cloud state machine issues.

## Key Design Decisions

1. **OOP Pattern:** BaseCommand subclasses for CLI dispatch vs monolithic script
2. **Database Wrapper:** psycopg2 abstraction with automatic retries for transient failures
3. **Docker Integration:** Native subprocess calls vs docker-py SDK (simpler error handling)
4. **Logging:** ANSI colors + Apache Common Log Format timestamps + file tee
5. **Configuration:** Dataclass-based config with .env serialization

## Testing

Run against real databases:

```bash
# Full reset (clean subscriptions, drop schema)
# See ../scripts/ for reset helpers

# Setup
python3 -m livesync_py.main setup --source ... --target ... --schema bianchi --yes

# Verify
python3 -m livesync_py.main verify --source ... --target ... --schema bianchi
```

**Production tested:** PostgreSQL 18.3 → TimescaleDB (Tiger Cloud)

## Known Issues

- Tiger Cloud restricts native `pg_subscription` queries; use `_ts_live_sync` tables instead
- Managed subscriptions auto-disable on certain error conditions; clean audit logs before retry
- Schema dump with non-ASCII characters requires UTF-8 encoding specification

## Attribution

- **Bruno Almeida** (bruno@tigerdata.com) — PostgreSQL helpers, GUC validation, publication management
- **Wagner Bianchi** (wagner@tigerdata.com) — Python OOP port, Tiger Cloud integration

## References

- Original bash version: `../bash/livesync.sh`
- Test suite: `../docs/TEST_SUITE.md`
- Reset procedures: `../scripts/`
