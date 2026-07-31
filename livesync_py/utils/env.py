"""Environment file (.env) management."""

import base64
import json
from pathlib import Path
from typing import Optional

from livesync_py.config import LivesyncConfig
from livesync_py.logger import get_logger


class EnvManager:
    """Load and save .env files for livesync configuration."""

    @staticmethod
    def save(config: LivesyncConfig, env_file: Path) -> None:
        """Write configuration to .env file.

        Args:
            config: LivesyncConfig instance
            env_file: Path to .env file
        """
        logger = get_logger()
        logger.info(f"Writing environment file to {env_file}...")

        env_file.parent.mkdir(parents=True, exist_ok=True)

        # Join schemas into comma-separated string
        schemas_csv = ','.join(config.schemas) if config.schemas else ''

        # TABLE_MAPS is list of dicts. Encode as base64-joined JSON.
        table_maps_b64 = ''
        if config.table_maps:
            joined = '\n'.join(json.dumps(tm) for tm in config.table_maps)
            table_maps_b64 = base64.b64encode(joined.encode()).decode()

        content = f"""export SOURCE={config.source}
export TARGET={config.target}
export SCHEMAS={schemas_csv}
export LIVESYNC_IMAGE={config.livesync_image}
export PG_IMAGE={config.pg_image}
export PUBLICATION={config.publication}
export SUBSCRIPTION={config.subscription}
export LIVESYNC_REPO={config.livesync_repo}
export LIVESYNC_TAG={config.livesync_tag}
export PG_REPO={config.pg_repo}
export PG_TAG={config.pg_tag}
export TABLE_SYNC_WORKERS={config.table_sync_workers or ''}
export COPY_DATA={str(config.copy_data).lower()}
export TABLE_MAPS_B64={table_maps_b64}
"""

        env_file.write_text(content)
        env_file.chmod(0o600)
        logger.ok("Environment file written (permissions: 600)")

    @staticmethod
    def load(env_file: Path) -> LivesyncConfig:
        """Load configuration from .env file.

        Args:
            env_file: Path to .env file

        Returns:
            LivesyncConfig instance

        Raises:
            FileNotFoundError: If env_file does not exist
        """
        logger = get_logger()

        if not env_file.exists():
            logger.die(f"Environment file not found: {env_file}. Run 'setup' first.")

        logger.ok(f"Loaded environment from {env_file}")

        content = env_file.read_text(encoding='utf-8')
        env_dict = {}

        for line in content.split('\n'):
            line = line.strip()
            if not line or line.startswith('#') or not line.startswith('export '):
                continue
            # Remove 'export ' prefix
            line = line[7:]
            if '=' in line:
                key, value = line.split('=', 1)
                env_dict[key] = value

        # Parse schemas back into list
        schemas = []
        if env_dict.get('SCHEMAS'):
            schemas = [s.strip() for s in env_dict['SCHEMAS'].split(',') if s.strip()]

        # Decode table maps from base64
        table_maps = []
        if env_dict.get('TABLE_MAPS_B64'):
            try:
                decoded = base64.b64decode(env_dict['TABLE_MAPS_B64']).decode()
                for line in decoded.split('\n'):
                    if line.strip():
                        table_maps.append(json.loads(line))
            except Exception as e:
                logger.warn(f"Failed to decode TABLE_MAPS: {e}")

        return LivesyncConfig(
            source=env_dict.get('SOURCE', ''),
            target=env_dict.get('TARGET', ''),
            schemas=schemas,
            livesync_image=env_dict.get('LIVESYNC_IMAGE', ''),
            pg_image=env_dict.get('PG_IMAGE', ''),
            publication=env_dict.get('PUBLICATION', ''),
            subscription=env_dict.get('SUBSCRIPTION', ''),
            livesync_repo=env_dict.get('LIVESYNC_REPO', ''),
            livesync_tag=env_dict.get('LIVESYNC_TAG', ''),
            pg_repo=env_dict.get('PG_REPO', ''),
            pg_tag=env_dict.get('PG_TAG', ''),
            table_sync_workers=int(env_dict.get('TABLE_SYNC_WORKERS', '0') or '0') or None,
            copy_data=env_dict.get('COPY_DATA', 'true').lower() == 'true',
            table_maps=table_maps,
        )
