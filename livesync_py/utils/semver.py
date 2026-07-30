"""Semantic versioning utilities."""

import re
from typing import Tuple


def parse_version(version: str) -> Tuple[int, int, int, str]:
    """Parse version string into (major, minor, patch, suffix).

    Examples:
        "1.2.3" → (1, 2, 3, "")
        "v1.2.3-alpha" → (1, 2, 3, "-alpha")
        "0.14.0-rc1" → (0, 14, 0, "-rc1")
    """
    version = version.lstrip('v')
    match = re.match(r'^(\d+)\.(\d+)\.(\d+)((?:[-+].*)?)$', version)
    if not match:
        raise ValueError(f"Invalid version format: {version}")

    major = int(match.group(1))
    minor = int(match.group(2))
    patch = int(match.group(3))
    suffix = match.group(4)

    return major, minor, patch, suffix


def compare_versions(v1: str, v2: str) -> int:
    """Compare two semantic versions.

    Args:
        v1: First version string
        v2: Second version string

    Returns:
        0 if equal, 1 if v1 > v2, -1 if v1 < v2
    """
    p1 = parse_version(v1)
    p2 = parse_version(v2)

    # Compare numeric parts
    for i in range(3):
        if p1[i] > p2[i]:
            return 1
        if p1[i] < p2[i]:
            return -1

    # Numeric parts equal — version without suffix > version with suffix
    # e.g. 0.14.0 > 0.14.0-alpha
    has_suffix1 = bool(p1[3])
    has_suffix2 = bool(p2[3])

    if not has_suffix1 and has_suffix2:
        return 1  # v1 is release, v2 is pre-release
    if has_suffix1 and not has_suffix2:
        return -1  # v1 is pre-release, v2 is release
    if has_suffix1 and has_suffix2:
        # Compare suffixes lexicographically
        if p1[3] > p2[3]:
            return 1
        if p1[3] < p2[3]:
            return -1

    return 0


def is_newer(candidate: str, current: str) -> bool:
    """Check if candidate version is newer than current.

    Returns True if candidate > current.
    """
    return compare_versions(candidate, current) > 0
