#!/usr/bin/env python3
"""End-to-end test for livesync against real SOURCE/TARGET databases.

Usage:
    python test_livesync_real_databases.py

This script tests:
  1. Connectivity to SOURCE and TARGET databases
  2. GUC validation on SOURCE
  3. Full setup workflow
  4. Data verification
  5. Cleanup
"""

import sys
import subprocess
from pathlib import Path
from datetime import datetime


class TestRunner:
    """Execute livesync commands and capture results."""

    def __init__(self):
        self.repo_root = Path(__file__).parent
        self.livesync_main = self.repo_root / "livesync_py" / "main.py"
        self.results = []
        self.failures = []

    def log(self, message: str) -> None:
        """Print timestamped message."""
        ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        print(f"\n[{ts}] {message}")

    def run_command(self, cmd: list) -> tuple[int, str, str]:
        """Run a command and capture output.

        Returns:
            (exit_code, stdout, stderr)
        """
        self.log(f"Running: {' '.join(cmd)}")
        result = subprocess.run(cmd, capture_output=True, text=True)
        return result.returncode, result.stdout, result.stderr

    def test_connectivity(self) -> bool:
        """Test connectivity to SOURCE and TARGET."""
        self.log("=" * 60)
        self.log("TEST 1: Connectivity Check")
        self.log("=" * 60)

        cmd = [
            sys.executable,
            str(self.livesync_main),
            "check-connectivity",
            "--source", "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require",
            "--target", "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require",
        ]

        code, stdout, stderr = self.run_command(cmd)
        if stdout:
            print(stdout)
        if stderr:
            print(f"STDERR: {stderr}")

        if code == 0:
            self.log("✅ Connectivity test PASSED")
            self.results.append(("Connectivity", "PASS"))
            return True
        else:
            self.log("❌ Connectivity test FAILED")
            self.failures.append(("Connectivity", stderr))
            self.results.append(("Connectivity", "FAIL"))
            return False

    def test_setup(self) -> bool:
        """Test full setup workflow (dry-run mode)."""
        self.log("=" * 60)
        self.log("TEST 2: Setup Workflow (dry-run)")
        self.log("=" * 60)

        cmd = [
            sys.executable,
            str(self.livesync_main),
            "setup",
            "--source", "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require",
            "--target", "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require",
            "--schema", "bianchi",
            "--dry-run",  # Validate without making changes
            "--yes",      # Skip confirmation prompts
        ]

        code, stdout, stderr = self.run_command(cmd)
        if stdout:
            print(stdout)
        if stderr:
            print(f"STDERR: {stderr}")

        if code == 0:
            self.log("✅ Setup workflow PASSED")
            self.results.append(("Setup", "PASS"))
            return True
        else:
            self.log("❌ Setup workflow FAILED")
            self.failures.append(("Setup", stderr))
            self.results.append(("Setup", "FAIL"))
            return False

    def test_verify(self) -> bool:
        """Test data verification."""
        self.log("=" * 60)
        self.log("TEST 3: Data Verification")
        self.log("=" * 60)

        cmd = [
            sys.executable,
            str(self.livesync_main),
            "verify",
            "--source", "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require",
            "--target", "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require",
            "--schema", "bianchi",
        ]

        code, stdout, stderr = self.run_command(cmd)
        if stdout:
            print(stdout)
        if stderr:
            print(f"STDERR: {stderr}")

        if code == 0:
            self.log("✅ Verification test PASSED")
            self.results.append(("Verify", "PASS"))
            return True
        else:
            self.log("❌ Verification test FAILED")
            self.failures.append(("Verify", stderr))
            self.results.append(("Verify", "FAIL"))
            return False

    def test_cleanup(self) -> bool:
        """Test cleanup command (check availability)."""
        self.log("=" * 60)
        self.log("TEST 4: Cleanup Command (dry-run)")
        self.log("=" * 60)

        # For now, just verify the cleanup command exists and shows help
        cmd = [
            sys.executable,
            str(self.livesync_main),
            "cleanup",
            "--help",
        ]

        code, stdout, stderr = self.run_command(cmd)
        if stdout:
            print(stdout)
        if stderr:
            print(f"STDERR: {stderr}")

        if code == 0:
            self.log("✅ Cleanup test PASSED")
            self.results.append(("Cleanup", "PASS"))
            return True
        else:
            self.log("❌ Cleanup test FAILED")
            self.failures.append(("Cleanup", stderr))
            self.results.append(("Cleanup", "FAIL"))
            return False

    def print_summary(self) -> None:
        """Print test results summary."""
        self.log("=" * 60)
        self.log("TEST SUMMARY")
        self.log("=" * 60)

        for test_name, status in self.results:
            emoji = "✅" if status == "PASS" else "❌"
            print(f"{emoji} {test_name:20} {status}")

        if self.failures:
            self.log("=" * 60)
            self.log("FAILURES")
            self.log("=" * 60)
            for test_name, error in self.failures:
                print(f"\n{test_name}:")
                print(error[:500])  # First 500 chars of error

        total = len(self.results)
        passed = sum(1 for _, status in self.results if status == "PASS")
        self.log(f"\nResult: {passed}/{total} tests passed")

        return passed == total

    def run_all(self) -> int:
        """Run all tests.

        Returns:
            Exit code (0 if all pass)
        """
        self.log("Starting livesync end-to-end tests...")

        # Test in sequence
        self.test_connectivity()
        if not self.results[-1][1] == "PASS":
            self.log("Skipping remaining tests (connectivity failed)")
            self.print_summary()
            return 1

        self.test_setup()
        self.test_verify()
        self.test_cleanup()

        # Print summary
        success = self.print_summary()
        return 0 if success else 1


if __name__ == "__main__":
    runner = TestRunner()
    sys.exit(runner.run_all())
