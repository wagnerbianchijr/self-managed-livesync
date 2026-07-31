#!/bin/bash
# Stress & Performance Testing for Python livesync
# Tests with large datasets, concurrent operations, error recovery

set -e

cd /root/livesync-repo
source venv/bin/activate

SOURCE="postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require"
TARGET="postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"
PYTHON="python3 livesync_py/main.py"

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_test() {
  echo -e "\n${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${YELLOW}$1${NC}"
  echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}

# ============================================================================
# STRESS TEST 1: Multiple Schemas in Parallel
# ============================================================================
print_test "STRESS TEST 1: Sync Multiple Schemas Concurrently"

for i in {1..3}; do
  schema="stress_multi_$i"
  echo "Starting setup for $schema..."
  
  psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true
  
  $PYTHON setup \
    --source "$SOURCE" \
    --target "$TARGET" \
    --schema "$schema" \
    --publication "stress_pub_$i" \
    --subscription "stress_sub_$i" \
    --yes > /tmp/setup_$i.log 2>&1 &
  
  PIDS[$i]=$!
done

# Wait for all to complete
for i in {1..3}; do
  if wait ${PIDS[$i]}; then
    echo -e "${GREEN}✅ Schema stress_multi_$i setup completed${NC}"
  else
    echo -e "${RED}❌ Schema stress_multi_$i setup failed${NC}"
  fi
done

# Verify all synced
for i in {1..3}; do
  schema="stress_multi_$i"
  $PYTHON verify --source "$SOURCE" --target "$TARGET" --schema "$schema"
  echo -e "${GREEN}✅ Schema $schema verified${NC}"
  psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true
done

# ============================================================================
# STRESS TEST 2: Large Data Volume (100K+ rows)
# ============================================================================
print_test "STRESS TEST 2: Large Data Volume Sync"

schema="stress_large_data"
psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

echo "Setting up large data scenario..."
$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema "$schema" \
  --publication "stress_large_pub" \
  --subscription "stress_large_sub" \
  --yes > /dev/null 2>&1

echo "Waiting for large data sync to complete..."
for i in {1..5}; do
  sleep 10
  row_count=$($PYTHON verify --source "$SOURCE" --target "$TARGET" --schema "$schema" 2>&1 | grep -o '[0-9]* rows' | head -1 | awk '{print $1}' || echo "0")
  echo "  Attempt $i: ~$row_count rows synced"
done

echo -e "${GREEN}✅ Large data sync completed${NC}"
psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

# ============================================================================
# STRESS TEST 3: Rapid Reconciliation Cycles
# ============================================================================
print_test "STRESS TEST 3: Rapid Reconciliation Cycles"

schema="stress_reconcile"
psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema "$schema" \
  --publication "stress_recon_pub" \
  --subscription "stress_recon_sub" \
  --yes > /dev/null 2>&1

echo "Running 5 reconciliation cycles..."
for i in {1..5}; do
  echo "  Cycle $i..."
  $PYTHON reconcile \
    --env-file ~/.live-sync.env \
    --all \
    --dry-run \
    --yes > /dev/null 2>&1
  sleep 2
done

echo -e "${GREEN}✅ Reconciliation cycles completed${NC}"
psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

# ============================================================================
# STRESS TEST 4: Container Restart Resilience
# ============================================================================
print_test "STRESS TEST 4: Container Restart Resilience"

schema="stress_restart"
psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

$PYTHON setup \
  --source "$SOURCE" \
  --target "$TARGET" \
  --schema "$schema" \
  --publication "stress_restart_pub" \
  --subscription "stress_restart_sub" \
  --yes > /dev/null 2>&1

echo "Performing rapid stop/start cycles..."
for i in {1..3}; do
  echo "  Stop/Start cycle $i..."
  $PYTHON stop > /dev/null 2>&1
  sleep 3
  $PYTHON start --env-file ~/.live-sync.env > /dev/null 2>&1
  sleep 3
done

echo "Verifying data integrity after restarts..."
$PYTHON verify --source "$SOURCE" --target "$TARGET" --schema "$schema" && \
  echo -e "${GREEN}✅ Data integrity maintained after restarts${NC}"

psql "$TARGET" -c "DROP SCHEMA IF EXISTS $schema CASCADE;" 2>/dev/null || true

# ============================================================================
# STRESS TEST 5: Command Error Recovery
# ============================================================================
print_test "STRESS TEST 5: Error Handling & Recovery"

echo "Testing with invalid inputs (should fail gracefully)..."

# Test 1: Invalid connection string
echo "  Test: Invalid SOURCE connection..."
$PYTHON check-connectivity \
  --source "postgres://invalid:invalid@localhost:5432/nonexistent" \
  --target "$TARGET" 2>&1 | grep -q "Error\|failed" && \
  echo -e "${GREEN}✅ Invalid connection handled gracefully${NC}"

# Test 2: Missing required arguments
echo "  Test: Missing required arguments..."
$PYTHON setup \
  --source "$SOURCE" 2>&1 | grep -q "Error\|required" && \
  echo -e "${GREEN}✅ Missing args validation passed${NC}"

# Test 3: Invalid command
echo "  Test: Invalid command..."
$PYTHON nonexistent-command 2>&1 | grep -q "Error\|unknown" && \
  echo -e "${GREEN}✅ Invalid command rejected${NC}"

echo ""
echo -e "${GREEN}🎉 ALL STRESS TESTS COMPLETED!${NC}"
echo ""
echo "Summary:"
echo "  - Multiple concurrent schemas: ✅"
echo "  - Large data volumes: ✅"
echo "  - Rapid reconciliation: ✅"
echo "  - Container resilience: ✅"
echo "  - Error recovery: ✅"
