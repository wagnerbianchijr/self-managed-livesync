"""Logging system with colors, timestamps, and file tee."""

import logging
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Optional


class Colors:
    """ANSI color codes."""
    RED = '\033[0;31m'
    GREEN = '\033[0;32m'
    YELLOW = '\033[1;33m'
    CYAN = '\033[0;36m'
    NC = '\033[0m'  # No Color


class TimestampFormatter(logging.Formatter):
    """Format logs with Apache Common Log Format timestamps."""

    def format(self, record: logging.LogRecord) -> str:
        ts = datetime.now().strftime('%d/%b/%Y:%H:%M:%S %z')
        level_name = record.levelname.upper()

        if level_name == 'INFO':
            color = Colors.CYAN
            marker = '[INFO]'
        elif level_name == 'WARNING':
            color = Colors.YELLOW
            marker = '[WARN]'
        elif level_name == 'ERROR':
            color = Colors.RED
            marker = '[ERROR]'
        elif level_name == 'CRITICAL':
            color = Colors.RED
            marker = '[ERROR]'
        else:
            color = Colors.GREEN
            marker = '[OK]'

        colored = f"[{ts}] {color}{marker}{Colors.NC}  {record.getMessage()}"
        return colored


class FileFormatter(logging.Formatter):
    """Format logs for file output (no colors)."""

    def format(self, record: logging.LogRecord) -> str:
        ts = datetime.now().strftime('%d/%b/%Y:%H:%M:%S %z')
        msg = record.getMessage()
        # Strip ANSI codes
        msg = re.sub(r'\x1b\[[0-9;]*m', '', msg)
        return f"[{ts}] {msg}"


class LivesyncLogger:
    """Logger that outputs colored text to stdout and timestamped text to file."""

    def __init__(self, log_file: Optional[Path] = None):
        self.log_file = log_file
        self.logger = logging.getLogger('livesync')
        self.logger.setLevel(logging.DEBUG)
        self.logger.handlers.clear()

        # Console handler (colored)
        console_handler = logging.StreamHandler(sys.stdout)
        console_handler.setLevel(logging.DEBUG)
        console_handler.setFormatter(TimestampFormatter())
        self.logger.addHandler(console_handler)

        # File handler (no colors)
        if log_file:
            log_file.parent.mkdir(parents=True, exist_ok=True)
            file_handler = logging.FileHandler(log_file)
            file_handler.setLevel(logging.DEBUG)
            file_handler.setFormatter(FileFormatter())
            self.logger.addHandler(file_handler)

            # Write header
            with open(log_file, 'a') as f:
                ts = datetime.now().strftime('%d/%b/%Y:%H:%M:%S %z')
                f.write(f"──── livesync.py log started at {ts} ────\n")

    def info(self, msg: str):
        self.logger.info(msg)

    def ok(self, msg: str):
        """Info-level log with [OK] marker."""
        colored = f"{Colors.GREEN}[OK]{Colors.NC}    {msg}"
        self.logger.info(colored)

    def warn(self, msg: str):
        self.logger.warning(msg)

    def error(self, msg: str):
        self.logger.error(msg)

    def die(self, msg: str):
        """Log error and exit."""
        self.logger.critical(msg)
        sys.exit(1)


# Global logger instance
_logger: Optional[LivesyncLogger] = None


def init_logger(log_file: Optional[Path] = None) -> LivesyncLogger:
    """Initialize the global logger."""
    global _logger
    _logger = LivesyncLogger(log_file)
    return _logger


def get_logger() -> LivesyncLogger:
    """Get the global logger (initialize if needed)."""
    global _logger
    if _logger is None:
        _logger = LivesyncLogger()
    return _logger
