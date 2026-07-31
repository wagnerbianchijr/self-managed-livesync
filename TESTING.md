# End-to-End Testing Guide: Python Livesync

This guide walks through testing the Python livesync implementation against real databases.

## Prerequisites

- SSH access to Azure VM: `130.131.194.46`
- SOURCE database: `postgres://postgres:123@130.131.194.46:5432/fleet_service`
- TARGET database: `postgres://tsdbadmin:***@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb`
- Schema to sync: `bianchi`

## Setup

### 1. SSH into Azure VM

```bash
ssh -i ~/.ssh/azure_tiger_data azureadmin@130.131.194.46
```

### 2. Clone the Repository

```bash
cd /tmp
git clone https://github.com/wagnerbianchijr/self-managed-livesync.git
cd self-managed-livesync
```

### 3. Install Python Dependencies

```bash
# Create virtual environment
python3 -m venv venv
source venv/bin/activate

# Install dependencies
pip install -r requirements.txt
```

### 4. Verify Installation

```bash
# Test that main.py is executable
python3 livesync_py/main.py --help

# Expected output:
# usage: livesync [-h] [--log-file LOG_FILE] {check,check-connectivity,...}
```

---

## Test 1: Connectivity Check

Validate that both SOURCE and TARGET databases are reachable.

```bash
python3 livesync_py/main.py check-connectivity \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require"
```

**Expected output:**
```
[timestamp] SOURCE connectivity: OK (PostgreSQL X.Y.Z)
[timestamp] TARGET connectivity: OK (PostgreSQL X.Y.Z)
✅ Both databases reachable
```

**Troubleshooting:**
- If SOURCE fails: check network routing from Azure VM to SOURCE
- If TARGET fails: check Tiger Cloud firewall rules allow your Azure VM IP
- If "sslmode=require" fails: try "sslmode=prefer"

---

## Test 2: Setup (Dry-Run)

Validate the full setup workflow without making changes.

```bash
python3 livesync_py/main.py setup \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require" \
  --schema bianchi \
  --dry-run \
  --yes
```

**Expected output:**
```
========== Live-Sync Setup ==========
SOURCE:        postgres://postgres:***@130.131.194.46:5432/fleet_service
TARGET:        postgres://tsdbadmin:***@h3bmabyk97.tgqtelaqv0...
SCHEMA(S):     bianchi
MODE:          dry-run (no changes will be made)

[Step 1] Testing connectivity...
[Step 2] Writing environment file...
[dry-run] Would write env file to .env.livesync
[Step 3] Pulling Docker images...
[Step 4] Configuring SOURCE GUCs...
[dry-run] Would configure wal_level=logical...
...
========== Setup Complete ==========
```

**Notes:**
- This validates the workflow without modifying databases
- Docker pull will be attempted (Docker may not be available on Azure VM)
- No GUCs are changed, no publication created

---

## Test 3: Check Prerequisites

Validate GUC settings on SOURCE database.

```bash
python3 livesync_py/main.py check \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require"
```

**Expected output:**
```
[timestamp] Checking prerequisites on SOURCE...
[timestamp] ✅ wal_level = logical
[timestamp] ✅ max_wal_senders = 30
[timestamp] ✅ max_replication_slots = 30
[timestamp] ⚠️  PostgreSQL version: 13.5 (OK, >= 13.5)
```

**If GUCs fail:**
- These are SOURCE-side configuration requirements
- May require database restart: `sudo systemctl restart postgresql`
- Check `/etc/postgresql/13/main/postgresql.conf` for current settings

---

## Test 4: Data Verification (After Real Setup)

Once you've run the full setup (not dry-run), verify data consistency.

```bash
python3 livesync_py/main.py verify \
  --source "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" \
  --target "postgres://tsdbadmin:tyslbueencaxy7tp@h3bmabyk97.tgqtelaqv0.db.az.tigerdata.com:31836/tsdb?sslmode=require" \
  --schema bianchi
```

**Expected output:**
```
[timestamp] Verifying data between SOURCE and TARGET...
[timestamp] bianchi.table1: 10,000 rows (SOURCE) vs 10,000 rows (TARGET) ✅
[timestamp] bianchi.table2: 25,500 rows (SOURCE) vs 25,500 rows (TARGET) ✅
[timestamp] All tables verified ✅
```

---

## Test 5: Full Automated Test Script

Run all tests in sequence:

```bash
python3 test_livesync_real_databases.py
```

This script will:
1. ✅ Test connectivity
2. ✅ Validate setup workflow (dry-run)
3. ✅ Test data verification
4. ✅ Verify cleanup command exists

---

## Troubleshooting

### Import Errors

```
ModuleNotFoundError: No module named 'psycopg2'
```

**Solution:**
```bash
pip install psycopg2-binary>=2.9.0
```

### Connection Timeouts

```
psycopg2.OperationalError: could not connect to server
```

**Check:**
```bash
# Test raw psql connectivity
psql "postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require" -c "SELECT version();"

# Check firewall from Azure VM
nc -zv 130.131.194.46 5432
```

### SSL Certificate Errors

```
psycopg2.OperationalError: FATAL: SSL connection is required
```

**Solution:** Ensure `sslmode=require` is in your connection strings.

### Docker Not Available

```
docker: command not found
```

**Expected:** Docker is optional on test Azure VM. Use `--dry-run` for validation.

---

## Monitoring Progress

Watch livesync container logs (after real setup):

```bash
python3 livesync_py/main.py logs --follow
```

Check replication lag on TARGET:

```bash
psql "postgres://tsdbadmin:***@h3bmabyk97...tsdb" \
  -c "SELECT slot_name, restart_lsn, confirmed_flush_lsn FROM pg_replication_slots;"
```

---

## Next Steps

After successful testing:

1. **Run with real data:** Remove `--dry-run` flag in setup
2. **Monitor replication:** Watch logs for data sync progress
3. **Verify performance:** Compare bash vs Python timings
4. **Test missing commands:** Once core commands work, implement:
   - `reconcile` — chunk-level hypertable fixes
   - `cutover` — lag wait + sequence reset
   - `apply-indexes` — deferred index application
