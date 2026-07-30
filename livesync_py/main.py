"""CLI entry point for livesync."""

import argparse
import sys
from pathlib import Path

from livesync_py.config import LivesyncConfig, DEFAULT_ENV_FILE
from livesync_py.logger import init_logger
from livesync_py.commands.check import CheckCommand
from livesync_py.commands.check_connectivity import CheckConnectivityCommand
from livesync_py.commands.logs import LogsCommand
from livesync_py.commands.status import StatusCommand
from livesync_py.commands.stop import StopCommand
from livesync_py.commands.start import StartCommand
from livesync_py.commands.setup import SetupCommand
from livesync_py.commands.verify import VerifyCommand
from livesync_py.commands.cleanup import CleanupCommand


def create_parser() -> argparse.ArgumentParser:
    """Create and return the main argument parser."""
    parser = argparse.ArgumentParser(
        prog='livesync',
        description='TimescaleDB Live-Sync: Automated logical replication setup',
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )

    # Global options (before subcommands)
    parser.add_argument(
        '--log-file',
        type=Path,
        default=None,
        help='Log all output to file (Apache timestamps, no colors)',
    )

    # Subcommands
    subparsers = parser.add_subparsers(dest='command', help='Available commands')

    # check command
    check_parser = subparsers.add_parser('check', help='Verify prerequisites')
    check_parser.set_defaults(command_class=CheckCommand)

    # check-connectivity command
    conn_parser = subparsers.add_parser(
        'check-connectivity',
        help='Test connectivity to SOURCE and TARGET',
    )
    conn_parser.set_defaults(command_class=CheckConnectivityCommand)
    CheckConnectivityCommand().add_arguments(conn_parser)

    # logs command
    logs_parser = subparsers.add_parser('logs', help='Show livesync container logs')
    logs_parser.set_defaults(command_class=LogsCommand)
    LogsCommand().add_arguments(logs_parser)

    # status command
    status_parser = subparsers.add_parser('status', help='Show container status')
    status_parser.set_defaults(command_class=StatusCommand)
    StatusCommand().add_arguments(status_parser)

    # stop command
    stop_parser = subparsers.add_parser('stop', help='Stop livesync container')
    stop_parser.set_defaults(command_class=StopCommand)
    StopCommand().add_arguments(stop_parser)

    # start command
    start_parser = subparsers.add_parser('start', help='Start livesync container')
    start_parser.set_defaults(command_class=StartCommand)
    StartCommand().add_arguments(start_parser)

    # setup command
    setup_parser = subparsers.add_parser('setup', help='Full setup: GUC, publication, schema sync, hypertable creation')
    setup_parser.set_defaults(command_class=SetupCommand)
    SetupCommand().add_arguments(setup_parser)

    # verify command
    verify_parser = subparsers.add_parser('verify', help='Verify data consistency between SOURCE and TARGET')
    verify_parser.set_defaults(command_class=VerifyCommand)
    VerifyCommand().add_arguments(verify_parser)

    # cleanup command
    cleanup_parser = subparsers.add_parser('cleanup', help='Remove livesync setup (container, schemas, publication)')
    cleanup_parser.set_defaults(command_class=CleanupCommand)
    CleanupCommand().add_arguments(cleanup_parser)

    # TODO: Add remaining commands (Phase 3+)
    # ✅ check, check-connectivity, logs, status, stop, start, setup, verify, cleanup
    # ⬜ reconcile (chunk-level for hypertables)
    # ⬜ refresh-publication
    # ⬜ apply-indexes (deferred post-sync)
    # ⬜ cutover (lag wait + sequence reset)
    # ⬜ update-check (Docker Hub API)

    return parser


def main() -> int:
    """Main entry point.

    Returns:
        Exit code (0 for success)
    """
    parser = create_parser()
    args = parser.parse_args()

    # Initialize logger with optional file output
    init_logger(args.log_file)

    # No command specified
    if not args.command:
        parser.print_help()
        return 1

    # Get command class and execute
    if hasattr(args, 'command_class'):
        command = args.command_class()
        return command.execute(args)
    else:
        parser.print_help()
        return 1


if __name__ == '__main__':
    sys.exit(main())
