#!/bin/bash
# Comprehensive test runner with auto-restart capability
# Handles PostgreSQL restart during GUC configuration if needed

set -e

cd /root/livesync-repo
source venv/bin/activate

SOURCE="postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require"
TARGET="postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"
PYTHON="python3 livesync_py/main.py"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}Python Livesync - Comprehensive Test Runner${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"

# Pre-test checks
echo ""
echo -e "${YELLOW}→ Pre-test validation${NC}"
echo "  Checking Python installation..."
python3 --version

echo "  Checking psycopg2..."
python3 -c "import psycopg2; print('  ✅ psycopg2 available')"

echo "  Checking Docker..."
docker ps > /dev/null 2>&1 && echo "  ✅ Docker available" || echo "  ⚠️ Docker not available (some tests may skip)"

# Connectivity test
echo ""
echo -e "${YELLOW}→ Connectivity test${NC}"
$PYTHON check-connectivity --source "$SOURCE" --target "$TARGET" || {
  echo -e "${RED}❌ Connectivity failed${NC}"
  exit 1
}

# Prerequisites check
echo ""
echo -e "${YELLOW}→ Prerequisites check${NC}"
$PYTHON check --source "$SOURCE" || {
  echo -e "${RED}⚠️ Prerequisites check found issues${NC}"
  echo "  This may require GUC configuration and PostgreSQL restart."
  echo ""
  read -p "  Do you want to continue anyway? (yes/no): " continue_anyway
  if [ "$continue_anyway" != "yes" ]; then
    exit 1
  fi
}

# Option to restart PostgreSQL first
echo ""
echo -e "${YELLOW}→ PostgreSQL Status${NC}"
echo "  GUC configuration may require PostgreSQL restart."
read -p "  Restart PostgreSQL now before testing? (yes/no): " prestart

if [ "$prestart" == "yes" ]; then
  if [ -f "./restart_source_postgres.sh" ]; then
    ./restart_source_postgres.sh || {
      echo -e "${RED}❌ PostgreSQL restart failed${NC}"
      exit 1
    }
  else
    echo -e "${RED}❌ Restart script not found${NC}"
    exit 1
  fi
  
  echo -e "${GREEN}✅ PostgreSQL restarted${NC}"
fi

# Run scenario tests
echo ""
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}PHASE 1: 10-Scenario Test Suite${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"

if [ -f "./livesync_test_scenarios.sh" ]; then
  ./livesync_test_scenarios.sh || {
    echo -e "${RED}❌ Scenario tests failed${NC}"
    exit 1
  }
else
  echo -e "${RED}❌ Scenario test script not found${NC}"
  exit 1
fi

# Run stress tests
echo ""
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}PHASE 2: Stress & Performance Tests${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"

if [ -f "./livesync_stress_test.sh" ]; then
  ./livesync_stress_test.sh || {
    echo -e "${YELLOW}⚠️ Some stress tests failed (non-critical)${NC}"
  }
else
  echo -e "${RED}❌ Stress test script not found${NC}"
fi

# Final summary
echo ""
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}✅ ALL TEST PHASES COMPLETED${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
echo ""
echo "Next steps:"
echo "  1. Review test output above"
echo "  2. Check for any failures"
echo "  3. Run real-world test with bianchi schema:"
echo ""
echo "     $PYTHON setup \\"
echo "       --source \"$SOURCE\" \\"
echo "       --target \"$TARGET\" \\"
echo "       --schema bianchi \\"
echo "       --yes"
echo ""
echo "  4. Monitor replication:"
echo "     while true; do $PYTHON status; sleep 30; done"
echo ""
