"""CLI entry point for livesync."""

import argparse
import logging
import os
import sys
from pathlib import Path

from commands.apply_indexes import ApplyIndexesCommand
from commands.check import CheckCommand
from commands.check_connectivity import CheckConnectivityCommand
from commands.cleanup import CleanupCommand
from commands.cutover import CutoverCommand
from commands.logs import LogsCommand
from commands.reconcile import ReconcileCommand
from commands.refresh_publication import RefreshPublicationCommand
from commands.setup import SetupCommand
from commands.start import StartCommand
from commands.status import StatusCommand
from commands.stop import StopCommand
from commands.update_check import UpdateCheckCommand
from commands.verify import VerifyCommand

# from config import DEFAULT_ENV_FILE, LivesyncConfig

console_logging = logging.StreamHandler(
    stream=sys.stdout,  # Output to stdout instead of stderr as default
)
console_logging.setLevel(os.environ.get("LOGLEVEL", "WARNING"))  # Optional: change this handler only log level

logging.basicConfig(
    # stream=sys.stdout,   # Output to stdout instead of stderr as default
    format="%(asctime)s.%(msecs)03d: (%(name)s) %(filename)s:%(funcName)s:%(lineno)d %(levelname)s: %(message)s",
    level=logging.DEBUG,  # This should be as low as the streams
    handlers=[console_logging],
    datefmt="%Y-%m-%d %H:%M:%S",
)

# ++ Fine tune these external libs logging if needed
# logging.getLogger("botocore").propagate = False
# logging.getLogger("filelock").setLevel(logging.WARNING)


if os.environ.get("LOGFILE"):
    # file_logging = logging.handlers.WatchedFileHandler(logfilename)
    file_logging = logging.handlers.RotatingFileHandler(
        os.environ.get("LOGFILE", __file__.replace(".py", "") + ".log"), maxBytes=1024 * 1024 * 100, backupCount=100
    )
    file_logging.setFormatter(logging.root.handlers[0].formatter)  # use default formater by default
    file_logging.setLevel(os.environ.get("LOGFILE_LOGLEVEL", logging.root.level))  # default to root logger level

    if str(os.environ.get("LOGFILE")).endswith(".gz"):
        # [StackOverflow](https://stackoverflow.com/questions/26279056/python3-compress-logger-module-logs-on-the-fly)
        import gzip

        file_logging = gzip.open(os.environ.get("LOGFILE"), mode="wt", encoding="utf-8")
        logging.getLogger().addHandler(logging.StreamHandler(file_logging))
    else:
        logging.getLogger().addHandler(file_logging)


def create_parser() -> argparse.ArgumentParser:
    """Create and return the main argument parser."""
    parser = argparse.ArgumentParser(
        prog="livesync",
        description="TimescaleDB Live-Sync: Automated logical replication setup",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )

    # Global options (before subcommands)
    parser.add_argument(
        "--log-file",
        type=Path,
        default=None,
        help="Log all output to file (Apache timestamps, no colors)",
    )

    # Subcommands
    subparsers = parser.add_subparsers(dest="command", help="Available commands")

    # check command
    check_parser = subparsers.add_parser("check", help="Verify prerequisites")
    check_parser.set_defaults(command_class=CheckCommand)

    # check-connectivity command
    conn_parser = subparsers.add_parser(
        "check-connectivity",
        help="Test connectivity to SOURCE and TARGET",
    )
    conn_parser.set_defaults(command_class=CheckConnectivityCommand)
    CheckConnectivityCommand().add_arguments(conn_parser)

    # logs command
    logs_parser = subparsers.add_parser("logs", help="Show livesync container logs")
    logs_parser.set_defaults(command_class=LogsCommand)
    LogsCommand().add_arguments(logs_parser)

    # status command
    status_parser = subparsers.add_parser("status", help="Show container status")
    status_parser.set_defaults(command_class=StatusCommand)
    StatusCommand().add_arguments(status_parser)

    # stop command
    stop_parser = subparsers.add_parser("stop", help="Stop livesync container")
    stop_parser.set_defaults(command_class=StopCommand)
    StopCommand().add_arguments(stop_parser)

    # start command
    start_parser = subparsers.add_parser("start", help="Start livesync container")
    start_parser.set_defaults(command_class=StartCommand)
    StartCommand().add_arguments(start_parser)

    # setup command
    setup_parser = subparsers.add_parser("setup", help="Full setup: GUC, publication, schema sync, hypertable creation")
    setup_parser.set_defaults(command_class=SetupCommand)
    SetupCommand().add_arguments(setup_parser)

    # verify command
    verify_parser = subparsers.add_parser("verify", help="Verify data consistency between SOURCE and TARGET")
    verify_parser.set_defaults(command_class=VerifyCommand)
    VerifyCommand().add_arguments(verify_parser)

    # cleanup command
    cleanup_parser = subparsers.add_parser("cleanup", help="Remove livesync setup (container, schemas, publication)")
    cleanup_parser.set_defaults(command_class=CleanupCommand)
    CleanupCommand().add_arguments(cleanup_parser)

    # refresh-publication command
    refresh_pub_parser = subparsers.add_parser("refresh-publication", help="Refresh publication (pick up ALTER PUBLICATION ADD/DROP TABLE changes)")
    refresh_pub_parser.set_defaults(command_class=RefreshPublicationCommand)
    RefreshPublicationCommand().add_arguments(refresh_pub_parser)

    # reconcile command
    reconcile_parser = subparsers.add_parser("reconcile", help="Fix mismatched tables and chunks via truncate and re-sync")
    reconcile_parser.set_defaults(command_class=ReconcileCommand)
    ReconcileCommand().add_arguments(reconcile_parser)

    # apply-indexes command
    apply_indexes_parser = subparsers.add_parser("apply-indexes", help="Apply deferred indexes and constraints after data sync")
    apply_indexes_parser.set_defaults(command_class=ApplyIndexesCommand)
    ApplyIndexesCommand().add_arguments(apply_indexes_parser)

    # cutover command
    cutover_parser = subparsers.add_parser("cutover", help="Wait for low lag, reset sequences, stop container (final switchover)")
    cutover_parser.set_defaults(command_class=CutoverCommand)
    CutoverCommand().add_arguments(cutover_parser)

    # update-check command
    update_check_parser = subparsers.add_parser("update-check", help="Check Docker Hub for newer livesync and postgres image versions")
    update_check_parser.set_defaults(command_class=UpdateCheckCommand)
    UpdateCheckCommand().add_arguments(update_check_parser)

    return parser


def main() -> int:
    """Main entry point.

    Returns:
        Exit code (0 for success)
    """
    parser = create_parser()
    args = parser.parse_args()

    # Initialize logger with optional file output
    # init_logger(args.log_file)

    # No command specified
    if not args.command:
        parser.print_help()
        return 1

    # Get command class and execute
    if hasattr(args, "command_class"):
        command = args.command_class()
        return command.execute(args)
    else:
        parser.print_help()
        return 1


if __name__ == "__main__":
    sys.exit(main())
