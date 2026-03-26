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
  output=$("$@" 2>&1) && exit_code=0 || exit_code=$?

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
  output=$("$@" 2>&1) && exit_code=0 || exit_code=$?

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
echo ""

# ── 3. Unknown command / options ──────────────────────────────────────────
echo -e "${YELLOW}3. Unknown commands and options${NC}"
run_test_match "unknown command fails"       1 "Unknown command" bash "$SCRIPT" foobar
run_test_match "setup: unknown option fails" 1 "Unknown option"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s --bogus
echo ""

# ── 4. Setup: required parameter validation ──────────────────────────────
echo -e "${YELLOW}4. Setup: required parameter validation${NC}"
run_test_match "setup: missing all args"        1 "Missing required parameter: --source"  bash "$SCRIPT" setup
run_test_match "setup: missing --target"        1 "Missing required parameter: --target"  bash "$SCRIPT" setup --source "$SRC"
run_test_match "setup: missing --schema"        1 "Missing required parameter: --schema"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT"
run_test_match "setup: empty schema list"       1 "at least one"                          bash "$SCRIPT" setup --source "$SRC" --target "$TGT"
echo ""

# ── 5. Setup: parameter display ──────────────────────────────────────────
echo -e "${YELLOW}5. Setup: parameter display (dry-run, skip prereqs exit)${NC}"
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
echo ""

# ── 6. Setup: --dry-run ──────────────────────────────────────────────────
echo -e "${YELLOW}6. Setup: --dry-run flag${NC}"
run_test_match "dry-run: shows DRY RUN header"  1 "DRY RUN"                       bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "dry-run: shows mode line"       1 "dry-run.*no changes"            bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
echo ""

# ── 7. Setup: --skip flags ───────────────────────────────────────────────
echo -e "${YELLOW}7. Setup: --skip flags${NC}"
# Note: this test will fail at prerequisites if Docker daemon is not running,
# so we just verify the flag is accepted and the skip message appears when possible
run_test_match "skip-update-check accepted" 1 "SCHEMA" bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-update-check --dry-run
run_test_match "all skips accepted"         1 "SCHEMA"                             bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-guc-config --skip-publication --skip-schema-sync --skip-update-check
echo ""

# ── 8. Start: argument validation ────────────────────────────────────────
echo -e "${YELLOW}8. Start: argument validation${NC}"
run_test_match "start: missing env file"        1 "Environment file not found"  bash "$SCRIPT" start --env-file /tmp/nonexistent-$$.env
run_test_match "start: unknown option"          1 "Unknown option"              bash "$SCRIPT" start --bogus
echo ""

# ── 9. Stop ──────────────────────────────────────────────────────────────
echo -e "${YELLOW}9. Stop command${NC}"
run_test_match "stop: no container running"     0 "not running"  bash "$SCRIPT" stop
echo ""

# ── 10. Status ───────────────────────────────────────────────────────────
echo -e "${YELLOW}10. Status command${NC}"
run_test_match "status: no container running"   0 "not running"  bash "$SCRIPT" status
echo ""

# ── 11. Logs: argument validation ────────────────────────────────────────
echo -e "${YELLOW}11. Logs: argument validation${NC}"
run_test_match "logs: no container running"     1 "not running"   bash "$SCRIPT" logs
run_test_match "logs: --follow no container"    1 "not running"   bash "$SCRIPT" logs --follow
run_test_match "logs: --errors no container"    1 "not running"   bash "$SCRIPT" logs --errors
run_test_match "logs: -f -e no container"       1 "not running"   bash "$SCRIPT" logs -f -e
run_test_match "logs: unknown option"           1 "Unknown option" bash "$SCRIPT" logs --bogus
echo ""

# ── 12. Check ────────────────────────────────────────────────────────────
echo -e "${YELLOW}12. Check command (prerequisites)${NC}"
run_test_match "check: finds psql"          1 "psql found"      bash "$SCRIPT" check
run_test_match "check: finds pg_dump"       1 "pg_dump found"   bash "$SCRIPT" check
run_test_match "check: finds docker"        1 "docker found"    bash "$SCRIPT" check
echo ""

# ── 13. Check-connectivity ───────────────────────────────────────────────
echo -e "${YELLOW}13. Check-connectivity command${NC}"
run_test_match "check-connectivity: missing env"    1 "Environment file not found"  bash "$SCRIPT" check-connectivity --env-file /tmp/nonexistent-$$.env
run_test_match "check-connectivity: unknown option" 1 "Unknown option"              bash "$SCRIPT" check-connectivity --bogus
echo ""

# ── 14. Verify ───────────────────────────────────────────────────────────
echo -e "${YELLOW}14. Verify command${NC}"
run_test_match "verify: missing env file"       1 "Environment file not found"  bash "$SCRIPT" verify --env-file /tmp/nonexistent-$$.env
run_test_match "verify: unknown option"         1 "Unknown option"              bash "$SCRIPT" verify --bogus
echo ""

# ── 15. Update-check ─────────────────────────────────────────────────────
echo -e "${YELLOW}15. Update-check command${NC}"
run_test_match "update-check: queries Docker Hub" 0 "image"          bash "$SCRIPT" update-check
run_test_match "update-check: unknown option"     1 "Unknown option" bash "$SCRIPT" update-check --bogus
echo ""

# ── 16. Global --log-file ────────────────────────────────────────────────
echo -e "${YELLOW}16. Global --log-file option${NC}"
rm -f "$LOG_FILE"
run_test_match "log-file: creates log"          0 "Logging to" bash "$SCRIPT" --log-file "$LOG_FILE" update-check
if [[ -f "$LOG_FILE" ]]; then
  run_test_match "log-file: Apache timestamps"  0 'Mar/20'  grep 'Mar/20' "$LOG_FILE"
  # Verify no ANSI escape codes in log file (use sed to detect, not grep -P which is unavailable on macOS)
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
else
  TOTAL=$((TOTAL + 3))
  FAIL=$((FAIL + 3))
  echo -e "  ${RED}FAIL${NC}  log-file: file was not created"
fi
echo ""

# ── 17. .env file round-trip ─────────────────────────────────────────────
echo -e "${YELLOW}17. .env file round-trip${NC}"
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
echo ""

# ── 18. semver_compare (unit tests) ──────────────────────────────────────
echo -e "${YELLOW}18. semver_compare unit tests${NC}"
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
echo ""

# ── 19. Reconcile command ─────────────────────────────────────────────────
echo -e "${YELLOW}19. Reconcile command${NC}"
run_test_match "reconcile: help shows reconcile"   0 "reconcile"       bash "$SCRIPT" --help
run_test_match "reconcile: unknown option"         1 "Unknown option"  bash "$SCRIPT" reconcile --bogus
run_test_match "reconcile: --table and --all"      1 "mutually exclusive" bash "$SCRIPT" reconcile --table public.t1 --all --env-file "$ENV_FILE"
run_test_match "reconcile: missing env file"       1 "Environment file not found" bash "$SCRIPT" reconcile --env-file /tmp/nonexistent-$$.env
run_test_match "reconcile: dry-run banner"         1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --dry-run --env-file "$ENV_FILE"
run_test_match "reconcile: --full-table accepted"  1 "DRY RUN"        bash "$SCRIPT" reconcile --table public.t1 --full-table --dry-run --env-file "$ENV_FILE"
echo ""

# ── 20. New flags and commands ──────────────────────────────────────────────
echo -e "${YELLOW}20. New flags and commands${NC}"
run_test_match "skip-dump-restore accepted"        1 "SCHEMA"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-dump-restore --skip-update-check
run_test_match "defer-indexes accepted"            1 "SCHEMA"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --defer-indexes --skip-update-check
run_test_match "skip-hypertable-creation accepted" 1 "SCHEMA"  bash "$SCRIPT" setup --source "$SRC" --target "$TGT" --schema s1 --skip-hypertable-creation --skip-update-check
run_test_match "help shows apply-indexes"          0 "apply-indexes"  bash "$SCRIPT" --help
run_test_match "help shows defer-indexes"          0 "defer-indexes"  bash "$SCRIPT" --help
run_test_match "help shows full-table"             0 "full-table"     bash "$SCRIPT" --help
run_test_match "help shows skip-dump-restore"      0 "skip-dump-restore" bash "$SCRIPT" --help
run_test_match "apply-indexes: missing env"        1 "Environment file not found" bash "$SCRIPT" apply-indexes --env-file /tmp/nonexistent-$$.env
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
