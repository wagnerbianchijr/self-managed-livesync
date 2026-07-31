"""Safe subprocess execution with error capture and logging."""

import subprocess
from pathlib import Path
from typing import Optional, List, Tuple

from livesync_py.logger import get_logger


class SubprocessError(Exception):
    """Subprocess execution failed."""
    pass


def run_command(
    cmd: List[str],
    cwd: Optional[Path] = None,
    check: bool = True,
    capture_output: bool = True,
    env: Optional[dict] = None,
) -> Tuple[str, str, int]:
    """Run a command safely.

    Args:
        cmd: Command and arguments as list
        cwd: Working directory
        check: Raise SubprocessError on non-zero exit
        capture_output: Capture stdout/stderr
        env: Environment variables dict

    Returns:
        Tuple of (stdout, stderr, exit_code)

    Raises:
        SubprocessError: If check=True and exit code is non-zero
    """
    try:
        result = subprocess.run(
            cmd,
            cwd=cwd,
            capture_output=capture_output,
            text=True,
            encoding='utf-8',
            env=env,
        )

        if check and result.returncode != 0:
            logger = get_logger()
            logger.error(f"Command failed: {' '.join(cmd)}")
            if result.stderr:
                logger.error(f"stderr: {result.stderr}")
            raise SubprocessError(f"Command exited with code {result.returncode}")

        return result.stdout, result.stderr, result.returncode

    except FileNotFoundError:
        logger = get_logger()
        logger.error(f"Command not found: {cmd[0]}")
        raise SubprocessError(f"Command not found: {cmd[0]}")
    except Exception as e:
        logger = get_logger()
        logger.error(f"Subprocess error: {e}")
        raise


def run_psql(
    connstr: str,
    query: str,
    tuples_only: bool = True,
    unaligned: bool = True,
) -> str:
    """Run psql command with query.

    Args:
        connstr: PostgreSQL connection string
        query: SQL query to execute
        tuples_only: Use -t flag (tuples only)
        unaligned: Use -A flag (unaligned output)

    Returns:
        Query output as string
    """
    cmd = ['psql', connstr]
    if tuples_only:
        cmd.append('-t')
    if unaligned:
        cmd.append('-A')
    cmd.extend(['-c', query])

    stdout, stderr, code = run_command(cmd, check=False)
    if code != 0:
        raise SubprocessError(f"psql failed: {stderr}")
    return stdout


def run_pg_dump(
    connstr: str,
    output_file: Path,
    schema: Optional[str] = None,
    section: Optional[str] = None,
    no_privileges: bool = True,
    no_owner: bool = True,
) -> None:
    """Run pg_dump to dump database schema/data.

    Args:
        connstr: Source connection string
        output_file: File to write dump to
        schema: Specific schema to dump (optional)
        section: pre-data, data, or post-data
        no_privileges: Omit privileges (GRANT/REVOKE)
        no_owner: Omit ownership info
    """
    cmd = ['pg_dump', connstr, f'--file={output_file}']
    if no_privileges:
        cmd.append('--no-privileges')
    if no_owner:
        cmd.append('--no-owner')
    if schema:
        cmd.append(f'--schema={schema}')
    if section:
        cmd.append(f'--section={section}')

    stdout, stderr, code = run_command(cmd, check=False)
    if code != 0:
        raise SubprocessError(f"pg_dump failed: {stderr}")


def run_docker(cmd_args: List[str], check: bool = True) -> Tuple[str, str, int]:
    """Run docker command.

    Args:
        cmd_args: Arguments after 'docker'
        check: Raise on non-zero exit

    Returns:
        Tuple of (stdout, stderr, exit_code)
    """
    cmd = ['docker'] + cmd_args
    return run_command(cmd, check=check)
