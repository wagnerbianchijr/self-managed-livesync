"""Utilities for URI handling and masking."""

import re
from typing import Optional


def mask_uri(uri: str) -> str:
    """Mask password in a postgres:// URI for safe logging.

    Example:
        postgres://user:secret@host:5432/db → postgres://user:***@host:5432/db
    """
    match = re.match(r'^([^:]+://[^:]+:)(.+)(@[^@]+)$', uri)
    if match:
        return f"{match.group(1)}***{match.group(3)}"
    return uri


def parse_postgres_uri(uri: str) -> dict:
    """Parse a postgres:// URI into components.

    Returns:
        dict with keys: scheme, user, password, host, port, database
    """
    # postgres://user:password@host:port/database
    match = re.match(
        r'^postgresql://(?:([^:]+)(?::([^@]*))?@)?([^:/]+)(?::(\d+))?(?:/(.+))?$',
        uri
    )
    if not match:
        # Try postgres:// alias
        match = re.match(
            r'^postgres://(?:([^:]+)(?::([^@]*))?@)?([^:/]+)(?::(\d+))?(?:/(.+))?$',
            uri
        )
    if not match:
        raise ValueError(f"Invalid PostgreSQL URI: {uri}")

    return {
        'scheme': 'postgres',
        'user': match.group(1),
        'password': match.group(2),
        'host': match.group(3),
        'port': int(match.group(4)) if match.group(4) else 5432,
        'database': match.group(5),
    }
