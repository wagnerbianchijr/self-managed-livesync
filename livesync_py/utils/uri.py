"""Utilities for URI handling and masking."""

import logging
import re
from urllib.parse import urlparse

log = logging.getLogger()
log.setLevel(logging.DEBUG)


def mask_uri(uri: str) -> str:
    """Mask password in a postgres:// URI for safe logging.

    Example:
        postgres://user:secret@host:5432/db → postgres://user:***@host:5432/db
    """
    match = re.match(r"^([^:]+://[^:]+:)(.+)(@[^@]+)$", uri)
    if match:
        return f"{match.group(1)}***{match.group(3)}"
    return uri


def parse_postgres_uri(uri: str) -> dict[str, str | int | None]:
    """Parse a postgres:// URI into components.

    Returns:
        dict with keys: scheme, user, password, host, port, database
    """
    parsed = urlparse(uri)
    x: dict[str, str | int | None] = {}
    x["scheme"] = parsed.scheme
    x["netloc"] = parsed.netloc
    x["path"] = parsed.path or "postgres"
    x["params"] = parsed.params
    x["query"] = parsed.query
    x["fragment"] = parsed.fragment
    x["username"] = parsed.username or "postgres"
    x["password"] = parsed.password or None
    x["hostname"] = parsed.hostname or "localhost"
    x["port"] = int(parsed.port or "5432")
    x["database"] = x["path"].replace("/", "")
    return x


# if __name__ == "__main__":
#     URI = "postgresql://localhost"
#     x = parse_postgres_uri(URI)
#     print(x)
#     URI = "postgresql://myusername:myPass¬!£$%^&*()_+`=@myserver1:9999/postgres?a=1&b=2"
#     x = parse_postgres_uri(URI)
#     print(x)
