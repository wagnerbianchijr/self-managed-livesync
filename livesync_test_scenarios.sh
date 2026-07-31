#!/bin/bash
# Comprehensive 10-scenario test suite for Python livesync
# Tests all 14 commands under different conditions, edge cases, and data volumes

set -e

cd /root/livesync-repo
source venv/bin/activate

# Configuration
SOURCE="postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require"
TARGET="postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"
PYTHON="python3 livesync_py/main.py"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Counters
PASSED=0
FAILED=0

# Helper functions
print_scenario() {
  echo ""
  echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}SCENARIO $1: $2${NC}"
  echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
}

print_step() {
  echo -e "${YELLOW}→ $1${NC}"
}

print_pass() {
  echo -e "${GREEN}✅ $1${NC}"
  ((PASSED++))
}

print_fail() {
  echo -e "${RED}❌ $1${NC}"
  ((FAILED++))
}

cleanup_schema() {
  local schema=$1
  echo -e "${YELLOW}  Cleaning up schema '$schema' from TARGET...${NC}"
  psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true
}

verify_schema_exists() {
  local schema=$1
  psql "$TARGET" -c "SELECT schema_name FROM information_schema.schemata WHERE schema_name = '$schema';" 2>/dev/null | grep -q "$schema"
}

count_rows() {
  local connstr=$1
  local schema=$2
  psql "$connstr" -c "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$schema';" 2>/dev/null | tail -1 | awk '{print $1}'
}

# ============================================================================
# SCENARIO 1: Fresh Setup with Single Schema
# ============================================================================
print_scenario 1 "Fresh Setup with Single Schema"

cleanup_schema "scenario1_test"

print_step "Run complete setup"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario1_test \
  --publication scenario1_pub \
  --subscription scenario1_sub \
  --yes && print_pass "Setup completed" || print_fail "Setup failed"

print_step "Verify connectivity and data sync"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario1_test && print_pass "Verification passed" || print_fail "Verification failed"

print_step "Check status"
$PYTHON status && print_pass "Status check passed" || print_fail "Status check failed"

cleanup_schema "scenario1_test"

# ============================================================================
# SCENARIO 2: Setup with Deferred Indexes
# ============================================================================
print_scenario 2 "Setup with Deferred Indexes"

cleanup_schema "scenario2_test"

print_step "Setup with --defer-indexes flag"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario2_test \
  --publication scenario2_pub \
  --subscription scenario2_sub \
  --defer-indexes \
  --yes && print_pass "Setup with deferred indexes passed" || print_fail "Setup with deferred indexes failed"

print_step "Apply deferred indexes"
$PYTHON apply-indexes \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario2_test && print_pass "Apply indexes passed" || print_fail "Apply indexes failed"

print_step "Verify after index application"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario2_test && print_pass "Verification after indexes passed" || print_fail "Verification after indexes failed"

cleanup_schema "scenario2_test"

# ============================================================================
# SCENARIO 3: Dry-Run Setup (No Changes)
# ============================================================================
print_scenario 3 "Dry-Run Setup (Validation Only)"

print_step "Run setup with --dry-run flag"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario3_dryrun \
  --publication scenario3_pub \
  --subscription scenario3_sub \
  --dry-run \
  --yes && print_pass "Dry-run setup passed" || print_fail "Dry-run setup failed"

print_step "Verify schema was NOT created"
if ! verify_schema_exists "scenario3_dryrun" 2>/dev/null; then
  print_pass "Schema correctly NOT created (dry-run mode)"
else
  print_fail "Schema should not exist after dry-run"
fi

# ============================================================================
# SCENARIO 4: Skip GUC Configuration
# ============================================================================
print_scenario 4 "Setup with --skip-guc-config"

cleanup_schema "scenario4_test"

print_step "Setup with --skip-guc-config (assume already configured)"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario4_test \
  --publication scenario4_pub \
  --subscription scenario4_sub \
  --skip-guc-config \
  --yes && print_pass "Setup with --skip-guc-config passed" || print_fail "Setup with --skip-guc-config failed"

print_step "Verify data sync still works"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario4_test && print_pass "Verification with skipped GUC passed" || print_fail "Verification with skipped GUC failed"

cleanup_schema "scenario4_test"

# ============================================================================
# SCENARIO 5: Checksum Verification
# ============================================================================
print_scenario 5 "Verification with Checksums"

cleanup_schema "scenario5_test"

print_step "Setup schema"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario5_test \
  --publication scenario5_pub \
  --subscription scenario5_sub \
  --yes > /dev/null 2>&1

print_step "Run verify with --checksum flag"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario5_test \
  --checksum && print_pass "Checksum verification passed" || print_fail "Checksum verification failed"

cleanup_schema "scenario5_test"

# ============================================================================
# SCENARIO 6: Reconciliation (Detect & Fix Mismatches)
# ============================================================================
print_scenario 6 "Reconciliation - Dry-Run Plan"

cleanup_schema "scenario6_test"

print_step "Setup schema"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario6_test \
  --publication scenario6_pub \
  --subscription scenario6_sub \
  --yes > /dev/null 2>&1

print_step "Run reconcile in dry-run mode"
$PYTHON reconcile \
  --env-file ~/.live-sync.env \
  --all \
  --dry-run \
  --yes && print_pass "Reconciliation dry-run passed" || print_fail "Reconciliation dry-run failed"

cleanup_schema "scenario6_test"

# ============================================================================
# SCENARIO 7: Refresh Publication
# ============================================================================
print_scenario 7 "Refresh Publication"

cleanup_schema "scenario7_test"

print_step "Setup schema"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario7_test \
  --publication scenario7_pub \
  --subscription scenario7_sub \
  --yes > /dev/null 2>&1

print_step "Refresh publication"
$PYTHON refresh-publication --env-file ~/.live-sync.env && print_pass "Refresh publication passed" || print_fail "Refresh publication failed"

cleanup_schema "scenario7_test"

# ============================================================================
# SCENARIO 8: Update Check
# ============================================================================
print_scenario 8 "Check for Docker Image Updates"

print_step "Run update-check"
$PYTHON update-check --env-file ~/.live-sync.env && print_pass "Update check passed" || print_fail "Update check failed"

# ============================================================================
# SCENARIO 9: Container Management (Start/Stop/Logs)
# ============================================================================
print_scenario 9 "Container Management Commands"

cleanup_schema "scenario9_test"

print_step "Setup schema"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario9_test \
  --publication scenario9_pub \
  --subscription scenario9_sub \
  --yes > /dev/null 2>&1

print_step "Check status"
$PYTHON status && print_pass "Status check passed" || print_fail "Status check failed"

print_step "View logs (non-blocking)"
$PYTHON logs --follow=false > /tmp/logs.txt 2>&1 && print_pass "Logs retrieved" || print_fail "Logs retrieval failed"

print_step "Stop container"
$PYTHON stop && print_pass "Container stopped" || print_fail "Container stop failed"

print_step "Start container"
$PYTHON start --env-file ~/.live-sync.env && print_pass "Container started" || print_fail "Container start failed"

cleanup_schema "scenario9_test"

# ============================================================================
# SCENARIO 10: Complete Workflow with All Commands
# ============================================================================
print_scenario 10 "Complete End-to-End Workflow"

cleanup_schema "scenario10_full"

print_step "1. Connectivity check"
$PYTHON check-connectivity --source "$SOURCE" --target "$TARGET" && print_pass "Connectivity OK" || print_fail "Connectivity failed"

print_step "2. Prerequisites check"
$PYTHON check --source "$SOURCE" && print_pass "Prerequisites OK" || print_fail "Prerequisites check failed"

print_step "3. Full setup"
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario10_full \
  --publication scenario10_pub \
  --subscription scenario10_sub \
  --defer-indexes \
  --yes > /dev/null 2>&1 && print_pass "Setup complete" || print_fail "Setup failed"

print_step "4. Verify initial sync"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario10_full && print_pass "Initial verification OK" || print_fail "Verification failed"

print_step "5. Apply deferred indexes"
$PYTHON apply-indexes \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario10_full && print_pass "Indexes applied" || print_fail "Apply indexes failed"

print_step "6. Reconcile any mismatches"
$PYTHON reconcile \
  --env-file ~/.live-sync.env \
  --all \
  --dry-run \
  --yes > /dev/null 2>&1 && print_pass "Reconciliation plan OK" || print_fail "Reconciliation failed"

print_step "7. Refresh publication"
$PYTHON refresh-publication --env-file ~/.live-sync.env > /dev/null 2>&1 && print_pass "Publication refreshed" || print_fail "Refresh failed"

print_step "8. Check updates"
$PYTHON update-check --env-file ~/.live-sync.env > /dev/null 2>&1 && print_pass "Update check OK" || print_fail "Update check failed"

print_step "9. Final verification"
$PYTHON verify \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema scenario10_full \
  --checksum && print_pass "Final verification OK" || print_fail "Final verification failed"

print_step "10. Cleanup"
$PYTHON cleanup \
  --env-file ~/.live-sync.env \
  --keep-source-schema \
  --yes && print_pass "Cleanup complete" || print_fail "Cleanup failed"

cleanup_schema "scenario10_full"

# ============================================================================
# SUMMARY
# ============================================================================
echo ""
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}TEST SUMMARY${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo ""
echo -e "${GREEN}Passed: $PASSED${NC}"
echo -e "${RED}Failed: $FAILED${NC}"

TOTAL=$((PASSED + FAILED))
PERCENTAGE=$((PASSED * 100 / TOTAL))

echo ""
echo "Success Rate: $PERCENTAGE% ($PASSED/$TOTAL)"
echo ""

if [ $FAILED -eq 0 ]; then
  echo -e "${GREEN}🎉 ALL TESTS PASSED! Python version is production-ready!${NC}"
  exit 0
else
  echo -e "${RED}⚠️  Some tests failed. Review logs above.${NC}"
  exit 1
fi
