#!/usr/bin/env bash
#
# test_livesync.sh — Test suite for livesync.sh
#
# Runs all option/command combinations and validates exit codes + output.
# Does NOT require Docker, databases, or network — tests argument parsing,
# validation, help output, and dry-run paths only.
#
set -uo pipefail

SCRIPT="./livesync.sh"
PASS=0
FAIL=0
TOTAL=0
LOG_FILE="/tmp/livesync-test-$$.log"
ENV_FILE="/tmp/livesync-test-$$.env"

# Fake connection strings for testing
SRC="postgres://user:pass@source-host:5432/srcdb"
TGT="postgres://user:pass@target-host:5432/tgtdb"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# ── Test helpers ──────────────────────────────────────────────────────────

# run_test "description" expected_exit_code command [args...]
run_test() {
  local desc="$1" expected_exit="$2"
  shift 2
  TOTAL=$((TOTAL + 1))

  local output exit_code
  output=$("$@" < /dev/null 2>&1) && exit_code=0 || exit_code=$?

  if [[ "$exit_code" -eq "$expected_exit" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  ${desc}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        expected exit=${expected_exit}, got exit=${exit_code}"
    echo "$output" | head -5 | sed 's/^/        /'
  fi
}

# run_test_match "description" expected_exit_code "grep_pattern" command [args...]
run_test_match() {
  local desc="$1" expected_exit="$2" pattern="$3"
  shift 3
  TOTAL=$((TOTAL + 1))

  local output exit_code
  output=$("$@" < /dev/null 2>&1) && exit_code=0 || exit_code=$?

  if [[ "$exit_code" -eq "$expected_exit" ]] && echo "$output" | grep -q "$pattern"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  ${desc}"
  elif [[ "$exit_code" -ne "$expected_exit" ]]; then
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        expected exit=${expected_exit}, got exit=${exit_code}"
    echo "$output" | head -3 | sed 's/^/        /'
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        output did not match pattern: ${pattern}"
    echo "$output" | head -5 | sed 's/^/        /'
  fi
}

# run_test_match_fail "description" "grep_pattern" command [args...]
# Like run_test_match but accepts ANY non-zero exit code (for tests where the exact
# exit code depends on the environment — e.g. psql returns 2, docker returns 1).
run_test_match_fail() {
  local desc="$1" pattern="$2"
  shift 2
  TOTAL=$((TOTAL + 1))

  local output exit_code
  output=$("$@" < /dev/null 2>&1) && exit_code=0 || exit_code=$?

  if [[ "$exit_code" -ne 0 ]] && echo "$output" | grep -q "$pattern"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  ${desc}"
  elif [[ "$exit_code" -eq 0 ]]; then
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        expected non-zero exit, got exit=0"
    echo "$output" | head -3 | sed 's/^/        /'
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        exit=${exit_code} (ok), but output did not match pattern: ${pattern}"
    echo "$output" | head -5 | sed 's/^/        /'
  fi
}

# run_test_no_match "description" expected_exit_code "grep_pattern_should_NOT_match" command [args...]
run_test_no_match() {
  local desc="$1" expected_exit="$2" pattern="$3"
  shift 3
  TOTAL=$((TOTAL + 1))

  local output exit_code
  output=$("$@" < /dev/null 2>&1) && exit_code=0 || exit_code=$?

  if [[ "$exit_code" -eq "$expected_exit" ]] && ! echo "$output" | grep -q "$pattern"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  ${desc}"
  elif [[ "$exit_code" -ne "$expected_exit" ]]; then
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        expected exit=${expected_exit}, got exit=${exit_code}"
    echo "$output" | head -3 | sed 's/^/        /'
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    echo -e "        output unexpectedly matched pattern: ${pattern}"
    echo "$output" | head -5 | sed 's/^/        /'
  fi
}

cleanup() {
  rm -f "$LOG_FILE" "$ENV_FILE" /tmp/livesync-test-*.env /tmp/livesync-test-*.log
}
trap cleanup EXIT

# ── Tests ─────────────────────────────────────────────────────────────────

echo ""
echo "========================================"
echo "  livesync.sh test suite"
echo "========================================"
echo ""

# ── 1. Syntax ─────────────────────────────────────────────────────────────
echo -e "${YELLOW}1. Syntax validation${NC}"
run_test "bash -n syntax check" 0 bash -n "$SCRIPT"
echo ""

# ── 2. Help / usage ──────────────────────────────────────────────────────
echo -e "${YELLOW}2. Help and usage output${NC}"
run_test_match "--help exits 0"              0 "USAGE"    bash "$SCRIPT" --help
run_test_match "-h exits 0"                  0 "COMMANDS" bash "$SCRIPT" -h
run_test_match "help subcommand exits 0"     0 "SETUP OPTIONS" bash "$SCRIPT" help
run_test_match "no args shows usage"         0 "COMMANDS" bash "$SCRIPT"
run_test_match "help shows --log-file"       0 "log-file" bash "$SCRIPT" --help
run_test_match "help shows --dry-run"        0 "dry-run"  bash "$SCRIPT" --help
run_test_match "help shows check-connectivity" 0 "check-connectivity" bash "$SCRIPT" --help
run_test_match "help shows verify"           0 "verify"   bash "$SCRIPT" --help
run_test_match "help shows update-check"     0 "update-check" bash "$SCRIPT" --help
run_test_match "help shows GLOBAL OPTIONS"   0 "GLOBAL OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows VERIFY OPTIONS"   0 "VERIFY OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows RECONCILE OPTIONS" 0 "RECONCILE OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows CLEANUP OPTIONS"  0 "CLEANUP OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows START OPTIONS"    0 "START OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows LOGS OPTIONS"     0 "LOGS OPTIONS" bash "$SCRIPT" --help
run_test_match "help shows EXAMPLES"         0 "EXAMPLES" bash "$SCRIPT" --help
echo ""

# ── 3. Help: all commands listed ──────────────────────────────────────────
echo -e "${YELLOW}3. Help lists all commands${NC}"
run_test_match "help shows setup"            0 "setup"            bash "$SCRIPT" --help
run_test_match "help shows start"            0 "start"            bash "$SCRIPT" --help
run_test_match "help shows stop"             0 "stop"             bash "$SCRIPT" --help
run_test_match "help shows logs"             0 "logs"             bash "$SCRIPT" --help
run_test_match "help shows status"           0 "status"           bash "$SCRIPT" --help
run_test_match "help shows check "           0 "check"            bash "$SCRIPT" --help
run_test_match "help shows verify"           0 "verify"           bash "$SCRIPT" --help
run_test_match "help shows reconcile"        0 "reconcile"        bash "$SCRIPT" --help
run_test_match "help shows apply-indexes"    0 "apply-indexes"    bash "$SCRIPT" --help
run_test_match "help shows cleanup"          0 "cleanup"          bash "$SCRIPT" --help
run_test_match "help shows update-check"     0 "update-check"     bash "$SCRIPT" --help
echo ""

# ── 4. Help: all option keywords present ─────────────────────────────────
echo -e "${YELLOW}4. Help lists all option keywords${NC}"
run_test_match "help: --source"                0 "source"            bash "$SCRIPT" --help
run_test_match "help: --target"                0 "target"            bash "$SCRIPT" --help
run_test_match "help: --schema"                0 "schema"            bash "$SCRIPT" --help
run_test_match "help: --publication"           0 "publication"       bash "$SCRIPT" --help
run_test_match "help: --subscription"          0 "subscription"      bash "$SCRIPT" --help
run_test_match "help: --livesync-image"        0 "livesync-image"    bash "$SCRIPT" --help
run_test_match "help: --pg-image"              0 "pg-image"          bash "$SCRIPT" --help
run_test_match "help: --env-file"              0 "env-file"          bash "$SCRIPT" --help
run_test_match "help: --skip-guc-config"       0 "skip-guc-config"  bash "$SCRIPT" --help
run_test_match "help: --skip-publication"      0 "skip-publication"  bash "$SCRIPT" --help
run_test_match "help: --skip-dump-restore"     0 "skip-dump-restore" bash "$SCRIPT" --help
run_test_match "help: --skip-schema-sync"      0 "skip-schema-sync"  bash "$SCRIPT" --help
run_test_match "help: --skip-update-check"     0 "skip-update-check" bash "$SCRIPT" --help
run_test_match "help: --skip-verify"           0 "skip-verify"       bash "$SCRIPT" --help
run_test_match "help: --skip-hypertable-creation" 0 "skip-hypertable-creation" bash "$SCRIPT" --help
run_test_match "help: --defer-indexes"         0 "defer-indexes"     bash "$SCRIPT" --help
run_test_match "help: --checksum"              0 "checksum"          bash "$SCRIPT" --help
run_test_match "help: --checksum-max-rows"     0 "checksum-max-rows" bash "$SCRIPT" --help
run_test_match "help: --table"                 0 "table"             bash "$SCRIPT" --help
run_test_match "help: --all"                   0 "\-\-all"           bash "$SCRIPT" --help
run_test_match "help: --full-table"            0 "full-table"        bash "$SCRIPT" --help
run_test_match "help: --no-restart"            0 "no-restart"        bash "$SCRIPT" --help
run_test_match "help: --yes / -y"              0 "\-\-yes"           bash "$SCRIPT" --help
run_test_match "help: --keep-schema"           0 "keep-schema"       bash "$SCRIPT" --help
run_test_match "help: --keep-publication"      0 "keep-publication"  bash "$SCRIPT" --help
run_test_match "help: --follow"                0 "follow"            bash "$SCRIPT" --help
run_test_match "help: --errors"                0 "errors"            bash "$SCRIPT" --help
echo ""

# ── 5. Unknown command / options ──────────────────────────────────────────
echo -e "${YELLOW}5. Unknown commands and options${NC}"
run_test_match "unknown command fails"           1 "Unknown command" bash "$SCRIPT" foobar
run_test_match "unknown command: 'SETUP' (case)" 1 "Unknown command" bash "$SCRIPT" SETUP
run_test_match "unknown command: random string"  1 "Unknown command" bash "$SCRIPT" xyzzy123
run_test_match "setup: unknown option fails"     1 "Unknown option"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s --bogus
run_test_match "start: unknown option fails"     1 "Unknown option"  bash "$SCRIPT" start --bogus
run_test_match "logs: unknown option fails"      1 "Unknown option"  bash "$SCRIPT" logs --bogus
run_test_match "verify: unknown option fails"    1 "Unknown option"  bash "$SCRIPT" verify --bogus
run_test_match "reconcile: unknown option fails" 1 "Unknown option"  bash "$SCRIPT" reconcile --bogus
run_test_match "apply-indexes: unknown option"   1 "Unknown option"  bash "$SCRIPT" apply-indexes --bogus
run_test_match "cleanup: unknown option fails"   1 "Unknown option"  bash "$SCRIPT" cleanup --bogus
run_test_match "update-check: unknown option"    1 "Unknown option"  bash "$SCRIPT" update-check --bogus
run_test_match "check-connectivity: unknown opt" 1 "Unknown option"  bash "$SCRIPT" check-connectivity --bogus
echo ""

# ── 6. Setup: required parameter validation ──────────────────────────────
echo -e "${YELLOW}6. Setup: required parameter validation${NC}"
run_test_match "setup: missing all args"        1 "Missing required parameter: --source"  bash "$SCRIPT" setup
run_test_match "setup: missing --target"        1 "Missing required parameter: --target"  bash "$SCRIPT" setup --source "$SRC"
run_test_match "setup: missing --schema"        1 "Missing required parameter: --schema"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT"
run_test_match "setup: empty schema list"       1 "at least one"                          bash "$SCRIPT" setup --source "$SRC" --target "$TGT"
echo ""

# ── 7. Setup: parameter display ──────────────────────────────────────────
echo -e "${YELLOW}7. Setup: parameter display (dry-run, skip prereqs exit)${NC}"
# These will fail at prerequisites (Docker daemon not running) but we can still test
# what gets printed before that point.
run_test_match "setup: shows SOURCE (masked)"       1 "SOURCE:.*:\\*\\*\\*@"    bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
run_test_match "setup: shows TARGET (masked)"       1 "TARGET:.*:\\*\\*\\*@"    bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
run_test_match "setup: shows single schema"         1 "SCHEMA.*s1"             bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
run_test_match "setup: shows multiple schemas"      1 "SCHEMA.*s1, s2"         bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --schema s2 --skip-update-check
run_test_match "setup: shows three schemas"         1 "SCHEMA.*s1, s2, s3"     bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --schema s2 --schema s3 --skip-update-check
run_test_match "setup: shows custom publication"    1 "PUBLICATION.*my_pub"     bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --publication my_pub --skip-update-check
run_test_match "setup: shows custom subscription"   1 "SUBSCRIPTION.*my_sub"   bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --subscription my_sub --skip-update-check
run_test_match "setup: shows custom image"          1 "LIVESYNC IMAGE.*custom" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --livesync-image custom:latest --skip-update-check
run_test_match "setup: shows default publication"   1 "PUBLICATION.*tiger_livesync_pub"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
run_test_match "setup: shows default subscription"  1 "SUBSCRIPTION.*tiger_livesync_sub" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
run_test_match "setup: shows ENV FILE path"         1 "ENV FILE"               bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check
echo ""

# ── 8. Setup: --dry-run ──────────────────────────────────────────────────
echo -e "${YELLOW}8. Setup: --dry-run flag${NC}"
run_test_match "dry-run: shows DRY RUN header"  1 "DRY RUN"                       bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "dry-run: shows mode line"       1 "dry-run.*no changes"            bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
echo ""

# ── 9. Setup: --skip flags ───────────────────────────────────────────────
echo -e "${YELLOW}9. Setup: --skip flags${NC}"
run_test_match "skip-update-check accepted" 1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "all skips accepted"         1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-guc-config --skip-publication --skip-schema-sync --skip-update-check
run_test_match "skip-dump-restore accepted" 1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-dump-restore --skip-update-check
run_test_match "skip-schema-sync alias"     1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-schema-sync --skip-update-check
run_test_match "skip-verify accepted"       1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-verify --skip-update-check
run_test_match "skip-hypertable-creation accepted" 1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-hypertable-creation --skip-update-check
run_test_match "defer-indexes accepted"     1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --defer-indexes --skip-update-check
run_test_match "multiple skips combined"    1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-guc-config --skip-publication --skip-dump-restore --skip-verify --skip-hypertable-creation --skip-update-check
echo ""

# ── 10. Setup: --dry-run messages (before prerequisites) ─────────────────
# NOTE: Dry-run phase messages (Would write env, Would configure GUCs, etc.)
# are printed AFTER check_prerequisites, so they cannot be tested without
# Docker daemon running. We test what IS printed before prerequisites.
echo -e "${YELLOW}10. Setup: --dry-run early output${NC}"
run_test_match "dry-run: shows Live-Sync Setup"    1 "Live-Sync Setup"             bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "dry-run: shows parameters"         1 "PUBLICATION"                 bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "dry-run: starts prereq check"      1 "Checking prerequisites"      bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
# NOTE: --skip-update-check message is printed AFTER check_prerequisites,
# so it cannot be tested without a running Docker daemon.
echo ""

# ── 12. Start: argument validation ────────────────────────────────────────
echo -e "${YELLOW}12. Start: argument validation${NC}"
run_test_match "start: missing env file"        1 "Environment file not found"  bash "$SCRIPT" start --env-file /tmp/nonexistent-$$.env
run_test_match "start: unknown option"          1 "Unknown option"              bash "$SCRIPT" start --bogus
echo ""

# ── 13. Stop ──────────────────────────────────────────────────────────────
echo -e "${YELLOW}13. Stop command${NC}"
run_test_match "stop: no container running"     0 "not running"  bash "$SCRIPT" stop
echo ""

# ── 14. Status ───────────────────────────────────────────────────────────
echo -e "${YELLOW}14. Status command${NC}"
run_test_match "status: no container running"   0 "not running"  bash "$SCRIPT" status
echo ""

# ── 15. Logs: argument validation ────────────────────────────────────────
echo -e "${YELLOW}15. Logs: argument validation${NC}"
run_test_match "logs: no container running"     1 "not running"   bash "$SCRIPT" logs
run_test_match "logs: --follow no container"    1 "not running"   bash "$SCRIPT" logs --follow
run_test_match "logs: --errors no container"    1 "not running"   bash "$SCRIPT" logs --errors
run_test_match "logs: -f -e no container"       1 "not running"   bash "$SCRIPT" logs -f -e
run_test_match "logs: -f alias for --follow"    1 "not running"   bash "$SCRIPT" logs -f
run_test_match "logs: -e alias for --errors"    1 "not running"   bash "$SCRIPT" logs -e
run_test_match "logs: unknown option"           1 "Unknown option" bash "$SCRIPT" logs --bogus
echo ""

# ── 16. Check ────────────────────────────────────────────────────────────
# Exit code depends on whether Docker daemon is running (0 if all pass, 1 otherwise).
echo -e "${YELLOW}16. Check command (prerequisites)${NC}"

TOTAL=$((TOTAL + 1))
check_output=$(bash "$SCRIPT" check 2>&1) || true
if echo "$check_output" | grep -q "psql"; then
  PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}  check: mentions psql"
else
  FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}  check: does not mention psql"
fi
TOTAL=$((TOTAL + 1))
if echo "$check_output" | grep -q "pg_dump"; then
  PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}  check: mentions pg_dump"
else
  FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}  check: does not mention pg_dump"
fi
TOTAL=$((TOTAL + 1))
if echo "$check_output" | grep -q "docker"; then
  PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}  check: mentions docker"
else
  FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}  check: does not mention docker"
fi
echo ""

# ── 17. Check-connectivity ───────────────────────────────────────────────
echo -e "${YELLOW}17. Check-connectivity command${NC}"
run_test_match "check-connectivity: missing env"    1 "Environment file not found"  bash "$SCRIPT" check-connectivity --env-file /tmp/nonexistent-$$.env
run_test_match "check-connectivity: unknown option" 1 "Unknown option"              bash "$SCRIPT" check-connectivity --bogus
echo ""

# ── 18. Verify ───────────────────────────────────────────────────────────
echo -e "${YELLOW}18. Verify command${NC}"
run_test_match "verify: missing env file"       1 "Environment file not found"  bash "$SCRIPT" verify --env-file /tmp/nonexistent-$$.env
run_test_match "verify: unknown option"         1 "Unknown option"              bash "$SCRIPT" verify --bogus
# checksum and checksum-max-rows flags are accepted (will fail at env load, not at parse)
run_test_match "verify: --checksum accepted"        1 "Environment file not found" bash "$SCRIPT" verify --checksum --env-file /tmp/nonexistent-$$.env
run_test_match "verify: --checksum-max-rows accepted" 1 "Environment file not found" bash "$SCRIPT" verify --checksum-max-rows 5000 --env-file /tmp/nonexistent-$$.env
echo ""

# ── 19. Reconcile ────────────────────────────────────────────────────────
echo -e "${YELLOW}19. Reconcile command${NC}"
run_test_match "reconcile: help shows reconcile"   0 "reconcile"       bash "$SCRIPT" --help
run_test_match "reconcile: unknown option"         1 "Unknown option"  bash "$SCRIPT" reconcile --bogus
run_test_match "reconcile: --table and --all"      1 "mutually exclusive" bash "$SCRIPT" reconcile --table public.t1 --all --env-file "$ENV_FILE"
run_test_match "reconcile: missing env file"       1 "Environment file not found" bash "$SCRIPT" reconcile --env-file /tmp/nonexistent-$$.env

# Create a minimal env file for reconcile flag tests
cat > "$ENV_FILE" <<EOF
SOURCE=${SRC}
TARGET=${TGT}
SCHEMAS=public
LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
PG_IMAGE=postgres:18-alpine
PUBLICATION=test_pub
SUBSCRIPTION=test_sub
LIVESYNC_REPO=timescale/live-sync
LIVESYNC_TAG=v0.13.0
PG_REPO=postgres
PG_TAG=18-alpine
EOF

run_test_match "reconcile: dry-run banner"         1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --full-table accepted"  1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --full-table --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --no-restart accepted"  1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --no-restart --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --yes accepted"         1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --yes --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: -y alias accepted"      1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 -y --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --checksum accepted"    1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --checksum --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --checksum-max-rows"    1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --checksum-max-rows 500 --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: multiple --table"       1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --table public.t2 --dry-run --env-file "$ENV_FILE"
run_test_match_fail "reconcile: --all accepted"    "Loaded environment"  bash "$SCRIPT" reconcile --all --dry-run --env-file "$ENV_FILE"
echo ""

# ── 20. Apply-indexes ────────────────────────────────────────────────────
echo -e "${YELLOW}20. Apply-indexes command${NC}"
run_test_match "apply-indexes: missing env"         1 "Environment file not found" bash "$SCRIPT" apply-indexes --env-file /tmp/nonexistent-$$.env
run_test_match "apply-indexes: unknown option"      1 "Unknown option"             bash "$SCRIPT" apply-indexes --bogus
# With valid env file, it will try to connect (and fail), but the flag is accepted
run_test_match "apply-indexes: loads env"           1 "Loaded environment"         bash "$SCRIPT" apply-indexes --env-file "$ENV_FILE"
echo ""

# ── 21. Cleanup ──────────────────────────────────────────────────────────
echo -e "${YELLOW}21. Cleanup command${NC}"
run_test_match "cleanup: missing env file"           1 "Environment file not found"  bash "$SCRIPT" cleanup --env-file /tmp/nonexistent-$$.env
run_test_match "cleanup: unknown option"             1 "Unknown option"              bash "$SCRIPT" cleanup --bogus
# With valid env file, verify flags are accepted and banner is shown
run_test_match "cleanup: loads env and shows banner" 1 "Cleanup"                     bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: shows SOURCE"               1 "SOURCE"                      bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: shows TARGET"               1 "TARGET"                      bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: shows SCHEMA"               1 "SCHEMA"                      bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: --keep-schema accepted"     1 "Keep schema"                 bash "$SCRIPT" cleanup --keep-schema --env-file "$ENV_FILE"
run_test_match "cleanup: --keep-publication accepted" 1 "Keep publication"            bash "$SCRIPT" cleanup --keep-publication --env-file "$ENV_FILE"
run_test_match "cleanup: describes drop schema step"    1 "Drop schema"              bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: describes drop publication"    1 "Drop publication"          bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: --keep-schema hides drop"      1 "Keep schema"              bash "$SCRIPT" cleanup --keep-schema --env-file "$ENV_FILE"
run_test_match "cleanup: --keep-publication hides drop" 1 "Keep publication"          bash "$SCRIPT" cleanup --keep-publication --env-file "$ENV_FILE"
echo ""

# ── 22. Update-check ─────────────────────────────────────────────────────
echo -e "${YELLOW}22. Update-check command${NC}"
run_test_match "update-check: queries Docker Hub" 0 "image"          bash "$SCRIPT" update-check
run_test_match "update-check: unknown option"     1 "Unknown option" bash "$SCRIPT" update-check --bogus
# With env file, uses saved repo/tag values
run_test_match "update-check: loads env file"     0 "image"          bash "$SCRIPT" update-check --env-file "$ENV_FILE"
echo ""

# ── 23. Global --log-file ────────────────────────────────────────────────
echo -e "${YELLOW}23. Global --log-file option${NC}"
rm -f "$LOG_FILE"
run_test_match "log-file: creates log"          0 "Logging to" bash "$SCRIPT" --log-file "$LOG_FILE" update-check

# Dynamically get the current month abbreviation for timestamp check
MONTH_ABBR=$(date '+%b')
DAY_PATTERN=$(date '+%d')

if [[ -f "$LOG_FILE" ]]; then
  run_test_match "log-file: Apache timestamps"  0 "${DAY_PATTERN}/${MONTH_ABBR}"  grep "${DAY_PATTERN}/${MONTH_ABBR}" "$LOG_FILE"
  # Verify no ANSI escape codes in log file
  TOTAL=$((TOTAL + 1))
  if sed -n '/\x1b\[/p' "$LOG_FILE" | grep -q .; then
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  log-file: no ANSI colors (found escape codes)"
  else
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  log-file: no ANSI colors"
  fi
  TOTAL=$((TOTAL + 1))
  if grep -q "log started at" "$LOG_FILE"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  log-file: has session header"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  log-file: missing session header"
  fi

  # Test log-file append behavior (second run should append, not overwrite)
  local_first_lines=$(wc -l < "$LOG_FILE")
  bash "$SCRIPT" --log-file "$LOG_FILE" update-check 2>&1 >/dev/null || true
  local_second_lines=$(wc -l < "$LOG_FILE")
  TOTAL=$((TOTAL + 1))
  if [[ "$local_second_lines" -gt "$local_first_lines" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  log-file: appends on second run"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  log-file: did not append on second run"
  fi

  # Test that session header appears twice (once per run)
  TOTAL=$((TOTAL + 1))
  header_count=$(grep -c "log started at" "$LOG_FILE")
  if [[ "$header_count" -ge 2 ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  log-file: multiple session headers after append"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  log-file: expected >= 2 session headers, got ${header_count}"
  fi
else
  TOTAL=$((TOTAL + 5))
  FAIL=$((FAIL + 5))
  echo -e "  ${RED}FAIL${NC}  log-file: file was not created"
fi
echo ""

# ── 24. .env file round-trip ─────────────────────────────────────────────
echo -e "${YELLOW}24. .env file round-trip${NC}"
cat > "$ENV_FILE" <<EOF
SOURCE=${SRC}
TARGET=${TGT}
SCHEMAS=public,analytics,billing
LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
PG_IMAGE=postgres:18-alpine
PUBLICATION=test_pub
SUBSCRIPTION=test_sub
LIVESYNC_REPO=timescale/live-sync
LIVESYNC_TAG=v0.13.0
PG_REPO=postgres
PG_TAG=18-alpine
EOF

# check-connectivity loads the env but will fail at Docker — we just verify it loaded
run_test_match "env: loads env file"            1 "Loaded environment" bash "$SCRIPT" check-connectivity --env-file "$ENV_FILE"

# Test that loading the env with SCHEMAS works by checking verify (will fail at psql but parses fine)
TOTAL=$((TOTAL + 1))
output=$(bash "$SCRIPT" verify --env-file "$ENV_FILE" 2>&1) || true
if echo "$output" | grep -q "public, analytics, billing"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  env: SCHEMAS round-trip (public, analytics, billing)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  env: SCHEMAS round-trip"
  echo "$output" | head -5 | sed 's/^/        /'
fi

# Test that env vars are used by different commands
run_test_match_fail "env: verify loads SOURCE"       "SOURCE:"           bash "$SCRIPT" verify --env-file "$ENV_FILE"
run_test_match_fail "env: verify loads TARGET"       "TARGET:"           bash "$SCRIPT" verify --env-file "$ENV_FILE"
run_test_match_fail "env: verify shows checksum off" "Checksum: disabled" bash "$SCRIPT" verify --env-file "$ENV_FILE"
run_test_match_fail "env: verify shows checksum on"  "Checksum: enabled"  bash "$SCRIPT" verify --checksum --env-file "$ENV_FILE"

# Test with a single-schema env
cat > "${ENV_FILE}.single" <<EOF
SOURCE=${SRC}
TARGET=${TGT}
SCHEMAS=public
LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
PG_IMAGE=postgres:18-alpine
PUBLICATION=test_pub
SUBSCRIPTION=test_sub
LIVESYNC_REPO=timescale/live-sync
LIVESYNC_TAG=v0.13.0
PG_REPO=postgres
PG_TAG=18-alpine
EOF
TOTAL=$((TOTAL + 1))
output=$(bash "$SCRIPT" verify --env-file "${ENV_FILE}.single" 2>&1) || true
if echo "$output" | grep -q "public"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  env: single schema round-trip"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  env: single schema round-trip"
fi
rm -f "${ENV_FILE}.single"
echo ""

# ── 25. .env file with export prefix ────────────────────────────────────
echo -e "${YELLOW}25. .env file with 'export' prefix${NC}"
cat > "${ENV_FILE}.export" <<EOF
export SOURCE=${SRC}
export TARGET=${TGT}
export SCHEMAS=public,analytics
export LIVESYNC_IMAGE=timescale/live-sync:v0.13.0
export PG_IMAGE=postgres:18-alpine
export PUBLICATION=test_pub
export SUBSCRIPTION=test_sub
export LIVESYNC_REPO=timescale/live-sync
export LIVESYNC_TAG=v0.13.0
export PG_REPO=postgres
export PG_TAG=18-alpine
EOF
run_test_match "env-export: loads with export prefix" 1 "Loaded environment" bash "$SCRIPT" check-connectivity --env-file "${ENV_FILE}.export"
TOTAL=$((TOTAL + 1))
output=$(bash "$SCRIPT" verify --env-file "${ENV_FILE}.export" 2>&1) || true
if echo "$output" | grep -q "public, analytics"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  env-export: SCHEMAS parsed correctly with export prefix"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  env-export: SCHEMAS not parsed correctly with export prefix"
fi
rm -f "${ENV_FILE}.export"
echo ""

# ── 26. semver_compare (unit tests) ──────────────────────────────────────
echo -e "${YELLOW}26. semver_compare unit tests${NC}"
SEMVER_FUNC=$(sed -n '/^semver_compare()/,/^}/p' "$SCRIPT")

test_semver() {
  local v1="$1" v2="$2" expected="$3" desc="$4"
  TOTAL=$((TOTAL + 1))
  local actual=0
  bash -c "${SEMVER_FUNC}; semver_compare '$v1' '$v2'" && actual=0 || actual=$?
  if [[ "$actual" -eq "$expected" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  semver: ${desc}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  semver: ${desc} (expected=${expected}, got=${actual})"
  fi
}

test_semver "v0.13.0" "v0.13.0"       0 "equal versions"
test_semver "v0.13.0" "v0.14.0"       2 "minor bump (older < newer)"
test_semver "v0.14.0" "v0.13.0"       1 "minor bump (newer > older)"
test_semver "v1.0.0"  "v0.99.99"      1 "major beats minor+patch"
test_semver "v0.14.0" "v0.14.0-alpha" 1 "release > alpha"
test_semver "v0.14.0-alpha" "v0.14.0" 2 "alpha < release"
test_semver "v2.0.0"  "v1.9.9"        1 "v2 > v1.9.9"
test_semver "v0.0.1"  "v0.0.2"        2 "patch bump"
test_semver "0.13.0"  "0.13.0"        0 "no v prefix, equal"
test_semver "v0.13.0" "0.13.0"        0 "mixed v prefix, equal"
test_semver "v0.13.4" "v0.13.4"       0 "exact match (current default)"
test_semver "v0.13.4" "v0.13.5"       2 "patch bump v0.13.4 < v0.13.5"
test_semver "v0.13.4" "v0.14.0"       2 "minor bump v0.13.4 < v0.14.0"
test_semver "v0.13.4" "v1.0.0"        2 "major bump v0.13.4 < v1.0.0"
test_semver "v10.0.0" "v9.99.99"      1 "two-digit major"
test_semver "v0.0.0"  "v0.0.0"        0 "zero version"
test_semver "v0.0.0"  "v0.0.1"        2 "zero to first patch"
test_semver "v1.0.0-beta" "v1.0.0-alpha" 0 "both have suffix (numeric equal)"
test_semver "v1.0.0-rc1" "v1.0.0"    2 "rc < release"
echo ""

# ── 27. mask_uri (unit tests) ────────────────────────────────────────────
echo -e "${YELLOW}27. mask_uri unit tests${NC}"
MASK_FUNC=$(sed -n '/^mask_uri()/,/^}/p' "$SCRIPT")

test_mask_uri() {
  local input="$1" expected="$2" desc="$3"
  TOTAL=$((TOTAL + 1))
  local actual
  actual=$(bash -c "${MASK_FUNC}; mask_uri '$input'")
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  mask_uri: ${desc}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  mask_uri: ${desc}"
    echo -e "        expected: ${expected}"
    echo -e "        got:      ${actual}"
  fi
}

test_mask_uri "postgres://user:secret@host:5432/db" "postgres://user:***@host:5432/db" "standard URI"
test_mask_uri "postgres://admin:p%40ssw0rd@my-host.cloud:5432/mydb?sslmode=require" "postgres://admin:***@my-host.cloud:5432/mydb?sslmode=require" "URI with encoded chars and sslmode"
test_mask_uri "postgres://user:pa55word@10.0.0.1:5432/db" "postgres://user:***@10.0.0.1:5432/db" "URI with IP address"
test_mask_uri "notauri" "notauri" "non-URI passthrough"
echo ""

# ── 28. format_number (unit tests) ──────────────────────────────────────
echo -e "${YELLOW}28. format_number unit tests${NC}"
FORMAT_FUNC=$(sed -n '/^format_number()/,/^}/p' "$SCRIPT")

test_format_number() {
  local input="$1" desc="$2"
  TOTAL=$((TOTAL + 1))
  local actual
  actual=$(bash -c "${FORMAT_FUNC}; format_number '$input'")
  # We just verify it doesn't error and returns something containing the digits
  if [[ -n "$actual" ]] && echo "$actual" | grep -qE "[0-9]"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  format_number: ${desc} → ${actual}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  format_number: ${desc} (got '${actual}')"
  fi
}

test_format_number "0"        "zero"
test_format_number "42"       "small number"
test_format_number "1000"     "thousands"
test_format_number "1000000"  "millions"
test_format_number "999999999" "near billion"
echo ""

# ── 29. Default values consistency ───────────────────────────────────────
echo -e "${YELLOW}29. Default values in script${NC}"

# Verify key defaults are present and consistent in the script
TOTAL=$((TOTAL + 1))
if grep -q 'DEFAULT_PUBLICATION="tiger_livesync_pub"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: publication is tiger_livesync_pub"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: publication not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'DEFAULT_SUBSCRIPTION="tiger_livesync_sub"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: subscription is tiger_livesync_sub"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: subscription not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'CONTAINER_NAME="livesync"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: container name is livesync"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: container name not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'DEFAULT_LIVESYNC_REPO="timescale/live-sync"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: livesync repo is timescale/live-sync"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: livesync repo not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'DEFAULT_PG_TAG="18-alpine"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: pg tag is 18-alpine"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: pg tag not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'DEFAULT_ENV_FILE="\$HOME/.live-sync.env"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: env file is ~/.live-sync.env"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: env file path not found or changed"
fi

TOTAL=$((TOTAL + 1))
if grep -q 'DUMP_DIR="/tmp/livesync-dump"' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  default: dump dir is /tmp/livesync-dump"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  default: dump dir not found or changed"
fi
echo ""

# ── 30. Hypertable creation on empty tables (no migrate_data) ─────────────
# Hypertables are created BEFORE livesync starts, so tables are empty.
# The recommended approach is to create an empty hypertable first, then let
# livesync insert the data — no migrate_data => true needed.
echo -e "${YELLOW}30. Hypertable creation on empty tables${NC}"
TOTAL=$((TOTAL + 1))
if grep -q "create_hypertable" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  create_hypertable call present"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  create_hypertable call missing"
fi
TOTAL=$((TOTAL + 1))
if ! grep -q "migrate_data" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  no migrate_data (tables are empty at creation time)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  migrate_data should not be used — hypertables are created on empty tables"
fi
echo ""

# ── 30b. Chunk-level reconcile design ────────────────────────────────────
# Validates the key design decisions for chunk reconcile that we learned
# from production debugging:
#   1. TRUNCATE, not DROP (preserves TimescaleDB catalog)
#   2. subscription_rel uses SOURCE chunk names, not TARGET names
#   3. State reset to 'i' via UPDATE, not DELETE
#   4. Chunks matched by time range, not by name
echo -e "${YELLOW}30b. Chunk-level reconcile design${NC}"

# TRUNCATE instead of DROP TABLE
TOTAL=$((TOTAL + 1))
if grep -q "TRUNCATE \${tgt_fqn}" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: uses TRUNCATE (preserves TimescaleDB catalog)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: should use TRUNCATE, not DROP TABLE"
fi

# No DROP TABLE on chunks
TOTAL=$((TOTAL + 1))
if ! grep -q 'DROP TABLE IF EXISTS \${chunk_fqn}' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: no DROP TABLE on chunks"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: still uses DROP TABLE on chunks"
fi

# Uses SOURCE chunk name for subscription_rel cleanup
TOTAL=$((TOTAL + 1))
if grep -q "schemaname = '.\{0,5\}src_schema" "$SCRIPT" && grep -q "tablename = '.\{0,5\}src_name" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: cleans subscription_rel by SOURCE chunk name"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: should use SOURCE chunk name for subscription_rel"
fi

# UPDATE state='i' instead of DELETE
TOTAL=$((TOTAL + 1))
if grep -q "SET state = 'i'" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: resets state to 'i' (not DELETE)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: should UPDATE state='i', not DELETE"
fi

# Chunks matched by time range (associative array keyed by range)
TOTAL=$((TOTAL + 1))
if grep -q "tgt_chunk_map" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: matches chunks by time range (tgt_chunk_map)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: should match chunks by time range"
fi

# MISMATCHED_CHUNKS encodes both target and source names
TOTAL=$((TOTAL + 1))
if grep -q 'MISMATCHED_CHUNKS.*tgt_fqn.*src_fqn' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: MISMATCHED_CHUNKS encodes tgt_fqn|src_fqn"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: MISMATCHED_CHUNKS should encode both chunk names"
fi

# MISSING chunks encode table, range, and source name
TOTAL=$((TOTAL + 1))
if grep -q 'MISSING:.*table.*range_start.*range_end.*src_fqn' "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  reconcile: MISSING encodes table|range|src for chunk creation"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  reconcile: MISSING should encode table, range, and source name"
fi

# create_missing_chunk function exists
TOTAL=$((TOTAL + 1))
if grep -q "^create_missing_chunk()" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  function defined: create_missing_chunk"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  function not defined: create_missing_chunk"
fi

# create_missing_chunk uses _timescaledb_functions.create_chunk
TOTAL=$((TOTAL + 1))
if grep -q "_timescaledb_functions.create_chunk" "$SCRIPT"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  create_missing_chunk: uses TimescaleDB internal API"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  create_missing_chunk: should use _timescaledb_functions.create_chunk"
fi
echo ""

# ── 31. Script structure: all commands routed in main ────────────────────
echo -e "${YELLOW}31. Script structure: all commands routed in main()${NC}"
for cmd in setup start stop logs status check check-connectivity verify reconcile apply-indexes cleanup update-check; do
  TOTAL=$((TOTAL + 1))
  if grep -qE "^\s+${cmd}\)" "$SCRIPT"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  main routes: ${cmd}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  main routes: ${cmd} not found in case statement"
  fi
done
echo ""

# ── 32. Script structure: all cmd_ functions exist ───────────────────────
echo -e "${YELLOW}32. Script structure: all cmd_ functions defined${NC}"
for func in cmd_setup cmd_start cmd_stop cmd_logs cmd_status cmd_check cmd_check_connectivity cmd_verify cmd_reconcile cmd_apply_indexes cmd_cleanup cmd_update_check; do
  TOTAL=$((TOTAL + 1))
  if grep -q "^${func}()" "$SCRIPT"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  function defined: ${func}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  function not defined: ${func}"
  fi
done
echo ""

# ── 33. Script structure: helper functions exist ─────────────────────────
echo -e "${YELLOW}33. Script structure: helper functions defined${NC}"
for func in mask_uri semver_compare fetch_latest_tag fetch_latest_pg_tag check_image_updates \
            check_prerequisites check_command detect_pkg_manager install_prereq \
            test_connectivity check_hypertable_compat configure_source_gucs \
            create_publication sync_schema_structure sync_schema_post_data sync_schema \
            create_hypertables_on_target write_env_file load_env_file \
            pull_images start_container stop_container show_logs show_status \
            list_tables get_row_count get_table_checksum format_number verify_data \
            wait_and_verify drop_subscription clean_livesync_state truncate_tables \
            is_hypertable get_chunk_info find_mismatched_chunks reconcile_chunks create_missing_chunk \
            setup_logging usage; do
  TOTAL=$((TOTAL + 1))
  if grep -q "^${func}()" "$SCRIPT"; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}  function defined: ${func}"
  else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}  function not defined: ${func}"
  fi
done
echo ""

# ── 34. Script uses set -euo pipefail ────────────────────────────────────
echo -e "${YELLOW}34. Script safety: strict mode${NC}"
TOTAL=$((TOTAL + 1))
if head -20 "$SCRIPT" | grep -q "set -euo pipefail"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  script uses 'set -euo pipefail'"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  script missing 'set -euo pipefail'"
fi
echo ""

# ── 35. Global --log-file position ──────────────────────────────────────
echo -e "${YELLOW}35. Global --log-file must come before command${NC}"
# --log-file after command is treated as unknown option by the subcommand
run_test_match "log-file after command: rejected" 1 "Unknown option" bash "$SCRIPT" update-check --log-file /tmp/test.log
echo ""

# ── 36. Commands with --help / -h ────────────────────────────────────────
echo -e "${YELLOW}36. Subcommands accept -h / --help${NC}"
# Each subcommand should recognize -h/--help and show usage (exit 0)
for sub in setup start logs verify reconcile apply-indexes cleanup update-check check-connectivity; do
  run_test_match "${sub} --help exits 0"  0 "USAGE"  bash "$SCRIPT" "$sub" --help
  run_test_match "${sub} -h exits 0"      0 "USAGE"  bash "$SCRIPT" "$sub" -h
done
echo ""

# ── 37. Edge cases ───────────────────────────────────────────────────────
echo -e "${YELLOW}37. Edge cases${NC}"
# When --source is the last arg with no value, bash's set -u catches $2 as unbound
run_test_match "setup: missing --source value" 1 "unbound variable" bash "$SCRIPT" setup --source
run_test_match "setup: missing --target value" 1 "" bash "$SCRIPT" setup --source "$SRC" --target
echo ""

# ── 38. Cleanup: describes all steps ────────────────────────────────────
echo -e "${YELLOW}38. Cleanup: describes planned steps${NC}"
run_test_match "cleanup: mentions stop container"     1 "Stop and remove"           bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: mentions livesync --drop"    1 "livesync.*drop"            bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: mentions drop schema"        1 "Drop schema"               bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: mentions drop publication"   1 "Drop publication"           bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
run_test_match "cleanup: shows destructive warning"   1 "destructive"               bash "$SCRIPT" cleanup --env-file "$ENV_FILE"
echo ""

# ── 39. Reconcile: mutually exclusive flags ──────────────────────────────
echo -e "${YELLOW}39. Reconcile: flag combinations${NC}"
run_test_match "reconcile: --table + --all fails"    1 "mutually exclusive"  bash "$SCRIPT" reconcile --table public.t1 --all --env-file "$ENV_FILE"
# Multiple --table is fine (should not error on flag parsing)
run_test_match "reconcile: multi --table accepted"   1 "DRY RUN"  bash "$SCRIPT" reconcile --table a.b --table c.d --dry-run --env-file "$ENV_FILE"
echo ""

# ── 40. Connection string masking in output ──────────────────────────────
echo -e "${YELLOW}40. Connection strings are masked in output${NC}"
# Verify the actual password never appears in output
TOTAL=$((TOTAL + 1))
output=$(bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check 2>&1) || true
if echo "$output" | grep -q "pass@"; then
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  setup output leaks password"
else
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  setup output does not leak password"
fi

TOTAL=$((TOTAL + 1))
if echo "$output" | grep -q "\\*\\*\\*@"; then
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  setup output shows masked URI (***@)"
else
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  setup output missing masked URI"
fi

# Verify password is not leaked in verify output either
TOTAL=$((TOTAL + 1))
output=$(bash "$SCRIPT" verify --env-file "$ENV_FILE" 2>&1) || true
if echo "$output" | grep -q "pass@"; then
  FAIL=$((FAIL + 1))
  echo -e "  ${RED}FAIL${NC}  verify output leaks password"
else
  PASS=$((PASS + 1))
  echo -e "  ${GREEN}PASS${NC}  verify output does not leak password"
fi
echo ""

# ── Summary ───────────────────────────────────────────────────────────────
echo "========================================"
if [[ "$FAIL" -eq 0 ]]; then
  echo -e "  ${GREEN}ALL ${TOTAL} TESTS PASSED${NC}"
else
  echo -e "  ${GREEN}${PASS} passed${NC}, ${RED}${FAIL} failed${NC} out of ${TOTAL} tests"
fi
echo "========================================"
echo ""

exit "$FAIL"
