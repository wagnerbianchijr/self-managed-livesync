# TimescaleDB Live-Sync Python Port

This directory contains a Python object-oriented port of `livesync.sh`. The port maintains feature parity while providing better maintainability, testability, and extensibility.

## Status

**Phase 1: Core Infrastructure (Complete)**
- ✅ Logging system with colors and file tee
- ✅ Configuration management (dataclasses)
- ✅ PostgreSQL database wrapper (psycopg2)
- ✅ Docker container operations
- ✅ Subprocess utilities
- ✅ Environment file management (.env)
- ✅ Utility modules (URI masking, semver comparison)
- ✅ Base command class for extensibility

**Phase 2: Basic Commands (In Progress)**
- ✅ `check` — Verify prerequisites
- ✅ `check-connectivity` — Test SOURCE/TARGET connectivity
- ⬜ `setup` — Full setup flow
- ⬜ `start` — Start livesync container
- ⬜ `stop` — Stop container
- ⬜ `logs` — Show container logs
- ⬜ `status` — Show status
- ⬜ `verify` — Verify data integrity
- ⬜ `reconcile` — Fix mismatched tables
- ⬜ `refresh-publication` — Refresh publication after schema changes
- ⬜ `apply-indexes` — Apply deferred indexes/constraints
- ⬜ `cutover` — Cutover to target
- ⬜ `cleanup` — Drop schemas, publication, container
- ⬜ `update-check` — Check for Docker image updates

## Architecture

```
livesync_py/
├── config.py              # Configuration defaults, dataclasses
├── logger.py              # Logging system (colors, timestamps, tee)
├── main.py                # CLI entry point (argparse)
├── core/
│   ├── database.py        # PostgreSQL operations (psycopg2 wrapper)
│   ├── docker.py          # Docker container operations
│   ├── connectivity.py    # Connection tests, version detection
│   ├── prerequisites.py   # (TODO) Prerequisites checking
│   ├── replication.py     # (TODO) GUC config, publication, replica identity
│   ├── schema.py          # (TODO) pg_dump/restore, hypertable creation
│   ├── verification.py    # (TODO) Data verification, chunk reconciliation
│   └── cleanup.py         # (TODO) Cleanup operations
├── commands/
│   ├── base.py            # BaseCommand abstract class
│   ├── check.py           # CheckCommand
│   ├── check_connectivity.py # CheckConnectivityCommand
│   ├── setup.py           # (TODO) SetupCommand
│   ├── start.py           # (TODO) StartCommand
│   ├── ... (other commands)
└── utils/
    ├── env.py             # .env file load/save
    ├── subprocess_helper.py # Subprocess utilities
    ├── uri.py             # URI masking, parsing
    └── semver.py          # Version comparison
```

## Quick Start

### Installation

```bash
cd livesync_py
pip install -r ../requirements.txt
```

### Running Commands

```bash
# Check prerequisites
python livesync check

# Test connectivity
python livesync check-connectivity --env-file ~/.live-sync.env

# View help
python livesync --help
python livesync check-connectivity --help
```

## Design Patterns

### Commands

All commands inherit from `BaseCommand`:

```python
from livesync_py.commands.base import BaseCommand

class MyCommand(BaseCommand):
    def add_arguments(self, parser):
        parser.add_argument('--option', help='An option')

    def execute(self, args) -> int:
        self.info("Doing something...")
        self.ok("Done!")
        return 0
```

Register in `main.py`:

```python
my_parser = subparsers.add_parser('my-command', help='...')
my_parser.set_defaults(command_class=MyCommand)
MyCommand().add_arguments(my_parser)
```

### Database Operations

```python
from livesync_py.core.database import Database

db = Database(connstr)
db.connect()

# Execute query without results
db.execute("ALTER SYSTEM SET wal_level = 'logical';")

# Fetch one row
row = db.fetch_one("SELECT version();")

# Fetch all rows
rows = db.fetch_all("SELECT * FROM pg_tables;")

db.disconnect()
```

### Docker Operations

```python
from livesync_py.core.docker import Docker

Docker.pull_image("timescale/live-sync:v0.13.4")
Docker.run(
    image="timescale/live-sync:v0.13.4",
    name="livesync",
    network="host",
    args=["run", "--publication", "pub", "--subscription", "sub", ...]
)
Docker.logs("livesync")
Docker.stop("livesync", remove=True)
```

### Logging

```python
from livesync_py.logger import get_logger

logger = get_logger()
logger.info("Information message")
logger.ok("Success message")
logger.warn("Warning message")
logger.error("Error message")
logger.die("Fatal error — exit")  # Calls sys.exit(1)
```

### Configuration

```python
from livesync_py.config import LivesyncConfig
from livesync_py.utils.env import EnvManager

# Create config
config = LivesyncConfig(
    source="postgres://...",
    target="postgres://...",
    schemas=["public", "analytics"],
)

# Save to .env
EnvManager.save(config, Path("~/.live-sync.env"))

# Load from .env
config = EnvManager.load(Path("~/.live-sync.env"))
```

## Key Differences from Bash

| Aspect | Bash | Python |
|--------|------|--------|
| Error handling | `set -e`, `|| exit 1` | try/except |
| Subprocess | Shell quoting, pipes | `subprocess.run()` |
| Strings | Variable expansion, here-docs | f-strings |
| Data structures | Arrays, env vars | Dataclasses, dicts, lists |
| Logging | Bash functions with colors | Python logging module |
| CLI | Bash case statements | argparse |

## Testing

Basic integration test (verify CLI structure):

```bash
python livesync check
python livesync check --help
python livesync check-connectivity --help
```

## Migration Path

To fully replace `livesync.sh`:

1. **Implement remaining core modules** (replication, schema, verification, cleanup)
2. **Implement remaining commands** (setup, start, stop, verify, etc.)
3. **Test against .env files** from bash version (compatibility)
4. **Run `test_livesync.sh`** to ensure CLI surface is compatible
5. **Performance benchmarking** (if needed)
6. **Distribution** (PyInstaller for standalone binary, or pip package)

## Development Notes

- **No external API calls yet** — update-check will use Docker Hub API
- **Subprocess retries** — Database class handles retries; Docker may need them too
- **Interactive prompts** — Use `input()` for yes/no confirmations
- **Dry-run mode** — Pass through config, check before making changes
- **File I/O** — All paths use `pathlib.Path` for consistency

## References

- Original bash script: `../livesync.sh` (3563 lines)
- Test suite: `../test_livesync.sh`
- Requirements: `../requirements.txt`
- Memory/context: `.claude/memory/project_*.md`
