"""Configuration and defaults for livesync."""

from dataclasses import dataclass
from pathlib import Path

DEFAULT_PUBLICATION = "tiger_livesync_pub"
DEFAULT_SUBSCRIPTION = "tiger_livesync_sub"
DEFAULT_LIVESYNC_REPO = "timescale/live-sync"
DEFAULT_LIVESYNC_TAG = "v0.13.4"
DEFAULT_LIVESYNC_IMAGE = f"{DEFAULT_LIVESYNC_REPO}@sha256:fa0b08038be4cd749cd983a8eef13012011ad5b6bd7c828e5769250dffd575f6"
DEFAULT_PG_REPO = "postgres"
DEFAULT_PG_TAG = "18-alpine"
DEFAULT_PG_IMAGE = f"{DEFAULT_PG_REPO}:{DEFAULT_PG_TAG}"
DEFAULT_ENV_FILE = Path.home() / ".live-sync.env"
CONTAINER_NAME = "livesync"
DUMP_DIR = Path("/tmp/livesync-dump")


@dataclass
class LivesyncConfig:
    """Global configuration for livesync operations."""

    source: str = ""
    target: str = ""
    schemas: list[str] = None
    publication: str = DEFAULT_PUBLICATION
    subscription: str = DEFAULT_SUBSCRIPTION
    livesync_image: str = DEFAULT_LIVESYNC_IMAGE
    pg_image: str = DEFAULT_PG_IMAGE
    env_file: Path = DEFAULT_ENV_FILE
    skip_guc: bool = False
    skip_pub: bool = False
    skip_schema: bool = False
    skip_update_check: bool = False
    skip_verify: bool = False
    skip_docker: bool = False
    defer_indexes: bool = False
    skip_hypertable: bool = False
    skip_replica_identity: bool = False
    skip_identity_relax: bool = False
    dry_run: bool = False
    with_roles: bool = False
    with_privileges: bool = False
    with_db_settings: bool = False
    publish_dml: str = ""
    publish_via_partition_root: bool = False
    yes: bool = False
    table_sync_workers: int = None
    copy_data: bool = True
    table_maps: list[dict] = None
    livesync_repo: str = DEFAULT_LIVESYNC_REPO
    livesync_tag: str = DEFAULT_LIVESYNC_TAG
    pg_repo: str = DEFAULT_PG_REPO
    pg_tag: str = DEFAULT_PG_TAG
    log_file: Path = None

    def __post_init__(self):
        if self.schemas is None:
            self.schemas = []
        if self.table_maps is None:
            self.table_maps = []
