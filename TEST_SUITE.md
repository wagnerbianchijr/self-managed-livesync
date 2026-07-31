# Python Livesync - Comprehensive Test Suite

## Overview

This document describes the complete test suite for validating the Python port of livesync against your real databases:
- **SOURCE:** postgres://postgres:123@130.131.194.46:5432/fleet_service
- **TARGET:** postgres://tsdbadmin:...@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb

## Test Files

### 1. **livesync_test_scenarios.sh** (10 scenarios, ~20 min)

Complete workflow testing under different configurations:

| Scenario | Purpose | Tests |
|----------|---------|-------|
| 1 | Fresh setup, single schema | setup, verify, status |
| 2 | Deferred indexes | setup + apply-indexes |
| 3 | Dry-run validation | setup --dry-run (no changes) |
| 4 | Skip GUC config | setup --skip-guc-config |
| 5 | Checksum verification | verify --checksum |
| 6 | Reconciliation planning | reconcile --dry-run --all |
| 7 | Publication refresh | refresh-publication |
| 8 | Image update check | update-check |
| 9 | Container management | status, logs, stop, start |
| 10 | Complete workflow | All 14 commands in sequence |

**Run all 10 scenarios:**
```bash
cd /root/livesync-repo
chmod +x livesync_test_scenarios.sh
./livesync_test_scenarios.sh
```

**Expected output:**
- ✅ 10 scenarios completed
- 🎉 All tests passed (100% success rate)
- ~20 minutes execution time

---

### 2. **livesync_stress_test.sh** (5 stress tests, ~15 min)

Performance, concurrency, and resilience testing:

| Test | Purpose | Validates |
|------|---------|-----------|
| 1 | Multiple schemas in parallel | Concurrent operations, isolation |
| 2 | Large data volumes | Sync with 100K+ rows efficiently |
| 3 | Rapid reconciliation cycles | Command repeatability, state management |
| 4 | Container restart resilience | Data integrity after stop/start cycles |
| 5 | Error handling & recovery | Graceful failure, input validation |

**Run stress tests:**
```bash
cd /root/livesync-repo
chmod +x livesync_stress_test.sh
./livesync_stress_test.sh
```

**Expected output:**
- ✅ 5 stress tests completed
- 🎉 All stress tests passed
- ~15 minutes execution time

---

## Pre-Testing Checklist

Before running tests, ensure:

- [ ] Python 3.8+ installed: `python3 --version`
- [ ] Virtual environment activated: `source venv/bin/activate`
- [ ] Dependencies installed: `pip install -r requirements.txt`
- [ ] Network connectivity verified:
  ```bash
  psql "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" -c "SELECT version();"
  psql "postgres://tsdbadmin:***@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require" -c "SELECT version();"
  ```
- [ ] TARGET database cleaned (remove any existing test schemas)
- [ ] Docker available: `docker ps` (for container tests)

---

## Manual Test - Pre-Testing (Single Command)

Quick validation before running full suite:

```bash
cd /root/livesync-repo
source venv/bin/activate

# Test 1: Connectivity
python3 livesync_py/main.py check-connectivity \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"

# Expected: ✅ Both databases reachable
```

---

## Full Test Execution Plan

### Phase 1: Individual Command Verification (5 min)
```bash
# Check each command's basic functionality
python3 livesync_py/main.py check --help
python3 livesync_py/main.py setup --help
python3 livesync_py/main.py reconcile --help
python3 livesync_py/main.py apply-indexes --help
python3 livesync_py/main.py cutover --help
python3 livesync_py/main.py refresh-publication --help
python3 livesync_py/main.py update-check --help
```

### Phase 2: 10-Scenario Test Suite (20 min)
```bash
./livesync_test_scenarios.sh
```

### Phase 3: Stress & Performance Tests (15 min)
```bash
./livesync_stress_test.sh
```

### Phase 4: Real-Data End-to-End (Variable)
```bash
# One final test with actual production-like setup
python3 livesync_py/main.py setup \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require" \
  --schema bianchi \
  --yes

# Monitor sync
while true; do
  python3 livesync_py/main.py status
  sleep 30
done

# Verify when done
python3 livesync_py/main.py verify \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require" \
  --schema bianchi \
  --checksum
```

**Total time: ~50 minutes + monitoring**

---

## Expected Results

### Scenario Tests (livesync_test_scenarios.sh)
```
════════════════════════════════════════════════════════
TEST SUMMARY
════════════════════════════════════════════════════════

Passed: 20+
Failed: 0
Success Rate: 100%

🎉 ALL TESTS PASSED! Python version is production-ready!
```

### Stress Tests (livesync_stress_test.sh)
```
Summary:
  - Multiple concurrent schemas: ✅
  - Large data volumes: ✅
  - Rapid reconciliation: ✅
  - Container resilience: ✅
  - Error recovery: ✅

🎉 ALL STRESS TESTS COMPLETED!
```

---

## Troubleshooting

### If a test fails:

1. **Check logs:** `python3 livesync_py/main.py logs --follow=false`
2. **Verify connectivity:** `psql <connstr> -c "SELECT 1;"`
3. **Check Docker:** `docker ps` (container running?)
4. **Clean up:** `python3 livesync_py/main.py cleanup --keep-source-schema --yes`
5. **Run single command:** `python3 livesync_py/main.py <command> --help`

### Common Issues:

| Issue | Solution |
|-------|----------|
| `ModuleNotFoundError: No module named 'psycopg2'` | `pip install -r requirements.txt` |
| `Connection timeout` | Check network/firewall, verify IP addresses |
| `Docker container not running` | `docker run ...` or restart Docker daemon |
| `Schema already exists` | Drop it: `psql $TARGET -c "DROP SCHEMA IF EXISTS <schema> CASCADE;"` |
| `GUC configuration failed` | Use `--skip-guc-config` or configure manually on SOURCE |

---

## What Gets Tested

### Commands (14 total)
- ✅ check (prerequisites)
- ✅ check-connectivity (database reachability)
- ✅ setup (full workflow: GUC → publication → schema → hypertables → container)
- ✅ start (container startup)
- ✅ stop (container shutdown)
- ✅ status (show container status)
- ✅ logs (view container logs)
- ✅ verify (row count + optional checksum)
- ✅ reconcile (detect & fix mismatches)
- ✅ apply-indexes (deferred DDL)
- ✅ cutover (lag wait + sequence reset)
- ✅ refresh-publication (pick up ALTER PUBLICATION changes)
- ✅ update-check (Docker Hub API)
- ✅ cleanup (remove container, schemas, publication)

### Features
- ✅ Single & multiple schema sync
- ✅ Deferred index application
- ✅ Dry-run validation (no changes)
- ✅ Skip flags (--skip-guc-config, --skip-publication, etc.)
- ✅ Checksum-based verification
- ✅ Chunk-level reconciliation
- ✅ Container lifecycle management
- ✅ Error handling & recovery
- ✅ Large data volume handling
- ✅ Concurrent operations

---

## Success Criteria

✅ **Python version is production-ready when:**
1. All 10 scenarios pass (100% success rate)
2. All 5 stress tests pass
3. Real data end-to-end completes without errors
4. Sync latency < 5 seconds (on typical workloads)
5. Data integrity verified (row counts + checksums match)
6. Container restart doesn't break replication
7. Error messages are clear and actionable

---

## Next Steps (If All Tests Pass)

1. **Deploy to production:** Use `setup` to configure real replication
2. **Monitor performance:** Watch logs and verify consistency periodically
3. **Plan cutover:** Use `cutover` command when ready to switch traffic
4. **Archive bash version:** Keep as backup, but Python is primary

---

## Contact & Support

For issues or questions:
- Check logs: `python3 livesync_py/main.py logs`
- Review error output carefully
- Verify database connectivity manually
- Check Docker container status: `docker ps`

**Test scripts created by:** Python livesync port (commit 61f562d)
**Last updated:** 2026-07-31
