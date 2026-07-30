#!/usr/bin/env bash
#
# livesync.sh — Automated setup for TimescaleDB Live-Sync (logical replication)
#
# Usage:
#   ./livesync.sh [--log-file <path>] <command> [options]
#
#   ./livesync.sh setup   --source <conn> --target <conn> --schema <name> [--schema <name2> ...] [options]
#   ./livesync.sh start   [--env-file <path>]
#   ./livesync.sh stop
#   ./livesync.sh logs    [--follow] [--errors]
#   ./livesync.sh status
#   ./livesync.sh verify  [--checksum] — compare data between SOURCE and TARGET
#   ./livesync.sh reconcile [--table <t>] — fix mismatched tables via re-sync
#   ./livesync.sh cleanup  [--keep-schema] [--keep-publication] — remove everything
#   ./livesync.sh check   — verify and install prerequisites
#
set -euo pipefail

# ─── Defaults ────────────────────────────────────────────────────────────────
DEFAULT_PUBLICATION="tiger_livesync_pub"
DEFAULT_SUBSCRIPTION="tiger_livesync_sub"
DEFAULT_LIVESYNC_REPO="timescale/live-sync"
DEFAULT_LIVESYNC_TAG="v0.13.4"
DEFAULT_LIVESYNC_IMAGE="${DEFAULT_LIVESYNC_REPO}@sha256:fa0b08038be4cd749cd983a8eef13012011ad5b6bd7c828e5769250dffd575f6"
DEFAULT_PG_REPO="postgres"
DEFAULT_PG_TAG="18-alpine"
DEFAULT_PG_IMAGE="${DEFAULT_PG_REPO}:${DEFAULT_PG_TAG}"
DEFAULT_ENV_FILE="$HOME/.live-sync.env"
CONTAINER_NAME="livesync"
DUMP_DIR="/tmp/livesync-dump"
DEFAULT_LOG_FILE=""
SKIP_UPDATE_CHECK=false

# ─── Colors ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ─── Logging ──────────────────────────────────────────────────────────────
# Set up logging to file. Output is tee'd: user sees colored output on the
# terminal while a timestamp-prefixed, color-stripped copy goes to the file.
setup_logging() {
  local log_file="$1"

  # Create parent directory if needed
  local log_dir
  log_dir=$(dirname "$log_file")
  mkdir -p "$log_dir"

  # Write header
  echo "──── livesync.sh log started at $(date -u '+%d/%b/%Y:%H:%M:%S %z') ────" >> "$log_file"

  # Redirect stdout and stderr through tee, stripping ANSI colors for the file
  # Timestamps use Apache Common Log Format: [21/Mar/2026:18:01:57 +0000]
  exec > >(tee >(sed 's/\x1b\[[0-9;]*m//g' | while IFS= read -r line; do
    echo "[$(date '+%d/%b/%Y:%H:%M:%S %z')] $line"
  done >> "$log_file")) 2>&1
}

# ─── Helpers ──────────────────────────────────────────────────────────────
_ts()     { date '+%d/%b/%Y:%H:%M:%S'; }
info()    { echo -e "[$(_ts)] ${CYAN}[INFO]${NC}  $*"; }
ok()      { echo -e "[$(_ts)] ${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "[$(_ts)] ${YELLOW}[WARN]${NC}  $*"; }
err()     { echo -e "[$(_ts)] ${RED}[ERROR]${NC} $*" >&2; }
die()     { err "$@"; exit 1; }

# Mask password in a postgres:// URI for safe logging
# postgres://user:secret@host:5432/db → postgres://user:***@host:5432/db
mask_uri() {
  local uri="$1"
  if [[ "$uri" =~ ^([^:]+://[^:]+:)(.+)(@[^@]+)$ ]]; then
    echo "${BASH_REMATCH[1]}***${BASH_REMATCH[3]}"
  else
    echo "$uri"
  fi
}

# ─── Version check helpers ─────────────────────────────────────────────────
# semver_compare v1 v2 → exit code: 0=equal, 1=v1>v2, 2=v1<v2
semver_compare() {
  local v1="${1#v}" v2="${2#v}"
  if [[ "$v1" == "$v2" ]]; then return 0; fi

  local IFS='.'
  local -a a=($v1) b=($v2)
  local i
  for i in 0 1 2; do
    # Strip any alpha/rc suffix for numeric comparison
    local na="${a[$i]%%[-+]*}" nb="${b[$i]%%[-+]*}"
    na="${na:-0}"; nb="${nb:-0}"
    if (( na > nb )); then return 1; fi
    if (( na < nb )); then return 2; fi
  done
  # Numeric parts equal — version without suffix > version with suffix (e.g. 0.14.0 > 0.14.0-alpha)
  local suf_a="${v1#"${v1%%[-+]*}"}" suf_b="${v2#"${v2%%[-+]*}"}"
  if [[ -z "$suf_a" && -n "$suf_b" ]]; then return 1; fi
  if [[ -n "$suf_a" && -z "$suf_b" ]]; then return 2; fi
  return 0
}

# Fetch latest release tag for timescale/live-sync from Docker Hub
fetch_latest_tag() {
  local repo="$1"
  local url="https://hub.docker.com/v2/repositories/${repo}/tags/?page_size=50&ordering=last_updated"
  local response
  response=$(curl -sf --connect-timeout 5 --max-time 10 "$url" 2>/dev/null) || return 1

  local tag=""
  if command -v jq &>/dev/null; then
    tag=$(echo "$response" | jq -r '.results[].name' 2>/dev/null \
      | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
      | sort -V \
      | tail -1)
  else
    tag=$(echo "$response" | grep -oE '"name"\s*:\s*"v[0-9]+\.[0-9]+\.[0-9]+"' \
      | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' \
      | sort -V \
      | tail -1)
  fi

  [[ -n "$tag" ]] && echo "$tag" || return 1
}

# Fetch latest N-alpine tag for postgres matching the current major version
fetch_latest_pg_tag() {
  local repo="$1" current_tag="$2"
  local major="${current_tag%%-*}"  # e.g. "18" from "18-alpine"
  local url="https://hub.docker.com/v2/repositories/library/${repo}/tags/?page_size=100&ordering=last_updated&name=${major}"
  local response
  response=$(curl -sf --connect-timeout 5 --max-time 10 "$url" 2>/dev/null) || return 1

  local tag=""
  if command -v jq &>/dev/null; then
    tag=$(echo "$response" | jq -r '.results[].name' 2>/dev/null \
      | grep -E "^${major}(\.[0-9]+)?-alpine$" \
      | sort -V \
      | tail -1)
  else
    tag=$(echo "$response" | grep -oE "\"name\"\\s*:\\s*\"${major}(\\.[0-9]+)?-alpine\"" \
      | grep -oE "${major}[0-9.]*-alpine" \
      | sort -V \
      | tail -1)
  fi

  [[ -n "$tag" ]] && echo "$tag" || return 1
}

# Check for updates to both images and prompt the user
check_image_updates() {
  local livesync_repo="${LIVESYNC_REPO:-$DEFAULT_LIVESYNC_REPO}"
  local livesync_tag="${LIVESYNC_TAG:-$DEFAULT_LIVESYNC_TAG}"
  local pg_repo="${PG_REPO:-$DEFAULT_PG_REPO}"
  local pg_tag="${PG_TAG:-$DEFAULT_PG_TAG}"

  if ! command -v curl &>/dev/null; then
    warn "curl not found — skipping Docker image version check"
    return 0
  fi

  info "Checking for Docker image updates..."

  local has_update=false

  # Check live-sync image
  local latest_ls_tag
  if latest_ls_tag=$(fetch_latest_tag "$livesync_repo"); then
    local cmp=0
    semver_compare "$livesync_tag" "$latest_ls_tag" && cmp=0 || cmp=$?
    if [[ $cmp -eq 2 ]]; then
    
      warn "A newer live-sync image is available!"
      echo -e "  Current: ${YELLOW}${livesync_repo}:${livesync_tag}${NC}"
      echo -e "  Latest:  ${GREEN}${livesync_repo}:${latest_ls_tag}${NC}"
      has_update=true
    else
      ok "live-sync image is up to date (${livesync_tag})"
    fi
  else
    warn "Could not fetch latest live-sync tag from Docker Hub — continuing with default"
  fi

  # Check postgres image
  local latest_pg_tag
  if latest_pg_tag=$(fetch_latest_pg_tag "$pg_repo" "$pg_tag"); then
    if [[ "$latest_pg_tag" != "$pg_tag" ]]; then
    
      warn "A newer Postgres image is available!"
      echo -e "  Current: ${YELLOW}${pg_repo}:${pg_tag}${NC}"
      echo -e "  Latest:  ${GREEN}${pg_repo}:${latest_pg_tag}${NC}"
      has_update=true
    else
      ok "Postgres image is up to date (${pg_tag})"
    fi
  else
    warn "Could not fetch latest Postgres tag from Docker Hub — continuing with default"
  fi

  # Prompt to upgrade if updates are available and terminal is interactive
  if [[ "$has_update" == "true" ]]; then
  
    if [[ -t 0 ]]; then
      local answer
      read -rp "$(echo -e "[$(_ts)] ${CYAN}[INFO]${NC}  Use latest image versions? [Y/n] ")" answer
      case "${answer:-Y}" in
        [Yy]|[Yy][Ee][Ss]|"")
          if [[ -n "${latest_ls_tag:-}" ]]; then
            local upgrade_cmp=0
            semver_compare "$livesync_tag" "$latest_ls_tag" && upgrade_cmp=0 || upgrade_cmp=$?
            if [[ $upgrade_cmp -eq 2 ]]; then
              LIVESYNC_TAG="$latest_ls_tag"
              LIVESYNC_IMAGE="${livesync_repo}:${latest_ls_tag}"
              ok "Upgraded live-sync to ${latest_ls_tag}"
            fi
          fi
          if [[ -n "${latest_pg_tag:-}" && "$latest_pg_tag" != "$pg_tag" ]]; then
            PG_TAG="$latest_pg_tag"
            PG_IMAGE="${pg_repo}:${latest_pg_tag}"
            ok "Upgraded Postgres to ${latest_pg_tag}"
          fi
          ;;
        *)
          info "Keeping current versions"
          ;;
      esac
    else
      info "Non-interactive terminal detected — keeping current versions"
    fi
  fi

  return 0
}

usage() {
  cat <<'HELPTEXT'
livesync.sh — Automated setup for TimescaleDB Live-Sync

USAGE
  ./livesync.sh [--log-file <path>] <command> [options]

  --log-file must be specified BEFORE the command name.

COMMANDS
  setup               Full setup: prerequisites, GUC config, publication,
                      schema dump/restore, and container start.
  start               Start the livesync container (requires prior setup).
  stop                Stop the livesync container.
  logs                Tail livesync container logs.
  status              Show container status and replication info.
  check               Verify and install prerequisites (Docker, psql, pg_dump, curl).
  check-connectivity  Test connectivity to SOURCE and TARGET databases.
  verify              Compare row counts (and checksums) between SOURCE and TARGET.
  reconcile           Fix mismatched tables (chunk-level for hypertables).
  apply-indexes       Apply deferred indexes/constraints after data sync.
  refresh-publication Pick up ALTER PUBLICATION ADD/DROP TABLE changes without
                      restarting the livesync container.
  cutover             Wait for low lag, reset sequences via live-sync copy-sequences,
                      and stop the livesync container.
  cleanup             Remove livesync: stop container, drop state, schemas, publication.
  update-check        Check Docker Hub for newer image versions.

GLOBAL OPTIONS (must appear before the command)
  --log-file <path>         Log all output to file (Apache timestamps, no colors)

SETUP OPTIONS
  --source <conn>           SOURCE Postgres connection string (required)
  --target <conn>           TARGET Postgres connection string (required)
  --schema <name>           Schema to replicate (required, can be repeated)
  --publication <name>      Publication name (default: tiger_livesync_pub)
  --subscription <name>     Subscription name (default: tiger_livesync_sub)
  --livesync-image <image>  Live-sync Docker image (default: timescale/live-sync:v0.13.0)
  --pg-image <image>        Postgres helper image (default: postgres:18-alpine)
  --env-file <path>         Path to .env file (default: ~/.live-sync.env)
  --skip-guc-config         Skip SOURCE GUC configuration (if already done) 
  --skip-publication        Skip publication creation (if already exists)
  --skip-dump-restore       Skip schema dump/restore (if already done)
  --skip-schema-sync        Alias for --skip-dump-restore
  --skip-update-check       Skip Docker image version check
  --skip-verify             Skip automatic data verification after sync
  --skip-hypertable-creation  Skip automatic hypertable creation on TARGET
  --skip-replica-identity   Skip ensuring REPLICA IDENTITY on tables without a primary key
  --skip-identity-relax     Skip relaxing GENERATED ALWAYS AS IDENTITY columns to BY DEFAULT
  --defer-indexes           Defer secondary indexes and FK constraints until after data sync
  --table-sync-workers <n>  Parallel workers for initial table sync (live-sync default: 4)
  --table-map <json>        Source-to-target table mapping (repeatable). Example:
                            '{"source":{"schema":"public","table":"a"},"target":{"schema":"public","table":"b"}}'
  --copy-data <bool>        Set to false to skip initial data copy (CDC-only). Default: true
  --publish-dml <list>      Comma-separated subset of insert,update,delete,truncate.
                            Default: all four. Maps to CREATE PUBLICATION ... WITH (publish = ...)
  --publish-via-partition-root  ALTER PUBLICATION SET (publish_via_partition_root = true)
                            after creation. Use for declarative partitioned tables.
  --with-roles              Dump roles via pg_dumpall --roles-only and apply to TARGET
                            (review first; includes hashed passwords)
  --with-privileges         Export schema- and table-level GRANTs from SOURCE catalogs
                            and apply to TARGET after data sync
  --with-db-settings        Export ALTER DATABASE / ALTER ROLE settings from SOURCE
                            catalogs (search_path, statement_timeout, etc.) and apply
  --yes, -y                 Skip confirmation prompts for the --with-* helpers
  --dry-run                 Validate everything without making changes

REFRESH-PUBLICATION OPTIONS
  --env-file <path>         Path to .env file (default: ~/.live-sync.env)

VERIFY OPTIONS
  --env-file <path>           Path to .env file (default: ~/.live-sync.env)
  --checksum                  Enable per-table md5 checksum comparison
  --checksum-max-rows <n>     Skip checksum for tables with more than n rows
                              (default: 1000000)

RECONCILE OPTIONS
  --env-file <path>           Path to .env file (default: ~/.live-sync.env)
  --checksum                  Use checksums to detect mismatches (more accurate)
  --checksum-max-rows <n>     Skip checksum for tables exceeding n rows
  --table <schema.table>      Reconcile specific table(s) (repeatable)
  --all                       Reconcile all tables (skip verification step)
  --full-table                Force full-table truncate even for hypertables
                              (default: chunk-level reconcile for hypertables)
  --dry-run                   Show what would happen without making changes
  --no-restart                Skip container stop/start
  --yes, -y                   Skip confirmation prompt

CLEANUP OPTIONS
  --env-file <path>           Path to .env file (default: ~/.live-sync.env)
  --keep-schema               Don't drop schema(s) on TARGET
  --keep-publication          Don't drop publication on SOURCE
  --yes, -y                   Skip confirmation prompt

START OPTIONS
  --env-file <path>         Path to .env file (default: ~/.live-sync.env)

CUTOVER OPTIONS
  --env-file <path>         Path to .env file (default: ~/.live-sync.env)
  --lag-threshold <size>    Wait until replication lag drops below this size before
                            resetting sequences (default: 1MB; accepts B, kB, MB, GB)
  --max-wait <seconds>      Abort if lag does not reach the threshold in this many
                            seconds (default: 600)
  --skip-lag-wait           Skip the lag-watch step (use only if you've already
                            verified lag elsewhere)
  --skip-identity-restore   Skip restoring GENERATED ALWAYS on TARGET after cutover
  --yes, -y                 Skip confirmation prompt

LOGS OPTIONS
  --follow                  Follow log output (default: tail last 200 lines)
  --errors                  Filter for error messages only

EXAMPLES
  # Full setup (auto-verifies after sync completes)
  ./livesync.sh setup \
    --source "postgres://user:pass@source:5432/db?sslmode=require" \
    --target "postgres://user:pass@target:5432/tsdb?sslmode=require" \
    --schema public --schema analytics

  # Monitor and verify
  ./livesync.sh logs --follow --errors
  ./livesync.sh verify --checksum

  # Fix a mismatched table (auto-verifies after re-sync)
  ./livesync.sh reconcile --table public.orders --yes

  # Tear down everything and start fresh
  ./livesync.sh cleanup --yes
HELPTEXT
  exit 0
}

# ─── Prerequisite checks & auto-install ────────────────────────────────────
check_command() {
  if command -v "$1" &>/dev/null; then
    ok "$1 found: $(command -v "$1")"
    return 0
  else
    err "$1 is NOT installed"
    return 1
  fi
}

# Detect the system package manager
detect_pkg_manager() {
  if [[ "$(uname -s)" == "Darwin" ]]; then
    if command -v brew &>/dev/null; then
      echo "brew"
    else
      echo "none"
    fi
  elif command -v apt-get &>/dev/null; then
    echo "apt"
  elif command -v dnf &>/dev/null; then
    echo "dnf"
  elif command -v yum &>/dev/null; then
    echo "yum"
  else
    echo "none"
  fi
}

# Install a prerequisite using the detected package manager
install_prereq() {
  local tool="$1" pkg_mgr="$2"

  case "${tool}:${pkg_mgr}" in
    docker:brew)
      info "Installing Docker via brew..."
      brew install --cask docker
      warn "Docker Desktop installed — please open it from Applications to start the daemon"
      ;;
    docker:apt)
      info "Installing Docker via apt..."
      sudo apt-get update -qq && sudo apt-get install -y -qq docker.io
      sudo systemctl start docker
      sudo systemctl enable docker
      ;;
    docker:dnf)
      info "Installing Docker via dnf..."
      sudo dnf install -y docker
      sudo systemctl start docker
      sudo systemctl enable docker
      ;;
    docker:yum)
      info "Installing Docker via yum..."
      sudo yum install -y docker
      sudo systemctl start docker
      sudo systemctl enable docker
      ;;
    psql:brew|pg_dump:brew)
      info "Installing PostgreSQL client tools via brew..."
      brew install libpq
      brew link --force libpq
      ;;
    psql:apt|pg_dump:apt)
      info "Installing PostgreSQL client tools via apt..."
      sudo apt-get update -qq && sudo apt-get install -y -qq postgresql-client
      ;;
    psql:dnf|pg_dump:dnf)
      info "Installing PostgreSQL client tools via dnf..."
      sudo dnf install -y postgresql
      ;;
    psql:yum|pg_dump:yum)
      info "Installing PostgreSQL client tools via yum..."
      sudo yum install -y postgresql
      ;;
    curl:brew)
      info "Installing curl via brew..."
      brew install curl
      ;;
    curl:apt)
      info "Installing curl via apt..."
      sudo apt-get update -qq && sudo apt-get install -y -qq curl
      ;;
    curl:dnf)
      info "Installing curl via dnf..."
      sudo dnf install -y curl
      ;;
    curl:yum)
      info "Installing curl via yum..."
      sudo yum install -y curl
      ;;
    *:none)
      err "No supported package manager found. Please install '${tool}' manually."
      return 1
      ;;
  esac
}

check_prerequisites() {
  local auto_install="${1:-false}"

  info "Checking prerequisites..."
  local missing=()

  # Docker
  if check_command docker; then
    if docker info &>/dev/null; then
      ok "Docker daemon is running"
    else
      err "Docker is installed but the daemon is not running or current user lacks permissions"
      missing+=("docker-daemon")
    fi
  else
    missing+=("docker")
  fi

  # psql
  check_command psql || missing+=("psql")

  # pg_dump
  check_command pg_dump || missing+=("pg_dump")

  # curl (optional — needed for version checks)
  if ! command -v curl &>/dev/null; then
    warn "curl not found — Docker image version checks will be skipped"
    missing+=("curl")
  fi

  # Nothing missing — we're done
  if [[ ${#missing[@]} -eq 0 ]]; then
    ok "All prerequisites satisfied"
    return 0
  fi

  # Docker daemon is a special case — can't auto-install, just needs starting
  local has_daemon_issue=false
  local installable=()
  for m in "${missing[@]}"; do
    if [[ "$m" == "docker-daemon" ]]; then
      has_daemon_issue=true
    else
      installable+=("$m")
    fi
  done

  if [[ "$has_daemon_issue" == "true" && ${#installable[@]} -eq 0 ]]; then
  
    err "Docker daemon is not running. Please start it before continuing."
    echo "  macOS:  open -a Docker"
    echo "  Linux:  sudo systemctl start docker"
  
    return 1
  fi

  # If auto-install is not requested, just report and exit
  if [[ "$auto_install" == "false" ]]; then
  
    err "Missing prerequisites. Please install the missing tools before continuing."
  
    echo "  Docker:   https://docs.docker.com/engine/install/"
    echo "  psql:     apt install postgresql-client  OR  brew install libpq"
    echo "  pg_dump:  (usually included with postgresql-client)"
    echo "  curl:     apt install curl  OR  brew install curl"
  
    return 1
  fi

  # Auto-install flow

  local pkg_mgr
  pkg_mgr=$(detect_pkg_manager)

  if [[ "$pkg_mgr" == "none" ]]; then
    err "No supported package manager found (brew, apt, dnf, yum)."
    err "Please install the missing tools manually: ${installable[*]}"
    return 1
  fi

  local missing_display
  missing_display=$(IFS=','; echo "${installable[*]}")
  missing_display="${missing_display//,/, }"

  info "Missing tools: ${missing_display}"
  info "Package manager detected: ${pkg_mgr}"


  if [[ -t 0 ]]; then
    local answer
    read -rp "$(echo -e "${CYAN}[INFO]${NC}  Install missing prerequisites? [Y/n] ")" answer
    case "${answer:-Y}" in
      [Yy]|[Yy][Ee][Ss]|"")
        ;;
      *)
        info "Skipping auto-install"
        return 1
        ;;
    esac
  else
    info "Non-interactive terminal — attempting auto-install"
  fi

  # Track which tools we've already covered (psql and pg_dump come from the same package)
  local pg_installed=false

  for tool in "${installable[@]}"; do
    # psql and pg_dump come from the same package — only install once
    if [[ "$tool" == "psql" || "$tool" == "pg_dump" ]]; then
      if [[ "$pg_installed" == "true" ]]; then
        continue
      fi
      pg_installed=true
    fi

    if install_prereq "$tool" "$pkg_mgr"; then
      ok "${tool} installed successfully"
    else
      err "Failed to install ${tool}"
      return 1
    fi
  done


  info "Re-checking prerequisites after install..."

  # Re-verify everything
  local still_failed=0

  if command -v docker &>/dev/null; then
    ok "docker found: $(command -v docker)"
    if docker info &>/dev/null; then
      ok "Docker daemon is running"
    else
      warn "Docker installed but daemon is not running yet"
      echo "  macOS:  open -a Docker"
      echo "  Linux:  sudo systemctl start docker"
      still_failed=1
    fi
  else
    err "docker still not found"
    still_failed=1
  fi

  command -v psql &>/dev/null && ok "psql found: $(command -v psql)" || { err "psql still not found"; still_failed=1; }
  command -v pg_dump &>/dev/null && ok "pg_dump found: $(command -v pg_dump)" || { err "pg_dump still not found"; still_failed=1; }
  command -v curl &>/dev/null && ok "curl found: $(command -v curl)" || warn "curl still not found — version checks will be skipped"

  if [[ "$still_failed" -ne 0 ]]; then
    err "Some prerequisites are still missing after install"
    return 1
  fi

  ok "All prerequisites satisfied"
  return 0
}

# ─── Connectivity tests ─────────────────────────────────────────────────────
check_postgresql_version() {
  local label="$1" connstr="$2"
  local min_version="13.5"

  info "Checking PostgreSQL version (minimum required: ${min_version})..."

  local pg_version_full
  pg_version_full=$(psql "$connstr" -tAX -c "SELECT version();" 2>/dev/null) || return 1

  # Extract version number (e.g., "13.5" from "PostgreSQL 13.5 on x86_64...")
  local pg_version
  pg_version=$(echo "$pg_version_full" | grep -oE "PostgreSQL [0-9]+\.[0-9]+" | head -1 | sed 's/PostgreSQL //')

  if [[ -z "$pg_version" ]]; then
    err "${label}: Could not determine PostgreSQL version"
    return 1
  fi

  # Compare versions: convert X.Y to XY for numeric comparison
  local current_major current_minor min_major min_minor
  current_major=$(echo "$pg_version" | cut -d. -f1)
  current_minor=$(echo "$pg_version" | cut -d. -f2)
  min_major=$(echo "$min_version" | cut -d. -f1)
  min_minor=$(echo "$min_version" | cut -d. -f2)

  # Normalize to two-digit numbers for comparison (e.g., 13.5 → 1305)
  local current_num=$((current_major * 100 + current_minor))
  local min_num=$((min_major * 100 + min_minor))

  if [[ $current_num -lt $min_num ]]; then
    err "${label}: PostgreSQL ${pg_version} does not meet minimum requirement of ${min_version}"
    return 1
  fi

  ok "${label}: PostgreSQL ${pg_version} (meets requirement: >= ${min_version})"
  return 0
}

test_connectivity() {
  local label="$1" connstr="$2" pg_image="$3"
  local masked
  masked=$(mask_uri "$connstr")

  info "Testing connectivity to ${label} (${masked})..."

  # Only retry in interactive mode — non-interactive (piped, cron, tests) fails fast
  local retries=1
  if [[ -t 0 ]]; then
    retries=3
  fi
  local delay=3
  local attempt=1
  local result exit_code

  while [[ $attempt -le $retries ]]; do
    result=$(docker run --rm --network host "$pg_image" \
      psql "$connstr" -c "SELECT current_database(), version();" 2>&1) && exit_code=0 || exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
      # Extract database name and PG version for a clean one-liner
      local db_name pg_ver
      db_name=$(echo "$result" | grep -v "^-" | grep -v "current_database" | grep -v "^$" | grep -v "(1 row)" | head -1 | awk -F'|' '{gsub(/^ +| +$/,"",$1); print $1}')
      pg_ver=$(echo "$result" | grep -oE "PostgreSQL [0-9]+\.[0-9]+" | head -1)
      ok "${label} is reachable (${db_name}, ${pg_ver:-PostgreSQL})"

      # Verify PostgreSQL version >= 13.5
      if ! check_postgresql_version "$label" "$connstr"; then
        return 1
      fi

      return 0
    fi

    if [[ $attempt -lt $retries ]]; then
      warn "${label} connection attempt ${attempt}/${retries} failed — retrying in ${delay}s..."
      sleep "$delay"
      delay=$((delay * 2))
    fi
    attempt=$((attempt + 1))
  done

  # All retries exhausted — diagnose the failure
  err "Cannot connect to ${label} after ${retries} attempts"


  # Provide specific diagnosis based on the error output
  if echo "$result" | grep -qi "could not translate host name\|Name or service not known\|nodename nor servname"; then
    err "  DNS resolution failed — the hostname in your connection string cannot be resolved."
    err "  Hint: Verify the hostname is correct and your DNS/network is working."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi "Connection refused\|could not connect to server"; then
    err "  Connection refused — the host was reached but nothing is listening on the port."
    err "  Hint: Verify the port is correct and the PostgreSQL service is running."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi "timeout expired\|could not receive data\|Operation timed out\|connection timed out"; then
    err "  Connection timed out — the host did not respond."
    err "  Hint: Check firewall rules, security groups, or VPC peering. The port may be blocked."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi "password authentication failed\|no pg_hba.conf entry\|FATAL.*authentication"; then
    err "  Authentication failed — credentials were rejected by the server."
    err "  Hint: Verify username and password. Check pg_hba.conf allows connections from this host."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi "SSL\|certificate\|TLS"; then
    err "  SSL/TLS error — the secure connection could not be established."
    err "  Hint: Check your sslmode setting and ensure certificates are valid."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi 'database ".*" does not exist\|FATAL.*database'; then
    err "  Database not found — connected to the server but the database does not exist."
    err "  Hint: Verify the database name in your connection string."
    err "        URI: ${masked}"
  elif echo "$result" | grep -qi "docker.*not found\|Cannot connect to the Docker daemon"; then
    err "  Docker error — cannot run the connectivity test container."
    err "  Hint: Ensure Docker is installed and the daemon is running (docker info)."
  else
    err "  Unexpected error. Raw output:"
    echo "$result" | head -10 | sed 's/^/    /' >&2
  fi

  return 1
}

# ─── Hypertable compatibility check ───────────────────────────────────────────
# 1. Compares TimescaleDB extension versions on SOURCE and TARGET.
#    A mismatch can cause catalog incompatibilities (e.g. chunk.dropped removal
#    in 2.26.0) that silently break hypertable replication.
# 2. If SOURCE has hypertables, verifies the chunk catalog schema is compatible
#    with live-sync's chunk discovery queries.
check_hypertable_compat() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  # ── Step 1: Compare TimescaleDB versions ──────────────────────────────────
  local src_tsdb_version tgt_tsdb_version

  src_tsdb_version=$(psql "$source" -tAX -c \
    "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';" 2>/dev/null) || true
  tgt_tsdb_version=$(psql "$target" -tAX -c \
    "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';" 2>/dev/null) || true

  if [[ -z "$src_tsdb_version" && -z "$tgt_tsdb_version" ]]; then
    info "Neither SOURCE nor TARGET has TimescaleDB — skipping compatibility check"
    return 0
  fi

  # Report what we found
  if [[ -n "$src_tsdb_version" ]]; then
    info "SOURCE TimescaleDB: ${src_tsdb_version}"
  else
    info "SOURCE does not have TimescaleDB"
  fi
  if [[ -n "$tgt_tsdb_version" ]]; then
    info "TARGET TimescaleDB: ${tgt_tsdb_version}"
  else
    info "TARGET does not have TimescaleDB"
  fi

  # Compare versions when both sides have TimescaleDB
  if [[ -n "$src_tsdb_version" && -n "$tgt_tsdb_version" ]]; then
    if [[ "$src_tsdb_version" != "$tgt_tsdb_version" ]]; then
    
      warn "=========================================="
      warn "  TimescaleDB Version Mismatch"
      warn "=========================================="
    
      warn "SOURCE: TimescaleDB ${src_tsdb_version}"
      warn "TARGET: TimescaleDB ${tgt_tsdb_version}"
    
      warn "Mismatched versions can cause catalog incompatibilities that"
      warn "silently break hypertable chunk replication (e.g. the chunk.dropped"
      warn "column was removed in 2.26.0)."
    
      warn "Recommended: match the TimescaleDB version on both sides."
    
      read -rp "Continue despite version mismatch? (y/N) " confirm
      if [[ ! "$confirm" =~ ^[Yy] ]]; then
        die "Aborted — align TimescaleDB versions before retrying"
      fi
      warn "Continuing with mismatched TimescaleDB versions"
    
    else
      ok "TimescaleDB versions match (${src_tsdb_version})"
    fi
  fi

  # ── Step 2: Check chunk catalog compatibility (SOURCE only) ───────────────
  if [[ -z "$src_tsdb_version" ]]; then
    return 0
  fi

  # Build schema filter
  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  # Check if any hypertables exist in the selected schemas
  local hypertable_count
  hypertable_count=$(psql "$source" -tAX -c "
    SELECT count(*) FROM timescaledb_information.hypertables
    WHERE hypertable_schema = ANY(${arr});
  " 2>/dev/null) || hypertable_count="0"

  if [[ "$hypertable_count" == "0" ]]; then
    info "No hypertables found in selected schema(s) — no chunk compatibility concerns"
    return 0
  fi

  info "Found ${hypertable_count} hypertable(s) in selected schema(s)"

  # Check if _timescaledb_catalog.chunk has the 'dropped' column
  local has_dropped
  has_dropped=$(psql "$source" -tAX -c "
    SELECT count(*) FROM information_schema.columns
    WHERE table_schema = '_timescaledb_catalog'
      AND table_name = 'chunk'
      AND column_name = 'dropped';
  " 2>/dev/null) || has_dropped="?"

  if [[ "$has_dropped" == "0" ]]; then
  
    err "=========================================="
    err "  Hypertable Chunk Catalog Incompatibility"
    err "=========================================="
  
    err "SOURCE has TimescaleDB ${src_tsdb_version} which removed the 'dropped'"
    err "column from _timescaledb_catalog.chunk."
    err ""
    err "Live-sync queries this column to discover hypertable chunks."
    err "Without it, hypertables will appear synced but contain 0 rows."
  
    err "Affected hypertable(s):"
    psql "$source" -tAX -c "
      SELECT '  - ' || hypertable_schema || '.' || hypertable_name
      FROM timescaledb_information.hypertables
      WHERE hypertable_schema = ANY(${arr})
      ORDER BY 1;
    " 2>/dev/null || true
  
    warn "Options:"
    warn "  1. Match SOURCE version to TARGET: ALTER EXTENSION timescaledb UPDATE TO '${tgt_tsdb_version:-2.25.x}';"
    warn "  2. Use a newer live-sync version that supports TimescaleDB ${src_tsdb_version}"
    warn "  3. Continue anyway (hypertables will NOT sync data)"
  
    read -rp "Continue despite this issue? (y/N) " confirm
    if [[ ! "$confirm" =~ ^[Yy] ]]; then
      die "Aborted — fix the TimescaleDB version incompatibility before retrying"
    fi
    warn "Continuing — hypertable data may not sync correctly"
  else
    ok "SOURCE chunk catalog is compatible with live-sync (dropped column present)"
  fi
}

# ─── Partitioned-table guard ────────────────────────────────────────────────
# Live-sync does not support partitioned source tables — neither declarative
# (CREATE TABLE ... PARTITION BY) nor legacy inheritance (CREATE TABLE ...
# INHERITS). The recommended migration path is to recreate each partitioned
# table on SOURCE as a hypertable and COPY the data across before running
# live-sync. TimescaleDB hypertables themselves are excluded from this check;
# their chunks live in _timescaledb_internal and replicate via the catalog
# bridge that check_hypertable_compat validates.
check_partitioned_tables() {
  local source="$1"
  shift
  local schemas=("$@")

  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  # Detects both kinds in one query.
  #   declarative: pg_class.relkind = 'p' (the partition root)
  #   inheritance: a table that has children via pg_inherits, excluding
  #                TimescaleDB hypertables (whose chunks live in
  #                _timescaledb_internal — we filter on child schema)
  local sql="
    SELECT n.nspname || '.' || c.relname || E'\t' ||
           CASE WHEN c.relkind = 'p' THEN 'declarative (PARTITION BY)'
                ELSE 'legacy (INHERITS)'
           END
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = ANY(${arr})
      AND (
        c.relkind = 'p'
        OR EXISTS (
          SELECT 1
          FROM pg_inherits i
          JOIN pg_class cc        ON cc.oid = i.inhrelid
          JOIN pg_namespace cn    ON cn.oid = cc.relnamespace
          WHERE i.inhparent = c.oid
            AND LEFT(cn.nspname, 13) <> '_timescaledb_'
        )
      )
    ORDER BY 1;"

  local rows
  rows=$(psql "$source" -tAX -F $'\t' -c "$sql" 2>/dev/null) || rows=""

  if [[ -z "$rows" ]]; then
    ok "No partitioned tables detected in selected schema(s)"
    return 0
  fi

  local count
  count=$(printf '%s\n' "$rows" | grep -c $'\t')

  err "=========================================="
  err "  Partitioned Tables Detected on SOURCE"
  err "=========================================="
  err "Found ${count} partitioned table(s) in selected schema(s):"
  while IFS=$'\t' read -r tbl kind; do
    [[ -z "$tbl" ]] && continue
    err "  - ${tbl}  [${kind}]"
  done <<< "$rows"
  err ""
  err "Live-sync does not support replicating partitioned source tables."
  err "PostgreSQL logical replication does not cascade DML from partition"
  err "roots / inheritance parents to their children in a way that produces"
  err "a correct copy on TARGET."
  err ""
  err "Required steps before re-running setup (for each partitioned table):"
  err "  1. On SOURCE, create a NEW regular table with the same schema"
  err "     (same columns, types, defaults, NOT NULL, primary key)."
  err "  2. Convert that new table to a TimescaleDB hypertable:"
  err "       SELECT create_hypertable('schema.new_table', 'time_column');"
  err "  3. COPY the data from the original partitioned table into the new"
  err "     hypertable (INSERT ... SELECT, or pg_dump + COPY)."
  err "  4. Drop or rename the original partitioned table so live-sync sees"
  err "     only the hypertable, then re-run \`livesync setup\`."
  die "Aborted — partitioned tables must be converted to hypertables on SOURCE before live-sync can proceed"
}

# ─── GUC configuration ──────────────────────────────────────────────────────
configure_source_gucs() {
  local source="$1"

  info "Configuring SOURCE database GUCs for logical replication..."

  psql "$source" > /dev/null <<'SQL'
ALTER SYSTEM SET wal_level = 'logical';
ALTER SYSTEM SET max_wal_senders = 30;
ALTER SYSTEM SET wal_sender_timeout = 0;
ALTER SYSTEM SET max_replication_slots = 30;
ALTER SYSTEM SET max_locks_per_transaction = 1200;
SQL

  warn "GUC changes applied. A PostgreSQL restart is required for wal_level to take effect."
  warn "If SOURCE is a managed service, the restart may happen automatically."
  warn "If SOURCE is self-managed, run: systemctl restart postgresql"

  read -rp "Press ENTER after PostgreSQL has been restarted (or Ctrl+C to abort)..."

  info "Verifying GUC values..."
  local wal_level max_senders max_slots wal_timeout max_locks
  wal_level=$(psql "$source" -tAX -c "SHOW wal_level;")
  max_senders=$(psql "$source" -tAX -c "SHOW max_wal_senders;")
  max_slots=$(psql "$source" -tAX -c "SHOW max_replication_slots;")
  wal_timeout=$(psql "$source" -tAX -c "SHOW wal_sender_timeout;")
  max_locks=$(psql "$source" -tAX -c "SHOW max_locks_per_transaction;")
  ok "wal_level=${wal_level}, max_wal_senders=${max_senders}, max_replication_slots=${max_slots}, wal_sender_timeout=${wal_timeout}, max_locks_per_transaction=${max_locks}"
}

# ─── Publication ─────────────────────────────────────────────────────────────
# create_publication SOURCE PUB_NAME PUBLISH_DML PUBLISH_VIA_PARTITION_ROOT SCHEMA1 [SCHEMA2 ...]
#   PUBLISH_DML: comma-separated subset of insert,update,delete,truncate (or empty for all)
#   PUBLISH_VIA_PARTITION_ROOT: "true" to set publish_via_partition_root after creation
create_publication() {
  local source="$1" pub_name="$2" publish_dml="$3" via_root="$4"
  shift 4
  local schemas=("$@")

  # Build comma-separated schema list for SQL
  local schema_list
  schema_list=$(IFS=','; echo "${schemas[*]}")
  schema_list="${schema_list//,/, }"

  local with_clause=""
  if [[ -n "$publish_dml" ]]; then
    with_clause=" WITH (publish = '${publish_dml}')"
  fi

  info "Creating publication '${pub_name}' for schema(s) '${schema_list}' on SOURCE${publish_dml:+ (publish=${publish_dml})}..."

  psql "$source" -c "CREATE PUBLICATION ${pub_name} FOR TABLES IN SCHEMA ${schema_list}${with_clause};" > /dev/null

  if [[ "$via_root" == "true" ]]; then
    info "Setting publish_via_partition_root = true on '${pub_name}'..."
    psql "$source" -c "ALTER PUBLICATION ${pub_name} SET (publish_via_partition_root = true);" > /dev/null
  fi

  # Validate: count tables in the publication
  local pub_tables
  pub_tables=$(psql "$source" -tAX -c "
    SELECT count(*) FROM pg_publication_tables WHERE pubname = '${pub_name}';
  ") || pub_tables="?"
  ok "Publication '${pub_name}' created (${pub_tables} table(s) in schema(s): ${schema_list})"
}

# ─── Roles / privileges / DB settings export ────────────────────────────────
# Each helper writes its SQL to ${DUMP_DIR}/<name>.sql, prints it for review,
# and (optionally with --yes) applies it on TARGET.

# Strip postgres / tsdbadmin / pg_* role definitions from a roles dump so the
# managed TARGET doesn't reject them.
_strip_system_roles() {
  local file="$1"
  sed -i.bak \
    -e '/^CREATE ROLE postgres/,/^$/d' \
    -e '/^CREATE ROLE tsdbadmin/,/^$/d' \
    -e '/^CREATE ROLE pg_/,/^$/d' \
    -e '/^ALTER ROLE postgres/d' \
    -e '/^ALTER ROLE tsdbadmin/d' \
    -e '/^ALTER ROLE pg_/d' \
    -e '/^GRANT.* TO postgres/d' \
    -e '/^GRANT.* TO tsdbadmin/d' \
    -e '/^REVOKE.* FROM postgres/d' \
    -e '/^REVOKE.* FROM tsdbadmin/d' \
    "$file"
  rm -f "${file}.bak"
}

dump_and_apply_roles() {
  local source="$1" target="$2" skip_confirm="$3"

  mkdir -p "$DUMP_DIR"
  local out="${DUMP_DIR}/roles.sql"

  info "Dumping roles from SOURCE via pg_dumpall --roles-only..."
  if ! pg_dumpall --roles-only -d "$source" > "$out" 2>&1; then
    err "pg_dumpall --roles-only failed. Output saved to ${out}"
    return 1
  fi

  _strip_system_roles "$out"
  ok "Roles dumped to ${out} (system roles stripped)"

  warn "Roles dump includes hashed passwords. Review before applying:"
  echo "  ${out}"

  if [[ "$skip_confirm" != "true" && -t 0 ]]; then
    local answer
    read -rp "Apply roles to TARGET now? [y/N] " answer
    case "${answer:-N}" in
      [Yy]|[Yy][Ee][Ss]) ;;
      *) info "Skipped applying roles. Apply later with: psql \"\$TARGET\" -f ${out}"; return 0 ;;
    esac
  fi

  info "Applying roles to TARGET..."
  psql "$target" -v ON_ERROR_STOP=0 -f "$out" > /dev/null 2>&1 \
    || warn "Some roles failed to apply (likely already exist) — review manually"
  ok "Roles applied to TARGET"
}

dump_and_apply_privileges() {
  local source="$1" target="$2" skip_confirm="$3"
  shift 3
  local schemas=("$@")

  mkdir -p "$DUMP_DIR"
  local out="${DUMP_DIR}/privileges.sql"

  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  info "Generating GRANT statements from SOURCE catalogs..."

  # Schema- and table-level privileges via aclexplode. Filters mirror the
  # 2026-04-02 runbook §3.3.
  psql "$source" -tAX > "$out" <<EOF
-- Schema privileges
SELECT 'GRANT ' || acl.privilege_type ||
  ' ON SCHEMA ' || quote_ident(nspname) ||
  ' TO ' || CASE WHEN acl.grantee = 0 THEN 'PUBLIC'
    ELSE acl.grantee::regrole::text END ||
  CASE WHEN acl.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END || ';'
FROM pg_namespace, LATERAL aclexplode(nspacl) AS acl
WHERE nspacl IS NOT NULL
  AND nspname = ANY(${arr})
  AND nspname NOT IN ('pg_catalog', 'information_schema')
  AND nspname NOT LIKE '_timescale%'
  AND nspname NOT LIKE 'timescaledb%'
  AND nspname NOT LIKE 'toolkit%'
  AND acl.grantee::regrole::text NOT LIKE 'pg_%'
  AND acl.grantee::regrole::text NOT LIKE 'timescaledb%'
  AND acl.grantee::regrole::text NOT IN ('postgres')
ORDER BY nspname;

-- Table privileges
SELECT 'GRANT ' || acl.privilege_type ||
  ' ON TABLE ' || format('%I.%I', n.nspname, c.relname) ||
  ' TO ' || CASE WHEN acl.grantee = 0 THEN 'PUBLIC'
    ELSE acl.grantee::regrole::text END ||
  CASE WHEN acl.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END || ';'
FROM pg_class c
JOIN pg_namespace n ON c.relnamespace = n.oid,
LATERAL aclexplode(relacl) AS acl
WHERE relacl IS NOT NULL
  AND relkind IN ('r', 'v', 'm', 'f', 'p')
  AND n.nspname = ANY(${arr})
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND n.nspname NOT LIKE '_timescale%'
  AND n.nspname NOT LIKE 'timescaledb%'
  AND n.nspname NOT LIKE 'toolkit%'
  AND acl.grantee::regrole::text NOT LIKE 'pg_%'
  AND acl.grantee::regrole::text NOT LIKE 'timescaledb%'
  AND acl.grantee::regrole::text NOT IN ('postgres')
ORDER BY n.nspname, c.relname;
EOF

  ok "Privileges dumped to ${out}"

  if [[ ! -s "$out" ]]; then
    info "No privileges to apply (empty output)"
    return 0
  fi

  if [[ "$skip_confirm" != "true" && -t 0 ]]; then
    echo "  Preview:"
    head -20 "$out" | sed 's/^/    /'
    local answer
    read -rp "Apply privileges to TARGET now? [Y/n] " answer
    case "${answer:-Y}" in
      [Yy]|[Yy][Ee][Ss]|"") ;;
      *) info "Skipped. Apply later with: psql \"\$TARGET\" -f ${out}"; return 0 ;;
    esac
  fi

  info "Applying privileges to TARGET..."
  psql "$target" -v ON_ERROR_STOP=0 -f "$out" > /dev/null 2>&1 \
    || warn "Some GRANTs failed (e.g. role missing on TARGET) — review manually"
  ok "Privileges applied to TARGET"
}

dump_and_apply_db_settings() {
  local source="$1" target="$2" skip_confirm="$3"

  mkdir -p "$DUMP_DIR"
  local out="${DUMP_DIR}/db_settings.sql"

  local tgt_db
  tgt_db=$(psql "$target" -tAX -c "SELECT current_database();" 2>/dev/null) || tgt_db=""
  if [[ -z "$tgt_db" ]]; then
    warn "Could not resolve TARGET database name — skipping db settings export"
    return 1
  fi

  info "Generating ALTER DATABASE / ALTER ROLE statements from SOURCE catalogs..."

  psql "$source" -tAX -v tgt_db="$tgt_db" > "$out" <<'EOF'
WITH pairs AS (
  SELECT
    drs.setrole,
    r.rolname,
    split_part(s, '=', 1) AS guc,
    CASE
      WHEN substring(s FROM position('=' IN s) + 1) LIKE '"%"' THEN
        replace(
          substring(s FROM position('=' IN s) + 2 FOR length(s) - position('=' IN s) - 2),
          '""', '"')
      ELSE
        substring(s FROM position('=' IN s) + 1)
    END AS val
  FROM pg_db_role_setting drs
  JOIN pg_database d ON d.oid = drs.setdatabase
  LEFT JOIN pg_roles r ON r.oid = drs.setrole,
  LATERAL unnest(drs.setconfig) s
  WHERE d.datname = current_database()
    AND (drs.setrole = 0
         OR (r.rolname NOT LIKE 'pg_%'
             AND r.rolname NOT IN ('postgres', 'tsdbadmin')))
)
SELECT
  CASE
    WHEN setrole = 0 THEN
      format('ALTER DATABASE %I SET %I = %L;', :'tgt_db', guc, val)
    ELSE
      format('ALTER ROLE %I IN DATABASE %I SET %I = %L;', rolname, :'tgt_db', guc, val)
  END
FROM pairs
ORDER BY setrole, guc;
EOF

  ok "DB/role settings dumped to ${out}"

  if [[ ! -s "$out" ]]; then
    info "No database/role settings to apply"
    return 0
  fi

  warn "Some settings (shared library paths, replication tuning) may not apply on a managed Tiger Cloud service."
  warn "Review before applying:"
  echo "  ${out}"

  if [[ "$skip_confirm" != "true" && -t 0 ]]; then
    echo "  Preview:"
    head -20 "$out" | sed 's/^/    /'
    local answer
    read -rp "Apply DB/role settings to TARGET now? [y/N] " answer
    case "${answer:-N}" in
      [Yy]|[Yy][Ee][Ss]) ;;
      *) info "Skipped. Apply later with: psql \"\$TARGET\" -f ${out}"; return 0 ;;
    esac
  fi

  info "Applying DB/role settings to TARGET..."
  psql "$target" -v ON_ERROR_STOP=0 -f "$out" > /dev/null 2>&1 \
    || warn "Some settings failed to apply — review manually"
  ok "DB/role settings applied to TARGET"
}

# ─── Replica identity ───────────────────────────────────────────────────────
# Tables without a primary key need an explicit REPLICA IDENTITY for UPDATE
# and DELETE replication. Generate ALTER TABLE statements (USING INDEX when a
# suitable unique index exists, FULL otherwise) and apply them on SOURCE.
#
# Compressed hypertables on older TimescaleDB versions reject ALTER TABLE …
# REPLICA IDENTITY directly. Wrap those in timescaledb_pre_restore() /
# timescaledb_post_restore() and iterate per chunk.
ensure_replica_identity() {
  local source="$1"
  shift
  local schemas=("$@")

  info "Ensuring REPLICA IDENTITY on SOURCE tables without a primary key..."

  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  # ── Plain (non-compressed-hypertable) tables ─────────────────────────────
  # Returns "ALTER TABLE …" statements for each table without a PK that is
  # NOT a compressed hypertable (those need the wrapped path below).
  local stmts
  stmts=$(psql "$source" -tAX -c "
    SELECT
      CASE
        WHEN i.indexrelid IS NOT NULL THEN
          format('ALTER TABLE %I.%I REPLICA IDENTITY USING INDEX %I;',
            n.nspname, c.relname, ic.relname)
        ELSE
          format('ALTER TABLE %I.%I REPLICA IDENTITY FULL;',
            n.nspname, c.relname)
      END
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    LEFT JOIN pg_constraint pk ON pk.conrelid = c.oid AND pk.contype = 'p'
    LEFT JOIN LATERAL (
      SELECT i.indrelid, i.indexrelid
      FROM pg_index i
      WHERE i.indrelid = c.oid
        AND i.indisunique AND i.indisvalid AND i.indpred IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM unnest(i.indkey) k
          JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k
          WHERE NOT a.attnotnull
        )
      LIMIT 1
    ) i ON true
    LEFT JOIN pg_class ic ON ic.oid = i.indexrelid
    LEFT JOIN LATERAL (
      SELECT 1
      FROM pg_extension e
      WHERE e.extname = 'timescaledb'
    ) ts ON true
    LEFT JOIN LATERAL (
      SELECT compression_state
      FROM _timescaledb_catalog.hypertable h
      WHERE h.schema_name = n.nspname AND h.table_name = c.relname
    ) ht ON ts IS NOT NULL
    WHERE c.relkind = 'r'
      AND pk.oid IS NULL
      AND c.relreplident = 'd'
      AND n.nspname = ANY(${arr})
      AND COALESCE(ht.compression_state, 0) = 0
    ORDER BY n.nspname, c.relname;
  " 2>/dev/null) || stmts=""

  local plain_count=0
  if [[ -n "$stmts" ]]; then
    while IFS= read -r stmt; do
      [[ -z "$stmt" ]] && continue
      if psql "$source" -v ON_ERROR_STOP=1 -c "$stmt" > /dev/null 2>&1; then
        plain_count=$((plain_count + 1))
      else
        warn "  Failed: ${stmt}"
      fi
    done <<< "$stmts"
    ok "Set REPLICA IDENTITY on ${plain_count} non-compressed table(s)"
  else
    info "No non-compressed tables need REPLICA IDENTITY changes"
  fi

  # ── Compressed hypertables (wrap in pre/post_restore) ───────────────────
  # Each entry: schema|table
  local compressed
  compressed=$(psql "$source" -tAX -F'|' -c "
    SELECT h.schema_name, h.table_name
    FROM _timescaledb_catalog.hypertable h
    JOIN pg_class c ON c.relname = h.table_name
    JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = h.schema_name
    LEFT JOIN pg_constraint pk ON pk.conrelid = c.oid AND pk.contype = 'p'
    WHERE h.compression_state > 0
      AND pk.oid IS NULL
      AND c.relreplident = 'd'
      AND h.schema_name = ANY(${arr})
    ORDER BY h.schema_name, h.table_name;
  " 2>/dev/null) || compressed=""

  if [[ -z "$compressed" ]]; then
    return 0
  fi

  local compressed_count=0
  while IFS='|' read -r ht_schema ht_name; do
    [[ -z "$ht_schema" ]] && continue
    info "  Setting REPLICA IDENTITY FULL on compressed hypertable ${ht_schema}.${ht_name} (per-chunk wrap)..."
    if psql "$source" -v ON_ERROR_STOP=1 \
        -v schema="$ht_schema" -v hypertable="$ht_name" <<'EOSQL' > /dev/null 2>&1
BEGIN;
SELECT timescaledb_pre_restore();

SELECT format('ALTER TABLE %I.%I REPLICA IDENTITY FULL;',
              chunk_schema, chunk_name)
FROM timescaledb_information.chunks
WHERE hypertable_schema = :'schema'
  AND hypertable_name   = :'hypertable'
\gexec

ALTER TABLE :"schema".:"hypertable" REPLICA IDENTITY FULL;

SELECT timescaledb_post_restore();
COMMIT;
EOSQL
    then
      compressed_count=$((compressed_count + 1))
    else
      warn "  Failed for ${ht_schema}.${ht_name} — review SOURCE logs"
    fi
  done <<< "$compressed"

  ok "Set REPLICA IDENTITY on ${compressed_count} compressed hypertable(s)"
}

# ─── GENERATED ALWAYS AS IDENTITY auto-relax ────────────────────────────────
# CDC UPDATE replication fails on target tables whose columns are GENERATED
# ALWAYS AS IDENTITY. Detect such columns on SOURCE, persist them to a TSV,
# and relax to BY DEFAULT on both ends. cmd_cutover restores ALWAYS on
# TARGET after cutover.
relax_generated_always() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  mkdir -p "$DUMP_DIR"
  local out="${DUMP_DIR}/generated_always.tsv"
  : > "$out"

  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  info "Detecting GENERATED ALWAYS AS IDENTITY columns on SOURCE..."

  local rows
  rows=$(psql "$source" -tAX -F$'\t' -c "
    SELECT n.nspname, c.relname, a.attname
    FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE a.attidentity = 'a'
      AND c.relkind IN ('r', 'p')
      AND n.nspname = ANY(${arr})
    ORDER BY n.nspname, c.relname, a.attnum;
  " 2>/dev/null) || rows=""

  if [[ -z "$rows" ]]; then
    info "No GENERATED ALWAYS AS IDENTITY columns found"
    return 0
  fi

  # Persist the list so cmd_cutover can restore on TARGET
  printf '%s\n' "$rows" > "$out"

  local n=0
  while IFS=$'\t' read -r sch tbl col; do
    [[ -z "$sch" ]] && continue
    local stmt="ALTER TABLE \"${sch}\".\"${tbl}\" ALTER COLUMN \"${col}\" SET GENERATED BY DEFAULT;"
    if psql "$source" -v ON_ERROR_STOP=1 -c "$stmt" > /dev/null 2>&1; then
      psql "$target" -v ON_ERROR_STOP=1 -c "$stmt" > /dev/null 2>&1 \
        || warn "  TARGET relax failed for ${sch}.${tbl}.${col}"
      n=$((n + 1))
    else
      warn "  SOURCE relax failed for ${sch}.${tbl}.${col}"
    fi
  done <<< "$rows"

  ok "Relaxed ${n} GENERATED ALWAYS column(s) to BY DEFAULT on SOURCE and TARGET"
  info "  Recorded in ${out} — cutover will restore ALWAYS on TARGET"
}

# ─── Schema dump & restore ───────────────────────────────────────────────────
# sync_schema SOURCE TARGET SCHEMA1 [SCHEMA2 ...]
# Dump and restore table structures only (pre-data: tables, PKs, sequences, types).
# Secondary indexes, FKs, and triggers are excluded — use sync_schema_post_data() for those.
sync_schema_structure() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  mkdir -p "$DUMP_DIR"

  local schema_flags=()
  for s in "${schemas[@]}"; do
    schema_flags+=("--schema=${s}")
  done

  local schema_list
  schema_list=$(IFS=','; echo "${schemas[*]}")
  schema_list="${schema_list//,/, }"
  local dump_file="${DUMP_DIR}/schemas-pre-data.sql"

  info "Dumping table structures from SOURCE (pre-data: tables, PKs, sequences)..."

  pg_dump "$source" \
    --no-privileges \
    --no-owner \
    --no-publications \
    --no-subscriptions \
    --no-table-access-method \
    --no-tablespaces \
    --section=pre-data \
    "${schema_flags[@]}" \
    --file="$dump_file"

  ok "Table structures dumped to ${dump_file}"

  info "Restoring table structures to TARGET..."
  # Disable TimescaleDB background workers/triggers during restore
  psql "$target" -c "SELECT timescaledb_pre_restore();" > /dev/null 2>&1 || true
  psql "$target" -v ON_ERROR_STOP=0 -f "$dump_file" > /dev/null 2>&1
  psql "$target" -c "SELECT timescaledb_post_restore();" > /dev/null 2>&1 || true

  ok "Table structures restored to TARGET"
}

# Dump and restore post-data DDL (secondary indexes, FK constraints, triggers).
sync_schema_post_data() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  mkdir -p "$DUMP_DIR"

  local schema_flags=()
  for s in "${schemas[@]}"; do
    schema_flags+=("--schema=${s}")
  done

  local dump_file="${DUMP_DIR}/schemas-post-data.sql"

  info "Dumping indexes, constraints, and triggers from SOURCE (post-data)..."

  pg_dump "$source" \
    --no-privileges \
    --no-owner \
    --no-publications \
    --no-subscriptions \
    --no-table-access-method \
    --no-tablespaces \
    --section=post-data \
    "${schema_flags[@]}" \
    --file="$dump_file"

  ok "Post-data DDL dumped to ${dump_file}"

  info "Applying indexes, constraints, and triggers to TARGET..."

  # Post-data DDL may contain harmless errors on TARGET:
  #   - "already exists" / "multiple primary keys" — from pre-data or create_hypertable()
  #   - "ONLY option not supported" — pg_dump uses ALTER TABLE ONLY for FKs,
  #     but TimescaleDB hypertables don't support ONLY.
  #     Known issue since 2018: https://github.com/timescale/timescaledb/issues/531
  #     Also reported in 2024:  https://github.com/timescale/timescaledb/issues/7137
  local restore_output restore_exit
  local harmless_pattern="already exists|multiple primary keys|duplicate key value|ONLY option not supported"
  # Disable TimescaleDB background workers/triggers during restore
  psql "$target" -c "SELECT timescaledb_pre_restore();" > /dev/null 2>&1 || true
  restore_output=$(psql "$target" -v ON_ERROR_STOP=0 -f "$dump_file" 2>&1) && restore_exit=0 || restore_exit=$?
  psql "$target" -c "SELECT timescaledb_post_restore();" > /dev/null 2>&1 || true

  # Count suppressed (harmless) vs genuine errors
  local suppressed genuine
  suppressed=$(echo "$restore_output" | grep -cE "$harmless_pattern" || true)
  genuine=$(echo "$restore_output" | grep -ciE "^psql:.*ERROR:" || true)
  genuine=$((genuine - suppressed))
  [[ $genuine -lt 0 ]] && genuine=0

  # Only show genuine errors
  if [[ $genuine -gt 0 ]]; then
    echo "$restore_output" | grep -E "^psql:.*ERROR:" | grep -v -E "$harmless_pattern" || true
  fi

  if [[ $suppressed -gt 0 ]]; then
    info "Skipped ${suppressed} harmless error(s) on TARGET (already exists, hypertable ONLY, etc.)"
  fi
  if [[ $genuine -gt 0 ]]; then
    warn "${genuine} unexpected error(s) during post-data restore — review output above"
  fi

  ok "Indexes, constraints, and triggers applied to TARGET"
}

# Full schema sync: structure + post-data (default behavior without --defer-indexes)
sync_schema() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  sync_schema_structure "$source" "$target" "${schemas[@]}"
  sync_schema_post_data "$source" "$target" "${schemas[@]}"
}

# ─── Create hypertables on TARGET ──────────────────────────────────────────
# After schema sync, detect hypertables on SOURCE and create them on TARGET.
create_hypertables_on_target() {
  local source="$1" target="$2"
  shift 2
  local schemas=("$@")

  # Check if SOURCE has TimescaleDB
  local src_tsdb
  src_tsdb=$(psql "$source" -tAX -c \
    "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';" 2>/dev/null) || true
  if [[ -z "$src_tsdb" ]]; then
    info "SOURCE does not have TimescaleDB — skipping hypertable creation"
    return 0
  fi

  # Check if TARGET has TimescaleDB
  local tgt_tsdb
  tgt_tsdb=$(psql "$target" -tAX -c \
    "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';" 2>/dev/null) || true
  if [[ -z "$tgt_tsdb" ]]; then
    warn "TARGET does not have TimescaleDB — cannot create hypertables"
    return 0
  fi

  # Build schema filter
  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  info "Detecting hypertables on SOURCE to create on TARGET..."

  local hypertable_data
  hypertable_data=$(psql "$source" -tAX -F'|' -c "
    SELECT h.hypertable_schema,
           h.hypertable_name,
           d.column_name,
           COALESCE(d.time_interval::text, d.integer_interval::text) AS chunk_interval
    FROM timescaledb_information.hypertables h
    JOIN timescaledb_information.dimensions d
      ON d.hypertable_schema = h.hypertable_schema
      AND d.hypertable_name = h.hypertable_name
    WHERE h.hypertable_schema = ANY(${arr})
      AND d.dimension_number = 1
    ORDER BY h.hypertable_schema, h.hypertable_name;
  " 2>/dev/null) || true

  if [[ -z "$hypertable_data" ]]; then
    info "No hypertables found in selected schema(s)"
    return 0
  fi

  local created=0 skipped=0

  while IFS='|' read -r ht_schema ht_name col_name chunk_interval; do
    [[ -z "$ht_schema" ]] && continue

    local fqn="${ht_schema}.${ht_name}"

    # Check if already a hypertable on TARGET
    local already
    already=$(psql "$target" -tAX -c "
      SELECT count(*) FROM timescaledb_information.hypertables
      WHERE hypertable_schema = '${ht_schema}' AND hypertable_name = '${ht_name}';
    " 2>/dev/null) || already="0"

    if [[ "$already" -gt 0 ]]; then
      info "  ${fqn} — already a hypertable on TARGET, skipping"
      skipped=$((skipped + 1))
      continue
    fi

    # Determine if chunk_interval is time-based or integer-based
    local interval_arg
    if [[ "$chunk_interval" =~ ^[0-9]+$ ]]; then
      interval_arg="${chunk_interval}"
    else
      interval_arg="INTERVAL '${chunk_interval}'"
    fi

    if psql "$target" -c "
      SELECT create_hypertable('${fqn}', '${col_name}',
        chunk_time_interval => ${interval_arg}
      );
    " > /dev/null 2>&1; then
      ok "  Created hypertable ${fqn} (column: ${col_name}, interval: ${chunk_interval})"
      created=$((created + 1))
    else
      warn "  Failed to create hypertable ${fqn}"
    fi
  done <<< "$hypertable_data"

  ok "Hypertable creation complete (${created} created, ${skipped} already existed)"
}

# ─── Write .env file ────────────────────────────────────────────────────────
write_env_file() {
  local env_file="$1"

  info "Writing environment file to ${env_file}..."

  # Join SCHEMAS array into comma-separated string
  local schemas_csv
  schemas_csv=$(IFS=','; echo "${SCHEMAS[*]}")

  # TABLE_MAPS is an array of JSON strings. Join with newlines and base64 to
  # survive shell quoting; load_env_file decodes it back.
  local table_maps_b64=""
  if [[ ${#TABLE_MAPS[@]} -gt 0 ]]; then
    local joined
    joined=$(printf '%s\n' "${TABLE_MAPS[@]}")
    table_maps_b64=$(printf '%s' "$joined" | base64 | tr -d '\n')
  fi

  cat > "$env_file" <<EOF
export SOURCE=${SOURCE}
export TARGET=${TARGET}
export SCHEMAS=${schemas_csv}
export LIVESYNC_IMAGE=${LIVESYNC_IMAGE}
export PG_IMAGE=${PG_IMAGE}
export PUBLICATION=${PUBLICATION}
export SUBSCRIPTION=${SUBSCRIPTION}
export LIVESYNC_REPO=${LIVESYNC_REPO:-$DEFAULT_LIVESYNC_REPO}
export LIVESYNC_TAG=${LIVESYNC_TAG:-$DEFAULT_LIVESYNC_TAG}
export PG_REPO=${PG_REPO:-$DEFAULT_PG_REPO}
export PG_TAG=${PG_TAG:-$DEFAULT_PG_TAG}
export TABLE_SYNC_WORKERS=${TABLE_SYNC_WORKERS:-}
export COPY_DATA=${COPY_DATA:-}
export TABLE_MAPS_B64=${table_maps_b64}
EOF

  chmod 600 "$env_file"
  ok "Environment file written (permissions: 600)"
}

# ─── Load .env file ─────────────────────────────────────────────────────────
load_env_file() {
  local env_file="$1"

  if [[ ! -f "$env_file" ]]; then
    die "Environment file not found: ${env_file}. Run 'setup' first."
  fi

  set -a
  # shellcheck disable=SC1090
  . "$env_file"
  set +a

  # Convert comma-separated SCHEMAS string back into a bash array
  if [[ -n "${SCHEMAS:-}" ]]; then
    IFS=',' read -ra SCHEMAS <<< "$SCHEMAS"
  fi

  # Decode base64-encoded TABLE_MAPS_B64 (newline-separated JSON entries) into the TABLE_MAPS array
  TABLE_MAPS=()
  if [[ -n "${TABLE_MAPS_B64:-}" ]]; then
    local decoded
    decoded=$(printf '%s' "$TABLE_MAPS_B64" | base64 -d 2>/dev/null) || decoded=""
    if [[ -n "$decoded" ]]; then
      while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        TABLE_MAPS+=("$line")
      done <<< "$decoded"
    fi
  fi

  ok "Loaded environment from ${env_file}"
}

# ─── Container operations ───────────────────────────────────────────────────
pull_images() {
  local livesync_image="$1" pg_image="$2"

  info "Pulling Docker images..."
  docker pull "$pg_image" > /dev/null 2>&1
  docker pull "$livesync_image" > /dev/null 2>&1

  ok "Images pulled (${pg_image}, ${livesync_image##*:})"
}

start_container() {
  local livesync_image="$1" publication="$2" subscription="$3" source="$4" target="$5"

  # Stop existing container if running
  if docker ps -q -f "name=${CONTAINER_NAME}" | grep -q .; then
    warn "Container '${CONTAINER_NAME}' is already running. Stopping it first..."
    docker stop "$CONTAINER_NAME" 2>/dev/null || true
    sleep 2
  fi

  info "Starting livesync container..."

  # Remove stale stopped container with the same name (if any)
  docker rm "$CONTAINER_NAME" 2>/dev/null || true

  # Build optional argv tail from globals: TABLE_SYNC_WORKERS, COPY_DATA, TABLE_MAPS[]
  local extra_args=()
  if [[ -n "${TABLE_SYNC_WORKERS:-}" ]]; then
    extra_args+=("--table-sync-workers" "$TABLE_SYNC_WORKERS")
  fi
  if [[ -n "${COPY_DATA:-}" ]]; then
    extra_args+=("--copy-data" "$COPY_DATA")
  fi
  if [[ ${#TABLE_MAPS[@]} -gt 0 ]]; then
    for tm in "${TABLE_MAPS[@]}"; do
      extra_args+=("--table-map" "$tm")
    done
  fi

  docker run -d \
    --name "$CONTAINER_NAME" \
    --network host \
    "$livesync_image" run \
    --publication "$publication" \
    --subscription "$subscription" \
    --source "$source" \
    --target "$target" \
    ${extra_args[@]+"${extra_args[@]}"} > /dev/null

  sleep 3

  if docker ps -q -f "name=${CONTAINER_NAME}" | grep -q .; then
    ok "Container '${CONTAINER_NAME}' is running"
    docker logs --tail 20 "$CONTAINER_NAME"
  else
    err "Container failed to start. Check logs:"
    docker logs "$CONTAINER_NAME" 2>&1 || true
    return 1
  fi
}

stop_container() {
  if docker ps -q -f "name=${CONTAINER_NAME}" | grep -q .; then
    info "Stopping container '${CONTAINER_NAME}'..."
    docker stop "$CONTAINER_NAME" > /dev/null
    docker rm "$CONTAINER_NAME" > /dev/null 2>&1 || true
    ok "Container stopped and removed"
  else
    # Remove stopped container if it exists
    docker rm "$CONTAINER_NAME" 2>/dev/null || true
    warn "Container '${CONTAINER_NAME}' is not running"
  fi
}

show_logs() {
  local follow="${1:-false}"
  local errors="${2:-false}"

  if ! docker ps -q -f "name=${CONTAINER_NAME}" | grep -q .; then
    die "Container '${CONTAINER_NAME}' is not running"
  fi

  if [[ "$follow" == "true" && "$errors" == "true" ]]; then
    docker logs -f "$CONTAINER_NAME" 2>&1 | grep -i --line-buffered "erro"
  elif [[ "$follow" == "true" ]]; then
    docker logs -f --tail 200 "$CONTAINER_NAME"
  elif [[ "$errors" == "true" ]]; then
    docker logs "$CONTAINER_NAME" 2>&1 | grep -i "erro"
  else
    docker logs --tail 200 "$CONTAINER_NAME"
  fi
}

show_status() {
  info "Container status:"
  if docker ps -f "name=${CONTAINER_NAME}" --format "table {{.Names}}\t{{.Status}}\t{{.Image}}" | grep -q "$CONTAINER_NAME"; then
    docker ps -f "name=${CONTAINER_NAME}" --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
  else
    warn "Container '${CONTAINER_NAME}' is not running"
  fi
}

# ─── Command: setup ─────────────────────────────────────────────────────────
cmd_setup() {
  # Defaults
  SOURCE=""
  TARGET=""
  SCHEMAS=()
  PUBLICATION="$DEFAULT_PUBLICATION"
  SUBSCRIPTION="$DEFAULT_SUBSCRIPTION"
  LIVESYNC_IMAGE="$DEFAULT_LIVESYNC_IMAGE"
  PG_IMAGE="$DEFAULT_PG_IMAGE"
  ENV_FILE="$DEFAULT_ENV_FILE"
  SKIP_GUC=false
  SKIP_PUB=false
  SKIP_SCHEMA=false
  SKIP_UPDATE_CHECK=false
  SKIP_VERIFY=false
  DEFER_INDEXES=false
  SKIP_HYPERTABLE=false
  DRY_RUN=false
  LIVESYNC_REPO="$DEFAULT_LIVESYNC_REPO"
  LIVESYNC_TAG="$DEFAULT_LIVESYNC_TAG"
  PG_REPO="$DEFAULT_PG_REPO"
  PG_TAG="$DEFAULT_PG_TAG"
  TABLE_SYNC_WORKERS=""
  TABLE_MAPS=()
  COPY_DATA=""
  SKIP_REPLICA_IDENTITY=false
  SKIP_IDENTITY_RELAX=false
  WITH_ROLES=false
  WITH_PRIVILEGES=false
  WITH_DB_SETTINGS=false
  PUBLISH_DML=""
  PUBLISH_VIA_PARTITION_ROOT=false
  YES=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --source)           SOURCE="$2";          shift 2 ;;
      --target)           TARGET="$2";          shift 2 ;;
      --schema)           SCHEMAS+=("$2");       shift 2 ;;
      --publication)      PUBLICATION="$2";     shift 2 ;;
      --subscription)     SUBSCRIPTION="$2";    shift 2 ;;
      --livesync-image)   LIVESYNC_IMAGE="$2";  shift 2 ;;
      --pg-image)         PG_IMAGE="$2";        shift 2 ;;
      --env-file)         ENV_FILE="$2";        shift 2 ;;
      --table-sync-workers) TABLE_SYNC_WORKERS="$2"; shift 2 ;;
      --table-map)        TABLE_MAPS+=("$2");   shift 2 ;;
      --copy-data)        COPY_DATA="$2";       shift 2 ;;
      --publish-dml)      PUBLISH_DML="$2";     shift 2 ;;
      --publish-via-partition-root) PUBLISH_VIA_PARTITION_ROOT=true; shift ;;
      --with-roles)       WITH_ROLES=true;      shift ;;
      --with-privileges)  WITH_PRIVILEGES=true; shift ;;
      --with-db-settings) WITH_DB_SETTINGS=true; shift ;;
      --skip-guc-config)  SKIP_GUC=true;        shift ;;
      --skip-publication) SKIP_PUB=true;        shift ;;
      --skip-dump-restore|--skip-schema-sync) SKIP_SCHEMA=true; shift ;;
      --skip-update-check)  SKIP_UPDATE_CHECK=true;  shift ;;
      --skip-verify)        SKIP_VERIFY=true;        shift ;;
      --defer-indexes)      DEFER_INDEXES=true;      shift ;;
      --skip-hypertable-creation) SKIP_HYPERTABLE=true; shift ;;
      --skip-replica-identity)  SKIP_REPLICA_IDENTITY=true;  shift ;;
      --skip-identity-relax)    SKIP_IDENTITY_RELAX=true;    shift ;;
      --yes|-y)             YES=true;                shift ;;
      --dry-run)            DRY_RUN=true;            shift ;;
      -h|--help)            usage ;;
      *)                    die "Unknown option: $1" ;;
    esac
  done

  # Validate required parameters
  [[ -z "$SOURCE" ]] && die "Missing required parameter: --source"
  [[ -z "$TARGET" ]] && die "Missing required parameter: --target"
  [[ ${#SCHEMAS[@]} -eq 0 ]] && die "Missing required parameter: --schema (at least one)"

  local schemas_display
  schemas_display=$(IFS=','; echo "${SCHEMAS[*]}")
  schemas_display="${schemas_display//,/, }"


  if [[ "$DRY_RUN" == "true" ]]; then
    info "=========================================="
    info "  Live-Sync Setup (DRY RUN)"
    info "=========================================="
  else
    info "=========================================="
    info "  Live-Sync Setup"
    info "=========================================="
  fi

  info "SOURCE:          $(mask_uri "$SOURCE")"
  info "TARGET:          $(mask_uri "$TARGET")"
  info "SCHEMA(S):       ${schemas_display}"
  info "PUBLICATION:     ${PUBLICATION}"
  info "SUBSCRIPTION:    ${SUBSCRIPTION}"
  info "LIVESYNC IMAGE:  ${LIVESYNC_IMAGE}"
  info "ENV FILE:        ${ENV_FILE}"
  if [[ "$DRY_RUN" == "true" ]]; then
    info "MODE:            dry-run (no changes will be made)"
  fi


  # Step 1: Prerequisites (auto-install if missing)
  check_prerequisites "true" || exit 1


  # Step 1.5: Check for image updates
  if [[ "$SKIP_UPDATE_CHECK" == "false" ]]; then
    check_image_updates
  
  else
    info "Skipping Docker image update check (--skip-update-check)"
  
  fi

  # Step 2: Write .env file
  if [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would write env file to ${ENV_FILE}"
  else
    write_env_file "$ENV_FILE"
  fi


  # Step 3: Pull Docker images
  pull_images "$LIVESYNC_IMAGE" "$PG_IMAGE"


  # Step 4: Test connectivity
  test_connectivity "SOURCE" "$SOURCE" "$PG_IMAGE" || exit 1

  test_connectivity "TARGET" "$TARGET" "$PG_IMAGE" || exit 1


  # Step 4.5: Check TimescaleDB compatibility for hypertable replication
  check_hypertable_compat "$SOURCE" "$TARGET" "${SCHEMAS[@]}"


  # Step 4.6: Hard stop if SOURCE has partitioned tables (declarative or legacy)
  check_partitioned_tables "$SOURCE" "${SCHEMAS[@]}"


  # ── From here on, steps modify databases or start the container ──

  # Step 5: Configure SOURCE GUCs
  if [[ "$SKIP_GUC" == "true" ]]; then
    info "Skipping GUC configuration (--skip-guc-config)"
  
  elif [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would configure SOURCE GUCs (wal_level=logical, max_wal_senders=30, max_replication_slots=30, max_locks_per_transaction=1200, wal_sender_timeout=0)"
  
  else
    configure_source_gucs "$SOURCE"
  
  fi

  # Step 5.5: Optional roles dump (must run before objects are created so role
  # references in privileges/db-settings resolve)
  if [[ "$WITH_ROLES" == "true" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      info "[dry-run] Would dump roles via pg_dumpall --roles-only and apply to TARGET"
    else
      dump_and_apply_roles "$SOURCE" "$TARGET" "$YES"
    fi
  fi

  # Step 6: Create publication
  if [[ "$SKIP_PUB" == "true" ]]; then
    info "Skipping publication creation (--skip-publication)"

  elif [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would create publication '${PUBLICATION}' for schema(s): ${schemas_display}${PUBLISH_DML:+ (publish=${PUBLISH_DML})}${PUBLISH_VIA_PARTITION_ROOT:+ (publish_via_partition_root=true)}"

  else
    create_publication "$SOURCE" "$PUBLICATION" "$PUBLISH_DML" "$PUBLISH_VIA_PARTITION_ROOT" "${SCHEMAS[@]}"

  fi

  # Step 6.5: Set REPLICA IDENTITY on tables without a primary key (UPDATE/DELETE workloads)
  if [[ "$SKIP_REPLICA_IDENTITY" == "true" ]]; then
    info "Skipping REPLICA IDENTITY check (--skip-replica-identity)"
  elif [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would set REPLICA IDENTITY on SOURCE tables without a primary key"
  else
    ensure_replica_identity "$SOURCE" "${SCHEMAS[@]}"
  fi

  # Step 7: Schema dump & restore
  if [[ "$SKIP_SCHEMA" == "true" ]]; then
    info "Skipping schema dump/restore (--skip-dump-restore)"
  
  elif [[ "$DRY_RUN" == "true" ]]; then
    if [[ "$DEFER_INDEXES" == "true" ]]; then
      info "[dry-run] Would dump table structures only (deferring indexes/constraints)"
    else
      info "[dry-run] Would dump schema(s) '${schemas_display}' from SOURCE and restore to TARGET"
    fi
  
  elif [[ "$DEFER_INDEXES" == "true" ]]; then
    sync_schema_structure "$SOURCE" "$TARGET" "${SCHEMAS[@]}"
  
  else
    sync_schema "$SOURCE" "$TARGET" "${SCHEMAS[@]}"
  
  fi

  # Step 7.5: Create hypertables on TARGET
  if [[ "$SKIP_SCHEMA" == "true" || "$SKIP_HYPERTABLE" == "true" ]]; then
    if [[ "$SKIP_HYPERTABLE" == "true" ]]; then
      info "Skipping hypertable creation (--skip-hypertable-creation)"

    fi
  elif [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would create hypertables on TARGET based on SOURCE configuration"

  else
    create_hypertables_on_target "$SOURCE" "$TARGET" "${SCHEMAS[@]}"

  fi

  # Step 7.6: Relax GENERATED ALWAYS AS IDENTITY columns on both ends
  if [[ "$SKIP_IDENTITY_RELAX" == "true" ]]; then
    info "Skipping GENERATED ALWAYS relax (--skip-identity-relax)"
  elif [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would detect GENERATED ALWAYS AS IDENTITY columns and relax them to BY DEFAULT on both SOURCE and TARGET"
  elif [[ "$SKIP_SCHEMA" == "true" ]]; then
    info "Skipping GENERATED ALWAYS relax (--skip-dump-restore set; assumed handled separately)"
  else
    relax_generated_always "$SOURCE" "$TARGET" "${SCHEMAS[@]}"
  fi

  # Step 8: Start container
  if [[ "$DRY_RUN" == "true" ]]; then
    info "[dry-run] Would start livesync container with image ${LIVESYNC_IMAGE}"
  
    ok "=========================================="
    ok "  Dry run complete — all validations passed"
    ok "=========================================="
  
    info "Run again without --dry-run to execute setup."
  else
    start_container "$LIVESYNC_IMAGE" "$PUBLICATION" "$SUBSCRIPTION" "$SOURCE" "$TARGET"
  

    # Step 9: Verify data consistency
    if [[ "$SKIP_VERIFY" == "true" ]]; then
      info "Skipping verification (--skip-verify)"
    
    else
      wait_and_verify "$TARGET" "$SUBSCRIPTION" "$SOURCE" "${SCHEMAS[@]}"
    fi

    # Step 10: Apply deferred indexes/constraints
    if [[ "$DEFER_INDEXES" == "true" ]]; then
    
      info "=========================================="
      info "  Post-Sync: Indexes & Constraints"
      info "=========================================="
    
      info "Data sync is complete. You can now create indexes, constraints,"
      info "and triggers on TARGET to match SOURCE."
    
      if [[ -t 0 ]]; then
        local answer
        read -rp "Apply indexes and constraints now? [Y/n] " answer
        case "${answer:-Y}" in
          [Yy]|[Yy][Ee][Ss]|"")
            sync_schema_post_data "$SOURCE" "$TARGET" "${SCHEMAS[@]}"
            ;;
          *)
            info "Skipped. Apply later with:"
            info "  ./livesync.sh apply-indexes"
            ;;
        esac
      else
        info "Non-interactive terminal. Apply indexes later with:"
        info "  ./livesync.sh apply-indexes"
      fi
    fi

    # Step 11: Optional privileges + db-settings export (after objects exist on TARGET)
    if [[ "$WITH_PRIVILEGES" == "true" ]]; then
      info "=========================================="
      info "  Post-Sync: Privileges"
      info "=========================================="
      dump_and_apply_privileges "$SOURCE" "$TARGET" "$YES" "${SCHEMAS[@]}"
    fi

    if [[ "$WITH_DB_SETTINGS" == "true" ]]; then
      info "=========================================="
      info "  Post-Sync: Database / Role Settings"
      info "=========================================="
      dump_and_apply_db_settings "$SOURCE" "$TARGET" "$YES"
    fi

    ok "=========================================="
    ok "  Live-Sync setup complete!"
    ok "=========================================="
  
    info "Useful commands:"
    echo "  ./livesync.sh logs --follow         # tail logs"
    echo "  ./livesync.sh logs --follow --errors # tail error logs"
    echo "  ./livesync.sh status                # check container status"
    echo "  ./livesync.sh stop                  # stop livesync"
    echo "  ./livesync.sh start                 # restart livesync"
  fi
}

# ─── Command: start ──────────────────────────────────────────────────────────
cmd_start() {
  local env_file="$DEFAULT_ENV_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file) env_file="$2"; shift 2 ;;
      -h|--help)  usage ;;
      *)          die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"
  check_prerequisites || exit 1
  start_container "$LIVESYNC_IMAGE" "$PUBLICATION" "$SUBSCRIPTION" "$SOURCE" "$TARGET"
}

# ─── Command: stop ───────────────────────────────────────────────────────────
cmd_stop() {
  stop_container
}

# ─── Command: logs ───────────────────────────────────────────────────────────
cmd_logs() {
  local follow="false"
  local errors="false"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --follow|-f) follow="true"; shift ;;
      --errors|-e) errors="true"; shift ;;
      -h|--help)   usage ;;
      *)           die "Unknown option: $1" ;;
    esac
  done

  show_logs "$follow" "$errors"
}

# ─── Command: status ────────────────────────────────────────────────────────
cmd_status() {
  show_status
}

# ─── Command: check ─────────────────────────────────────────────────────────
cmd_check() {
  check_prerequisites "true"
}

# ─── Command: check-connectivity ──────────────────────────────────────────
cmd_check_connectivity() {
  local env_file="$DEFAULT_ENV_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file) env_file="$2"; shift 2 ;;
      -h|--help)  usage ;;
      *)          die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"


  info "=========================================="
  info "  Connectivity Check"
  info "=========================================="


  local failed=0

  test_connectivity "SOURCE" "$SOURCE" "$PG_IMAGE" || failed=1

  test_connectivity "TARGET" "$TARGET" "$PG_IMAGE" || failed=1


  if [[ "$failed" -eq 0 ]]; then
    ok "Both SOURCE and TARGET are reachable"
  else
    err "One or more databases are unreachable"
    return 1
  fi
}

# ─── Hypertable chunk helpers ──────────────────────────────────────────────

# Check if a table is a hypertable on the given connection
# Returns 0 (true) or 1 (false)
is_hypertable() {
  local connstr="$1" table="$2"
  local schema="${table%%.*}"
  local relname="${table#*.}"
  local count
  count=$(psql "$connstr" -tAX -c "
    SELECT count(*) FROM timescaledb_information.hypertables
    WHERE hypertable_schema = '${schema}' AND hypertable_name = '${relname}';
  " 2>/dev/null) || count="0"
  [[ "$count" -gt 0 ]]
}

# Get chunk info for a hypertable (pipe-delimited: chunk_fqn|range_start|range_end)
get_chunk_info() {
  local connstr="$1" table="$2"
  local schema="${table%%.*}"
  local relname="${table#*.}"

  psql "$connstr" -tAX -F'|' -c "
    SELECT chunk_schema || '.' || chunk_name,
           range_start,
           range_end
    FROM timescaledb_information.chunks
    WHERE hypertable_schema = '${schema}'
      AND hypertable_name = '${relname}'
    ORDER BY range_start;
  "
}

# Compare chunks between SOURCE and TARGET by time range, populate MISMATCHED_CHUNKS.
# Chunk names are auto-generated (_hyper_N_M_chunk) and will differ between SOURCE
# and TARGET, so we match chunks by their range_start|range_end instead of by name.
# MISMATCHED_CHUNKS stores TARGET chunk names (since that's where we drop/clean).
MISMATCHED_CHUNKS=()

find_mismatched_chunks() {
  local source="$1" target="$2" table="$3"
  local do_checksum="${4:-false}" checksum_max_rows="${5:-1000000}"

  MISMATCHED_CHUNKS=()

  info "  Comparing chunks for hypertable ${table}..."

  # Get chunks from both sides
  local src_chunks tgt_chunks
  src_chunks=$(get_chunk_info "$source" "$table")
  tgt_chunks=$(get_chunk_info "$target" "$table")

  if [[ -z "$src_chunks" ]]; then
    warn "  No chunks found for ${table} on SOURCE"
    return 0
  fi

  # Build an associative array of TARGET chunks keyed by range_start|range_end
  # Value is the TARGET chunk fqn
  declare -A tgt_chunk_map
  while IFS='|' read -r tgt_fqn tgt_start tgt_end; do
    [[ -z "$tgt_fqn" ]] && continue
    tgt_chunk_map["${tgt_start}|${tgt_end}"]="$tgt_fqn"
  done <<< "$tgt_chunks"

  local total_chunks=0
  local mismatched=0

  while IFS='|' read -r src_fqn range_start range_end; do
    [[ -z "$src_fqn" ]] && continue
    total_chunks=$((total_chunks + 1))

    local range_key="${range_start}|${range_end}"
    local tgt_fqn="${tgt_chunk_map[$range_key]:-}"

    if [[ -z "$tgt_fqn" ]]; then
      # Chunk exists on SOURCE but not on TARGET — it's missing.
      # Encode the table, range, and source chunk name so reconcile can create it.
      MISMATCHED_CHUNKS+=("MISSING:${table}|${range_start}|${range_end}|${src_fqn}")
      mismatched=$((mismatched + 1))
      warn "    MISSING on TARGET: ${src_fqn} (range: ${range_start} .. ${range_end})"
      continue
    fi

    local src_count tgt_count
    src_count=$(get_row_count "$source" "$src_fqn" 2>/dev/null) || src_count="ERROR"
    tgt_count=$(get_row_count "$target" "$tgt_fqn" 2>/dev/null) || tgt_count="ERROR"

    local mismatch=false

    if [[ "$src_count" == "ERROR" || "$tgt_count" == "ERROR" ]]; then
      mismatch=true
    elif [[ "$src_count" != "$tgt_count" ]]; then
      mismatch=true
    elif [[ "$do_checksum" == "true" && "$src_count" -gt 0 && "$src_count" -le "$checksum_max_rows" ]]; then
      local src_cksum tgt_cksum
      src_cksum=$(get_table_checksum "$source" "$src_fqn" 2>/dev/null) || src_cksum="ERROR"
      tgt_cksum=$(get_table_checksum "$target" "$tgt_fqn" 2>/dev/null) || tgt_cksum="ERROR"
      if [[ "$src_cksum" != "$tgt_cksum" ]]; then
        mismatch=true
      fi
    fi

    if [[ "$mismatch" == "true" ]]; then
      # Encode both TARGET and SOURCE chunk names: tgt_fqn|src_fqn
      # subscription_rel uses SOURCE names, but we TRUNCATE the TARGET chunk
      MISMATCHED_CHUNKS+=("${tgt_fqn}|${src_fqn}")
      mismatched=$((mismatched + 1))
      warn "    MISMATCH: SOURCE ${src_fqn} (${src_count}) vs TARGET ${tgt_fqn} (${tgt_count})"
    fi
  done <<< "$src_chunks"

  if [[ $mismatched -eq 0 ]]; then
    ok "  All ${total_chunks} chunk(s) match for ${table}"
  else
    warn "  ${mismatched}/${total_chunks} chunk(s) mismatched for ${table}"
  fi
}

# Create a missing chunk on TARGET so livesync can discover and sync it.
# Uses the SOURCE chunk's range boundaries to create an identical (empty) chunk.
# Usage: create_missing_chunk SOURCE TARGET "ht_schema.ht_name" "range_start" "range_end"
create_missing_chunk() {
  local source="$1" target="$2" table="$3" range_start="$4" range_end="$5"
  local ht_schema="${table%%.*}"
  local ht_name="${table#*.}"

  # Get the dimension column name and internal range values from SOURCE
  local dim_info
  dim_info=$(psql "$source" -tAX -F'|' -c "
    SELECT d.column_name, ds.range_start, ds.range_end
    FROM _timescaledb_catalog.hypertable ht
    JOIN _timescaledb_catalog.dimension d ON d.hypertable_id = ht.id
    JOIN _timescaledb_catalog.dimension_slice ds ON ds.dimension_id = d.id
    JOIN _timescaledb_catalog.chunk_constraint cc ON cc.dimension_slice_id = ds.id
    JOIN _timescaledb_catalog.chunk c ON c.id = cc.chunk_id
    WHERE ht.schema_name = '${ht_schema}' AND ht.table_name = '${ht_name}'
      AND d.num_slices IS NULL  -- time dimension (not space)
    ORDER BY ds.range_start
    LIMIT 1;
  " 2>/dev/null) || true

  # We need the column name from any chunk; get range from specific range
  local col_name
  col_name=$(echo "$dim_info" | head -1 | cut -d'|' -f1)

  if [[ -z "$col_name" ]]; then
    warn "  Could not determine dimension column — cannot create chunk"
    return 1
  fi

  # Get internal range values for the specific missing range from SOURCE
  local internal_range
  internal_range=$(psql "$source" -tAX -F'|' -c "
    SELECT ds.range_start, ds.range_end
    FROM _timescaledb_catalog.hypertable ht
    JOIN _timescaledb_catalog.dimension d ON d.hypertable_id = ht.id
    JOIN _timescaledb_catalog.dimension_slice ds ON ds.dimension_id = d.id
    JOIN _timescaledb_catalog.chunk_constraint cc ON cc.dimension_slice_id = ds.id
    JOIN _timescaledb_catalog.chunk c ON c.id = cc.chunk_id
    WHERE ht.schema_name = '${ht_schema}' AND ht.table_name = '${ht_name}'
      AND c.schema_name || '.' || c.table_name IN (
        SELECT chunk_schema || '.' || chunk_name
        FROM timescaledb_information.chunks
        WHERE hypertable_schema = '${ht_schema}' AND hypertable_name = '${ht_name}'
          AND range_start::text = '${range_start}' AND range_end::text = '${range_end}'
      )
    LIMIT 1;
  " 2>/dev/null) || true

  if [[ -z "$internal_range" ]]; then
    warn "  Could not get internal range values — cannot create chunk"
    return 1
  fi

  local int_start int_end
  int_start=$(echo "$internal_range" | cut -d'|' -f1)
  int_end=$(echo "$internal_range" | cut -d'|' -f2)

  info "  Creating empty chunk on TARGET for range ${range_start} .. ${range_end}..."
  local create_result
  if create_result=$(psql "$target" -tAX -c "
    SELECT (c).schema_name || '.' || (c).table_name
    FROM (
      SELECT _timescaledb_functions.create_chunk(
        '${ht_schema}.${ht_name}'::regclass,
        jsonb_build_object('${col_name}', jsonb_build_array(${int_start}, ${int_end}))
      ) AS c
    ) sub;
  " 2>&1); then
    ok "  Created chunk: ${create_result}"
    echo "$create_result"
    return 0
  else
    warn "  create_chunk failed: ${create_result}"
    return 1
  fi
}

# Drop mismatched chunks on TARGET and clean their livesync state.
# Entries prefixed with "MISSING:" encode table|range_start|range_end|src_chunk_fqn.
# For MISSING chunks, we create the empty chunk on TARGET first so livesync can sync it.
reconcile_chunks() {
  local source="$1" target="$2" subscription="$3"
  shift 3
  local chunks=("$@")

  local dropped=0 created=0

  info "Reconciling ${#chunks[@]} chunk(s) on TARGET..."

  for entry in "${chunks[@]}"; do
    if [[ "$entry" == MISSING:* ]]; then
      # Parse: MISSING:ht_schema.ht_name|range_start|range_end|src_chunk_fqn
      local payload="${entry#MISSING:}"
      local ht_table="${payload%%|*}";  payload="${payload#*|}"
      local range_start="${payload%%|*}"; payload="${payload#*|}"
      local range_end="${payload%%|*}";   payload="${payload#*|}"
      local src_fqn="$payload"

      info "  ${src_fqn} — missing on TARGET, creating empty chunk..."

      local new_chunk
      new_chunk=$(create_missing_chunk "$source" "$target" "$ht_table" "$range_start" "$range_end") || true

      if [[ -n "$new_chunk" ]]; then
        # Clean subscription_rel for the new chunk so livesync syncs it
        local new_schema="${new_chunk%%.*}"
        local new_name="${new_chunk#*.}"
        psql "$target" -tAX -c "
          DELETE FROM _ts_live_sync.subscription_rel
          WHERE subname = '${subscription}'
            AND schemaname = '${new_schema}'
            AND tablename = '${new_name}';
        " 2>/dev/null || true
        created=$((created + 1))
      else
        warn "  Could not create chunk for ${src_fqn} — may need full-table reconcile (--full-table)"
      fi
      continue
    fi

    # Parse: tgt_fqn|src_fqn
    local tgt_fqn="${entry%%|*}"
    local src_fqn="${entry#*|}"
    local src_schema="${src_fqn%%.*}"
    local src_name="${src_fqn#*.}"

    info "  Truncating TARGET chunk ${tgt_fqn}..."
    psql "$target" -c "TRUNCATE ${tgt_fqn};" > /dev/null 2>&1 || warn "  Could not truncate ${tgt_fqn}"

    # subscription_rel stores SOURCE chunk names, not TARGET names.
    # Reset state to 'i' (init) so livesync re-syncs this chunk.
    local updated
    updated=$(psql "$target" -tAX -c "
      UPDATE _ts_live_sync.subscription_rel
      SET state = 'i', lsn = '0/0', rows_copied = 0, bytes_copied = 0
      WHERE subname = '${subscription}'
        AND schemaname = '${src_schema}'
        AND tablename = '${src_name}';
    " 2>/dev/null) || warn "  Could not reset state for ${src_fqn}"
    info "  Reset subscription state for ${src_fqn} (${updated:-UPDATE 0})"
    dropped=$((dropped + 1))
  done

  ok "Chunk reconciliation complete (${dropped} dropped, ${created} created — livesync will re-sync)"
}

# ─── Data verification ─────────────────────────────────────────────────────
# List all tables in the given schemas as schema.table, one per line
list_tables() {
  local connstr="$1"
  shift
  local schemas=("$@")

  # Build SQL array literal: ARRAY['s1','s2']
  local arr="ARRAY["
  local first=true
  for s in "${schemas[@]}"; do
    if [[ "$first" == "true" ]]; then first=false; else arr+=","; fi
    arr+="'${s}'"
  done
  arr+="]"

  psql "$connstr" -tAX -c \
    "SELECT schemaname || '.' || tablename FROM pg_tables WHERE schemaname = ANY(${arr}) ORDER BY schemaname, tablename;"
}

# Get row count for a single table
get_row_count() {
  local connstr="$1" table="$2"
  psql "$connstr" -tAX -c "SELECT count(*) FROM ${table};"
}

# Compute a checksum for a table: hash each row, sort, then aggregate
# This is order-independent so it works across source/target with different physical order
get_table_checksum() {
  local connstr="$1" table="$2"
  psql "$connstr" -tAX -c \
    "SELECT COALESCE(md5(string_agg(row_hash, '' ORDER BY row_hash)), 'empty') FROM (SELECT md5(t::text) AS row_hash FROM ${table} t) sub;"
}

# Format a number with thousand separators
format_number() {
  local n="$1"
  # Use printf with locale if available, otherwise plain number
  printf "%'d" "$n" 2>/dev/null || echo "$n"
}

# Wait for livesync to finish syncing, then run verify
# Sum row counts on TARGET across the relations still in non-'r' state.
# Used as a progress signal: a hypertable parent in 'finalize' might keep the
# pending count at 1 for minutes while chunk data is actively flowing in —
# row totals catch that, the relation count alone doesn't.
_pending_target_rows() {
  local target="$1" subscription="$2"

  # Materialise the (schema, table) list once so we can build a single SQL
  # batch. Empty list → 0.
  local pairs
  pairs=$(psql "$target" -tAX -F'|' -c "
    SELECT format('%I.%I', schemaname, tablename)
    FROM _ts_live_sync.subscription_rel
    WHERE subname = '${subscription}' AND state != 'r';
  " 2>/dev/null) || pairs=""

  if [[ -z "$pairs" ]]; then
    echo "0"
    return
  fi

  # Build "SELECT (SELECT count(*) FROM s.t) + ..." — one round-trip total.
  local sum_expr=""
  while IFS= read -r fqn; do
    [[ -z "$fqn" ]] && continue
    if [[ -z "$sum_expr" ]]; then
      sum_expr="(SELECT count(*) FROM ${fqn})"
    else
      sum_expr="${sum_expr} + (SELECT count(*) FROM ${fqn})"
    fi
  done <<< "$pairs"

  local total
  total=$(psql "$target" -tAX -c "SELECT ${sum_expr};" 2>/dev/null) || total="0"
  echo "${total:-0}"
}

# Usage: wait_and_verify <target> <subscription> <source> <schemas...>
# Returns 0 on success (sync complete + verify ran), non-zero if sync stalled.
wait_and_verify() {
  local target="$1" subscription="$2" source="$3"
  shift 3
  local schemas=("$@")

  info "Waiting for initial sync to complete before verifying..."
  info "Polling livesync status (this may take a while for large tables)..."

  local max_wait="${LIVESYNC_MAX_WAIT:-600}"
  local stuck_threshold="${LIVESYNC_STUCK_THRESHOLD:-300}"
  local elapsed=0
  local interval=10

  # Wait for livesync to register relations in subscription_rel before polling.
  # Without this, we may see 0 pending before chunks are even registered.
  local reg_wait=0
  local reg_max=60
  info "  Waiting for livesync to register relations..."
  while (( reg_wait < reg_max )); do
    local total
    total=$(psql "$target" -tAX -c "
      SELECT count(*) FROM _ts_live_sync.subscription_rel
      WHERE subname = '${subscription}';
    " 2>/dev/null) || total="0"
    if [[ "$total" =~ ^[0-9]+$ ]] && (( total > 0 )); then
      info "  ${total} relation(s) registered, polling for sync completion..."
      break
    fi
    sleep 5
    reg_wait=$((reg_wait + 5))
  done

  # Give livesync a moment to register all chunks (not just the first one)
  sleep 10

  # Progress signal: combine three values that all advance during a healthy sync:
  #   - pending: count of non-'r' relations
  #   - state_breakdown: per-state counts (catches relation transitions like d→f→r)
  #   - target_rows: sum of count(*) on TARGET across non-'r' relations
  # stuck_since only accumulates when ALL THREE are unchanged from the previous tick.
  local prev_pending="" prev_state_breakdown="" prev_target_rows=""
  local stuck_since=0

  while (( elapsed < max_wait )); do
    local pending
    pending=$(psql "$target" -tAX -c "
      SELECT count(*) FROM _ts_live_sync.subscription_rel
      WHERE subname = '${subscription}' AND state != 'r';
    " 2>/dev/null) || pending="?"
    if [[ "$pending" == "0" ]]; then
      ok "Initial sync complete"
      verify_data "$source" "$target" "false" "0" "${schemas[@]}"
      return 0
    fi

    # Per-state breakdown — used both as progress signal and human-readable status.
    local state_breakdown
    state_breakdown=$(psql "$target" -tAX -c "
      SELECT string_agg(state || ':' || c, ',' ORDER BY state)
      FROM (
        SELECT state, count(*) AS c
        FROM _ts_live_sync.subscription_rel
        WHERE subname = '${subscription}' AND state != 'r'
        GROUP BY state
      ) s;
    " 2>/dev/null) || state_breakdown=""

    # Row total across non-'r' relations on TARGET.
    local target_rows
    target_rows=$(_pending_target_rows "$target" "$subscription")

    # Did anything change since the last tick?
    if [[ "$pending" == "$prev_pending" \
       && "$state_breakdown" == "$prev_state_breakdown" \
       && "$target_rows" == "$prev_target_rows" ]]; then
      stuck_since=$((stuck_since + interval))
    else
      stuck_since=0
      prev_pending="$pending"
      prev_state_breakdown="$state_breakdown"
      prev_target_rows="$target_rows"
    fi

    # Status line: include row total so users can see data flowing even when
    # the relation count is constant (the bug this fix addresses).
    info "  ${pending} relation(s) still syncing — TARGET rows: ${target_rows} (${elapsed}s elapsed)"

    # Detailed state breakdown every 60s of unchanged progress.
    if (( stuck_since > 0 && stuck_since % 60 == 0 )); then
      warn "  No progress for ${stuck_since}s — pending=${pending}, target_rows=${target_rows}"
      psql "$target" -tAX -c "
        SELECT '      ' ||
          CASE state
            WHEN 'i' THEN 'initial copy'
            WHEN 'd' THEN 'data copy'
            WHEN 's' THEN 'sync'
            WHEN 'f' THEN 'finalize'
            ELSE state
          END || ': ' || count(*)
        FROM _ts_live_sync.subscription_rel
        WHERE subname = '${subscription}' AND state != 'r'
        GROUP BY state ORDER BY count(*) DESC;
      " 2>/dev/null || true
    fi

    # Genuinely stuck — bail out without running verify, and surface the
    # offending relations so the user has a starting point.
    if (( stuck_since >= stuck_threshold )); then
      err "Sync has not progressed for ${stuck_threshold}s. Skipping data verification."
      err "  Pending relations:"
      psql "$target" -tAX -c "
        SELECT '    ' || schemaname || '.' || tablename || ' (' ||
          CASE state
            WHEN 'i' THEN 'initial copy'
            WHEN 'd' THEN 'data copy'
            WHEN 's' THEN 'sync'
            WHEN 'f' THEN 'finalize'
            ELSE state
          END ||
          COALESCE(', error: ' || left(last_error, 200), '') || ')'
        FROM _ts_live_sync.subscription_rel
        WHERE subname = '${subscription}' AND state != 'r'
        ORDER BY schemaname, tablename
        LIMIT 20;
      " 2>/dev/null || true
      err "  Investigate with:"
      err "    ./livesync.sh logs --errors"
      err "    ./livesync.sh status"
      err "  Tune the wait window with LIVESYNC_MAX_WAIT (default 600s) and"
      err "  LIVESYNC_STUCK_THRESHOLD (default 300s) if your tables genuinely"
      err "  take longer to copy."
      return 1
    fi

    sleep "$interval"
    elapsed=$((elapsed + interval))
  done

  err "Timed out waiting for sync after ${max_wait}s. Skipping data verification."
  err "  Re-run with a larger LIVESYNC_MAX_WAIT or investigate via './livesync.sh logs --errors'."
  return 1
}

# Drop subscription on TARGET (so livesync can recreate it cleanly)
# Livesync may use a prefixed name, so we search pg_subscription dynamically
drop_subscription() {
  local target="$1" subscription="$2"
  local actual_sub
  actual_sub=$(psql "$target" -tAX -c \
    "SELECT subname FROM pg_subscription WHERE subname LIKE '%${subscription}%' LIMIT 1;") || true
  if [[ -n "$actual_sub" ]]; then
    info "Dropping subscription '${actual_sub}' on TARGET..."
    psql "$target" -c "DROP SUBSCRIPTION IF EXISTS \"${actual_sub}\";" 2>&1
  else
    info "No PostgreSQL subscription found matching '${subscription}' on TARGET (livesync manages replication internally)"
  fi
}

# Clean livesync internal state for specific tables on TARGET so it re-copies them.
# The replication slot on SOURCE is kept — livesync reconnects at its current LSN
# and only re-does initial copy for the tables whose state rows are missing.
# For hypertables, this also removes all associated chunk rows (via parent_rrelid).
clean_livesync_state() {
  local target="$1" subscription="$2"
  shift 2
  local tables=("$@")

  info "Cleaning livesync internal state for ${#tables[@]} table(s) on TARGET..."
  for table in "${tables[@]}"; do
    local schema="${table%%.*}"
    local relname="${table#*.}"
    # Delete the table row and any chunk rows that reference it (hypertables)
    local deleted
    deleted=$(psql "$target" -tAX -c "
      WITH parent AS (
        SELECT rrelid FROM _ts_live_sync.subscription_rel
        WHERE subname = '${subscription}'
          AND schemaname = '${schema}'
          AND tablename = '${relname}'
      )
      DELETE FROM _ts_live_sync.subscription_rel
      WHERE subname = '${subscription}'
        AND (
          (schemaname = '${schema}' AND tablename = '${relname}')
          OR parent_rrelid IN (SELECT rrelid FROM parent)
        )
      RETURNING tablename;
    " 2>&1) || warn "Could not clean state for '${table}'"
    local count
    count=$(echo "$deleted" | grep -c '.' 2>/dev/null) || count=0
    info "  Cleared ${count} row(s) for ${table} (including chunks)"
  done
}

# Truncate specified tables on TARGET
truncate_tables() {
  local target="$1"
  shift
  local tables=("$@")

  local table_list
  table_list=$(IFS=','; echo "${tables[*]}")
  table_list="${table_list//,/, }"

  info "Truncating ${#tables[@]} table(s) on TARGET..."
  local csv
  csv=$(IFS=','; echo "${tables[*]}")
  psql "$target" -v ON_ERROR_STOP=1 -c "TRUNCATE ${csv};" 2>&1
}

# Verify data consistency between SOURCE and TARGET
# Populates global MISMATCHED_TABLES=() array with schema.table names that differ
MISMATCHED_TABLES=()

verify_data() {
  local source="$1" target="$2" do_checksum="$3" checksum_max_rows="$4"
  shift 4
  local schemas=("$@")

  MISMATCHED_TABLES=()

  local schemas_display
  schemas_display=$(IFS=','; echo "${schemas[*]}")
  schemas_display="${schemas_display//,/, }"

  info "Listing tables in schema(s): ${schemas_display} ..."

  local tables
  tables=$(list_tables "$source" "${schemas[@]}")

  if [[ -z "$tables" ]]; then
    warn "No tables found in the specified schema(s) on SOURCE"
    return 0
  fi

  local table_count
  table_count=$(echo "$tables" | wc -l | tr -d ' ')
  info "Found ${table_count} table(s) to verify"


  # Print header
  if [[ "$do_checksum" == "true" ]]; then
    printf "  %-45s %15s %15s %10s %s\n" "TABLE" "SOURCE" "TARGET" "DIFF" "CHECKSUM (md5)"
    printf "  %-45s %15s %15s %10s %s\n" \
      "─────────────────────────────────────────────" \
      "───────────────" "───────────────" "──────────" "──────────────────────────────────"
  else
    printf "  %-45s %15s %15s %10s\n" "TABLE" "SOURCE" "TARGET" "DIFF"
    printf "  %-45s %15s %15s %10s\n" \
      "─────────────────────────────────────────────" \
      "───────────────" "───────────────" "──────────"
  fi

  local mismatches=0
  local checksum_mismatches=0
  local total=0

  while IFS= read -r table; do
    [[ -z "$table" ]] && continue
    total=$((total + 1))

    local src_count tgt_count
    src_count=$(get_row_count "$source" "$table" 2>/dev/null) || src_count="ERROR"
    tgt_count=$(get_row_count "$target" "$table" 2>/dev/null) || tgt_count="ERROR"

    local diff_str=""
    local count_status=""
    if [[ "$src_count" == "ERROR" || "$tgt_count" == "ERROR" ]]; then
      diff_str="ERR"
      count_status="err"
      mismatches=$((mismatches + 1))
      MISMATCHED_TABLES+=("$table")
    else
      local diff=$((tgt_count - src_count))
      if [[ $diff -eq 0 ]]; then
        diff_str="0"
        count_status="ok"
      elif [[ $diff -gt 0 ]]; then
        diff_str="+${diff}"
        count_status="mismatch"
        mismatches=$((mismatches + 1))
        MISMATCHED_TABLES+=("$table")
      else
        diff_str="${diff}"
        count_status="mismatch"
        mismatches=$((mismatches + 1))
        MISMATCHED_TABLES+=("$table")
      fi
    fi

    # Checksum (if enabled and table is small enough)
    local cksum_str=""
    if [[ "$do_checksum" == "true" ]]; then
      if [[ "$src_count" == "ERROR" || "$tgt_count" == "ERROR" ]]; then
        cksum_str="SKIP"
      elif [[ $src_count -gt $checksum_max_rows ]]; then
        cksum_str="SKIP (>${checksum_max_rows} rows)"
      elif [[ $src_count -eq 0 ]]; then
        cksum_str="empty"
      else
        local src_cksum tgt_cksum
        src_cksum=$(get_table_checksum "$source" "$table" 2>/dev/null) || src_cksum="ERROR"
        tgt_cksum=$(get_table_checksum "$target" "$table" 2>/dev/null) || tgt_cksum="ERROR"

        if [[ "$src_cksum" == "ERROR" || "$tgt_cksum" == "ERROR" ]]; then
          cksum_str="ERROR"
          checksum_mismatches=$((checksum_mismatches + 1))
        elif [[ "$src_cksum" == "$tgt_cksum" ]]; then
          cksum_str="${src_cksum}"
        else
          cksum_str="SRC:${src_cksum} TGT:${tgt_cksum}"
          checksum_mismatches=$((checksum_mismatches + 1))
          # Add to mismatched list if not already there (count may have matched)
          local already=false
          for mt in "${MISMATCHED_TABLES[@]}"; do
            [[ "$mt" == "$table" ]] && already=true && break
          done
          [[ "$already" == "false" ]] && MISMATCHED_TABLES+=("$table")
        fi
      fi
    fi

    # Format output — pad plain text first, then wrap with color
    local src_fmt tgt_fmt
    src_fmt=$(format_number "$src_count")
    tgt_fmt=$(format_number "$tgt_count")

    # Right-pad diff_str to 10 chars, then wrap with color
    local diff_padded diff_colored
    diff_padded=$(printf "%10s" "$diff_str")
    if [[ "$count_status" == "ok" ]]; then
      diff_colored="${GREEN}${diff_padded}${NC}"
    else
      diff_colored="${RED}${diff_padded}${NC}"
    fi

    if [[ "$do_checksum" == "true" ]]; then
      # Left-pad cksum_str, then wrap with color
      local cksum_colored
      case "$cksum_str" in
        SRC:*)  cksum_colored="${RED}${cksum_str}${NC}" ;;
        ERROR)  cksum_colored="${RED}${cksum_str}${NC}" ;;
        SKIP*)  cksum_colored="${YELLOW}${cksum_str}${NC}" ;;
        empty)  cksum_colored="${YELLOW}${cksum_str}${NC}" ;;
        *)      cksum_colored="${GREEN}${cksum_str}${NC}" ;;
      esac
      printf "  %-45s %15s %15s %b %b\n" "$table" "$src_fmt" "$tgt_fmt" "$diff_colored" "$cksum_colored"
    else
      printf "  %-45s %15s %15s %b\n" "$table" "$src_fmt" "$tgt_fmt" "$diff_colored"
    fi

  done <<< "$tables"

  # Summary

  local total_issues=$((mismatches + checksum_mismatches))
  if [[ $total_issues -eq 0 ]]; then
    ok "All ${total} tables and chunks verified — data is now consistent"
    return 0
  else
    err "${mismatches} row count mismatch(es), ${checksum_mismatches} checksum mismatch(es) out of ${total} table(s)"
    return 1
  fi
}

# ─── Command: verify ──────────────────────────────────────────────────────
cmd_verify() {
  local env_file="$DEFAULT_ENV_FILE"
  local do_checksum=false
  local checksum_max_rows=1000000

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file)           env_file="$2";          shift 2 ;;
      --checksum)           do_checksum=true;        shift ;;
      --checksum-max-rows)  checksum_max_rows="$2";  shift 2 ;;
      -h|--help)            usage ;;
      *)                    die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"


  info "=========================================="
  info "  Live-Sync Data Verification"
  info "=========================================="

  info "SOURCE: $(mask_uri "$SOURCE")"
  info "TARGET: $(mask_uri "$TARGET")"
  if [[ "$do_checksum" == "true" ]]; then
    info "Checksum: enabled (max ${checksum_max_rows} rows per table)"
  else
    info "Checksum: disabled (use --checksum to enable)"
  fi


  verify_data "$SOURCE" "$TARGET" "$do_checksum" "$checksum_max_rows" "${SCHEMAS[@]}"
}

# ─── Command: reconcile ────────────────────────────────────────────────────
cmd_reconcile() {
  local env_file="$DEFAULT_ENV_FILE"
  local do_checksum=false
  local checksum_max_rows=1000000
  local specific_tables=()
  local reconcile_all=false
  local dry_run=false
  local no_restart=false
  local skip_confirm=false
  local full_table=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file)           env_file="$2";            shift 2 ;;
      --checksum)           do_checksum=true;          shift ;;
      --checksum-max-rows)  checksum_max_rows="$2";    shift 2 ;;
      --table)              specific_tables+=("$2");   shift 2 ;;
      --all)                reconcile_all=true;         shift ;;
      --full-table)         full_table=true;            shift ;;
      --dry-run)            dry_run=true;               shift ;;
      --no-restart)         no_restart=true;            shift ;;
      --yes|-y)             skip_confirm=true;          shift ;;
      -h|--help)            usage ;;
      *)                    die "Unknown option: $1" ;;
    esac
  done

  # --table and --all are mutually exclusive
  if [[ ${#specific_tables[@]} -gt 0 && "$reconcile_all" == "true" ]]; then
    die "--table and --all are mutually exclusive"
  fi

  load_env_file "$env_file"

  # Banner

  if [[ "$dry_run" == "true" ]]; then
    info "=========================================="
    info "  Live-Sync Reconciliation (DRY RUN)"
    info "=========================================="
  else
    info "=========================================="
    info "  Live-Sync Reconciliation"
    info "=========================================="
  fi

  info "SOURCE: $(mask_uri "$SOURCE")"
  info "TARGET: $(mask_uri "$TARGET")"


  # Pre-flight: check hypertable compatibility
  check_hypertable_compat "$SOURCE" "$TARGET" "${SCHEMAS[@]}"


  # Determine tables to reconcile
  local tables_to_reconcile=()

  if [[ ${#specific_tables[@]} -gt 0 ]]; then
    # Validate each table exists on SOURCE
    for t in "${specific_tables[@]}"; do
      local count
      count=$(psql "$SOURCE" -tAX -c \
        "SELECT count(*) FROM pg_tables WHERE schemaname || '.' || tablename = '${t}';") \
        || die "Cannot reach SOURCE database"
      if [[ "$count" -eq 0 ]]; then
        die "Table '${t}' not found on SOURCE"
      fi
    done
    tables_to_reconcile=("${specific_tables[@]}")

  elif [[ "$reconcile_all" == "true" ]]; then
    local all_tables
    all_tables=$(list_tables "$SOURCE" "${SCHEMAS[@]}")
    if [[ -z "$all_tables" ]]; then
      warn "No tables found in specified schema(s)"
      return 0
    fi
    while IFS= read -r t; do
      [[ -n "$t" ]] && tables_to_reconcile+=("$t")
    done <<< "$all_tables"

  else
    # Run verify to find mismatches
    info "Running verification to identify mismatched tables..."
  
    MISMATCHED_TABLES=()
    verify_data "$SOURCE" "$TARGET" "$do_checksum" "$checksum_max_rows" "${SCHEMAS[@]}" || true
  

    if [[ ${#MISMATCHED_TABLES[@]} -eq 0 ]]; then
      ok "All tables are consistent — nothing to reconcile"
      return 0
    fi
    tables_to_reconcile=("${MISMATCHED_TABLES[@]}")
  fi

  # Detect if SOURCE has TimescaleDB (for chunk-level reconcile)
  local src_has_tsdb=false
  local tsdb_check
  tsdb_check=$(psql "$SOURCE" -tAX -c \
    "SELECT count(*) FROM pg_extension WHERE extname = 'timescaledb';" 2>/dev/null) || tsdb_check="0"
  if [[ "$tsdb_check" -gt 0 ]]; then
    src_has_tsdb=true
  fi

  # Classify tables: split into regular tables and hypertable chunks
  local regular_tables=()
  local hypertable_tables=()         # hypertables that need chunk-level reconcile
  local all_chunks_to_reconcile=()   # specific chunks to drop

  local table_count=${#tables_to_reconcile[@]}
  info "Analyzing ${table_count} table(s) to reconcile..."


  for t in "${tables_to_reconcile[@]}"; do
    local src_rc tgt_rc
    src_rc=$(get_row_count "$SOURCE" "$t" 2>/dev/null) || src_rc="?"
    tgt_rc=$(get_row_count "$TARGET" "$t" 2>/dev/null) || tgt_rc="?"

    if [[ "$src_has_tsdb" == "true" && "$full_table" != "true" ]] && is_hypertable "$SOURCE" "$t"; then
      info "  ${t}  (hypertable, SOURCE: ${src_rc}, TARGET: ${tgt_rc}) — drilling down to chunks..."
      find_mismatched_chunks "$SOURCE" "$TARGET" "$t" "$do_checksum" "$checksum_max_rows"
      if [[ ${#MISMATCHED_CHUNKS[@]} -gt 0 ]]; then
        hypertable_tables+=("$t")
        for c in "${MISMATCHED_CHUNKS[@]}"; do
          all_chunks_to_reconcile+=("$c")
        done
      else
        info "  ${t}  — all chunks match, skipping"
      fi
    else
      info "  ${t}  (regular table, SOURCE: ${src_rc}, TARGET: ${tgt_rc})"
      regular_tables+=("$t")
    fi
  done


  # Check if there's anything to do
  if [[ ${#regular_tables[@]} -eq 0 && ${#all_chunks_to_reconcile[@]} -eq 0 ]]; then
    ok "No mismatches found at chunk level — nothing to reconcile"
    return 0
  fi

  # Show plan
  info "Reconcile plan:"
  if [[ ${#regular_tables[@]} -gt 0 ]]; then
    info "  Regular tables to truncate and re-sync: ${#regular_tables[@]}"
    for t in "${regular_tables[@]}"; do
      echo "    - ${t}"
    done
  fi
  if [[ ${#all_chunks_to_reconcile[@]} -gt 0 ]]; then
    info "  Hypertable chunks to drop and re-sync: ${#all_chunks_to_reconcile[@]}"
    for c in "${all_chunks_to_reconcile[@]}"; do
      echo "    - ${c}"
    done
  fi


  # Dry-run exit
  if [[ "$dry_run" == "true" ]]; then
    info "[dry-run] Would stop livesync container"
    if [[ ${#regular_tables[@]} -gt 0 ]]; then
      info "[dry-run] Would clean state and truncate ${#regular_tables[@]} regular table(s)"
    fi
    if [[ ${#all_chunks_to_reconcile[@]} -gt 0 ]]; then
      info "[dry-run] Would drop ${#all_chunks_to_reconcile[@]} chunk(s) and clean their state"
    fi
    info "[dry-run] Would restart livesync container"
    return 0
  fi

  # Confirmation
  if [[ "$skip_confirm" != "true" ]]; then
    if [[ ${#all_chunks_to_reconcile[@]} -gt 0 ]]; then
      printf "%b" "${YELLOW}This will DROP ${#all_chunks_to_reconcile[@]} chunk(s) and TRUNCATE ${#regular_tables[@]} regular table(s) on TARGET.${NC}\n"
    else
      printf "%b" "${YELLOW}This will TRUNCATE ${#regular_tables[@]} table(s) on TARGET and restart livesync.${NC}\n"
    fi
    printf "%b" "${YELLOW}Livesync will re-copy only the affected data. Other tables/chunks remain untouched.${NC}\n"
    read -rp "Continue? (y/N) " confirm
    if [[ ! "$confirm" =~ ^[Yy] ]]; then
      info "Aborted"
      return 0
    fi
  fi


  # Step 1: Stop livesync container
  stop_container


  # Step 2: Reconcile regular tables (existing behavior)
  if [[ ${#regular_tables[@]} -gt 0 ]]; then
    clean_livesync_state "$TARGET" "$SUBSCRIPTION" "${regular_tables[@]}"
    if ! truncate_tables "$TARGET" "${regular_tables[@]}"; then
      err "Failed to truncate tables on TARGET."
      err "This may be due to foreign key constraints. Try using --all to reconcile all tables,"
      err "or include the referencing tables with --table."
      return 1
    fi
    ok "Regular tables truncated successfully"
  
  fi

  # Step 3: Reconcile hypertable chunks (drop + clean state)
  if [[ ${#all_chunks_to_reconcile[@]} -gt 0 ]]; then
    reconcile_chunks "$SOURCE" "$TARGET" "$SUBSCRIPTION" "${all_chunks_to_reconcile[@]}"
  
  fi

  # Step 4: Restart livesync container
  local total_affected=$(( ${#regular_tables[@]} + ${#all_chunks_to_reconcile[@]} ))
  if [[ "$no_restart" != "true" ]]; then
    info "Restarting livesync container (will re-sync ${total_affected} table(s)/chunk(s))..."
    start_container "$LIVESYNC_IMAGE" "$PUBLICATION" "$SUBSCRIPTION" "$SOURCE" "$TARGET"
  

    # Step 5: Wait for sync and verify
    wait_and_verify "$TARGET" "$SUBSCRIPTION" "$SOURCE" "${SCHEMAS[@]}"
  else
    info "Skipping container restart (--no-restart). Start manually with:"
    info "  ./livesync.sh start"
  
  fi

  ok "Reconciliation complete!"
}

# ─── Command: update-check ─────────────────────────────────────────────────
cmd_update_check() {
  local env_file="$DEFAULT_ENV_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file) env_file="$2"; shift 2 ;;
      -h|--help)  usage ;;
      *)          die "Unknown option: $1" ;;
    esac
  done

  # Load saved repo/tag values if env file exists, otherwise use defaults
  if [[ -f "$env_file" ]]; then
    load_env_file "$env_file"
  else
    LIVESYNC_REPO="$DEFAULT_LIVESYNC_REPO"
    LIVESYNC_TAG="$DEFAULT_LIVESYNC_TAG"
    PG_REPO="$DEFAULT_PG_REPO"
    PG_TAG="$DEFAULT_PG_TAG"
  fi

  check_image_updates
}

# ─── Command: apply-indexes ────────────────────────────────────────────────
cmd_apply_indexes() {
  local env_file="$DEFAULT_ENV_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file) env_file="$2"; shift 2 ;;
      -h|--help)  usage ;;
      *)          die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"

  local dump_file="${DUMP_DIR}/schemas-post-data.sql"
  if [[ -f "$dump_file" ]]; then
    info "Applying cached post-data DDL from ${dump_file}..."
    psql "$TARGET" -c "SELECT timescaledb_pre_restore();" > /dev/null 2>&1 || true
    psql "$TARGET" -v ON_ERROR_STOP=0 -f "$dump_file" > /dev/null 2>&1
    psql "$TARGET" -c "SELECT timescaledb_post_restore();" > /dev/null 2>&1 || true
    ok "Indexes, constraints, and triggers applied to TARGET"
  else
    info "No cached post-data dump found. Dumping from SOURCE and applying..."
    sync_schema_post_data "$SOURCE" "$TARGET" "${SCHEMAS[@]}"
  fi
}

# ─── Command: refresh-publication ──────────────────────────────────────────
# Wraps `live-sync refresh-publication` so changes from
# ALTER PUBLICATION … ADD/DROP TABLE are picked up without restarting the
# main container.
cmd_refresh_publication() {
  local env_file="$DEFAULT_ENV_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file) env_file="$2"; shift 2 ;;
      -h|--help)  usage ;;
      *)          die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"

  info "Running live-sync refresh-publication for subscription '${SUBSCRIPTION}'..."
  if ! docker run --rm \
      --name "${CONTAINER_NAME}-refresh-publication" \
      --network host \
      "$LIVESYNC_IMAGE" refresh-publication \
      --subscription "$SUBSCRIPTION" \
      --source "$SOURCE" \
      --target "$TARGET" 2>&1; then
    die "live-sync refresh-publication failed"
  fi
  ok "Publication refresh complete"
}

# ─── Cutover helpers ────────────────────────────────────────────────────────

# Convert a pretty size like "1MB", "512kB", "2GB" to bytes. Returns the input
# unchanged if it's already a plain integer. Case-insensitive.
to_bytes() {
  local v="$1"
  if [[ "$v" =~ ^[0-9]+$ ]]; then
    echo "$v"
    return
  fi
  local num unit
  num=$(echo "$v" | sed -E 's/[^0-9].*$//')
  unit=$(echo "$v" | sed -E 's/^[0-9]+//' | tr '[:upper:]' '[:lower:]')
  case "$unit" in
    b|"")    echo "$num" ;;
    kb|k)    echo "$((num * 1024))" ;;
    mb|m)    echo "$((num * 1024 * 1024))" ;;
    gb|g)    echo "$((num * 1024 * 1024 * 1024))" ;;
    *)       die "Unrecognized size unit in '${v}' (expected B, kB, MB, GB)" ;;
  esac
}

# Read current replication lag in bytes from SOURCE. Returns "" if no live_sync slot.
get_replication_lag_bytes() {
  local source="$1"
  psql "$source" -tAX -c "
    SELECT (pg_current_wal_flush_lsn() - confirmed_flush_lsn)::bigint
    FROM pg_replication_slots
    WHERE slot_name LIKE 'live_sync_%' AND slot_type = 'logical'
    ORDER BY 1 DESC
    LIMIT 1;
  " 2>/dev/null
}

# ─── Command: cutover ──────────────────────────────────────────────────────
cmd_cutover() {
  local env_file="$DEFAULT_ENV_FILE"
  local lag_threshold="1MB"
  local max_wait=600
  local skip_lag_wait=false
  local skip_confirm=false
  local skip_identity_restore=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file)               env_file="$2";              shift 2 ;;
      --lag-threshold)          lag_threshold="$2";         shift 2 ;;
      --max-wait)               max_wait="$2";              shift 2 ;;
      --skip-lag-wait)          skip_lag_wait=true;         shift ;;
      --skip-identity-restore)  skip_identity_restore=true; shift ;;
      --yes|-y)                 skip_confirm=true;          shift ;;
      -h|--help)                usage ;;
      *)                        die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"

  info "=========================================="
  info "  Live-Sync Cutover"
  info "=========================================="
  info "SOURCE:        $(mask_uri "$SOURCE")"
  info "TARGET:        $(mask_uri "$TARGET")"
  info "SUBSCRIPTION:  ${SUBSCRIPTION}"
  info "LAG THRESHOLD: ${lag_threshold}"
  info "MAX WAIT:      ${max_wait}s"

  if [[ "$skip_confirm" != "true" ]]; then
    printf "%b" "${YELLOW}Cutover will reset sequences on TARGET and stop the livesync container.${NC}\n"
    printf "%b" "${YELLOW}Stop application writes to SOURCE before continuing.${NC}\n"
    read -rp "Continue? (y/N) " confirm
    if [[ ! "$confirm" =~ ^[Yy] ]]; then
      info "Aborted"
      return 0
    fi
  fi

  # Step 1: Lag watch
  if [[ "$skip_lag_wait" == "true" ]]; then
    info "Skipping lag wait (--skip-lag-wait)"
  else
    local threshold_bytes
    threshold_bytes=$(to_bytes "$lag_threshold")
    info "Waiting for replication lag to drop below ${lag_threshold} (${threshold_bytes} bytes)..."

    local elapsed=0
    local interval=5
    while :; do
      local lag
      lag=$(get_replication_lag_bytes "$SOURCE")
      if [[ -z "$lag" ]]; then
        warn "No live_sync_* logical replication slot found on SOURCE — skipping lag wait"
        break
      fi
      if [[ "$lag" -le "$threshold_bytes" ]]; then
        ok "Replication lag is ${lag} bytes (threshold ${threshold_bytes})"
        break
      fi
      if [[ "$elapsed" -ge "$max_wait" ]]; then
        die "Replication lag still ${lag} bytes after ${max_wait}s — aborting cutover. Re-run with a larger --max-wait or --skip-lag-wait."
      fi
      info "  lag=${lag} bytes  elapsed=${elapsed}s — sleeping ${interval}s"
      sleep "$interval"
      elapsed=$((elapsed + interval))
    done
  fi

  # Step 2: Sequence reset via live-sync copy-sequences
  info "Running live-sync copy-sequences to advance sequences on TARGET..."
  if ! docker run --rm \
      --name "${CONTAINER_NAME}-copy-sequences" \
      --network host \
      "$LIVESYNC_IMAGE" copy-sequences \
      --subscription "$SUBSCRIPTION" \
      --source "$SOURCE" \
      --target "$TARGET" 2>&1; then
    die "live-sync copy-sequences failed. Sequences NOT reset — aborting before stopping the container."
  fi
  ok "Sequences reset on TARGET"

  # Step 3: Stop livesync container
  stop_container

  # Step 4: Restore GENERATED ALWAYS AS IDENTITY on TARGET (recorded during setup)
  local tsv="${DUMP_DIR}/generated_always.tsv"
  if [[ "$skip_identity_restore" == "true" ]]; then
    info "Skipping GENERATED ALWAYS restore (--skip-identity-restore)"
  elif [[ ! -s "$tsv" ]]; then
    info "No GENERATED ALWAYS columns recorded — nothing to restore"
  else
    info "Restoring GENERATED ALWAYS on TARGET from ${tsv}..."
    local restored=0
    while IFS=$'\t' read -r sch tbl col; do
      [[ -z "$sch" ]] && continue
      local stmt="ALTER TABLE \"${sch}\".\"${tbl}\" ALTER COLUMN \"${col}\" SET GENERATED ALWAYS;"
      if psql "$TARGET" -v ON_ERROR_STOP=1 -c "$stmt" > /dev/null 2>&1; then
        restored=$((restored + 1))
      else
        warn "  Failed: ${stmt}"
      fi
    done < "$tsv"
    ok "Restored GENERATED ALWAYS on ${restored} column(s) on TARGET"
  fi

  ok "=========================================="
  ok "  Cutover complete!"
  ok "=========================================="
  info "Update your application connection strings to point at TARGET:"
  info "  $(mask_uri "$TARGET")"
}

# ─── Command: cleanup ──────────────────────────────────────────────────────
cmd_cleanup() {
  local env_file="$DEFAULT_ENV_FILE"
  local skip_confirm=false
  local keep_schema=false
  local keep_publication=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env-file)           env_file="$2";          shift 2 ;;
      --keep-schema)        keep_schema=true;       shift ;;
      --keep-publication)   keep_publication=true;   shift ;;
      --yes|-y)             skip_confirm=true;       shift ;;
      -h|--help)            usage ;;
      *)                    die "Unknown option: $1" ;;
    esac
  done

  load_env_file "$env_file"


  info "=========================================="
  info "  Live-Sync Cleanup"
  info "=========================================="

  info "SOURCE: $(mask_uri "$SOURCE")"
  info "TARGET: $(mask_uri "$TARGET")"
  info "SCHEMA(S): $(IFS=','; echo "${SCHEMAS[*]}")"


  info "This will:"
  info "  1. Stop and remove the livesync container"
  info "  2. Run livesync --drop to clean internal state and replication slot"
  if [[ "$keep_schema" != "true" ]]; then
    info "  3. Drop schema(s) on TARGET (CASCADE)"
  else
    info "  3. Keep schema(s) on TARGET (--keep-schema)"
  fi
  if [[ "$keep_publication" != "true" ]]; then
    info "  4. Drop publication '${PUBLICATION}' on SOURCE"
  else
    info "  4. Keep publication on SOURCE (--keep-publication)"
  fi


  if [[ "$skip_confirm" != "true" ]]; then
    printf "%b" "${YELLOW}This is destructive and cannot be undone.${NC}\n"
    read -rp "Continue? (y/N) " confirm
    if [[ ! "$confirm" =~ ^[Yy] ]]; then
      info "Aborted"
      return 0
    fi
  fi


  # Step 1: Stop livesync container
  stop_container


  # Step 2: Run livesync --drop to clean _ts_live_sync catalog and replication slot
  info "Running livesync --drop to clean internal state..."
  docker run --rm \
    --name "${CONTAINER_NAME}-cleanup" \
    --network host \
    "$LIVESYNC_IMAGE" run \
    --publication "$PUBLICATION" \
    --subscription "$SUBSCRIPTION" \
    --source "$SOURCE" \
    --target "$TARGET" \
    --drop 2>&1 || warn "livesync --drop returned non-zero (may already be clean)"
  ok "Internal state cleaned"


  # Step 3: Drop schema(s) on TARGET
  if [[ "$keep_schema" != "true" ]]; then
    for schema in "${SCHEMAS[@]}"; do
      info "Dropping schema '${schema}' on TARGET (CASCADE)..."
      psql "$TARGET" -c "DROP SCHEMA IF EXISTS ${schema} CASCADE;" 2>&1
    done
    ok "Schema(s) dropped on TARGET"
  else
    info "Keeping schema(s) on TARGET (--keep-schema)"
  fi


  # Step 4: Drop publication on SOURCE
  if [[ "$keep_publication" != "true" ]]; then
    info "Dropping publication '${PUBLICATION}' on SOURCE..."
    psql "$SOURCE" -c "DROP PUBLICATION IF EXISTS ${PUBLICATION};" 2>&1
    ok "Publication dropped on SOURCE"
  else
    info "Keeping publication on SOURCE (--keep-publication)"
  fi


  ok "=========================================="
  ok "  Cleanup complete!"
  ok "=========================================="

  info "To set up again, run:"
  info "  ./livesync.sh setup --source \"\$SOURCE\" --target \"\$TARGET\" --schema <name>"
}

# ─── Main ────────────────────────────────────────────────────────────────────
main() {
  # Parse global options before the subcommand
  local log_file="$DEFAULT_LOG_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --log-file)
        log_file="$2"; shift 2 ;;
      -*)
        # If it looks like --help, handle it; otherwise let subcommand parse it
        if [[ "$1" == "-h" || "$1" == "--help" || "$1" == "help" ]]; then
          usage
        fi
        break
        ;;
      *)
        break
        ;;
    esac
  done

  if [[ $# -eq 0 ]]; then
    usage
  fi

  # Activate logging if a log file was specified
  if [[ -n "$log_file" ]]; then
    setup_logging "$log_file"
    info "Logging to ${log_file}"
  fi

  local command="$1"
  shift

  case "$command" in
    setup)   cmd_setup "$@" ;;
    start)   cmd_start "$@" ;;
    stop)    cmd_stop "$@" ;;
    logs)    cmd_logs "$@" ;;
    status)  cmd_status "$@" ;;
    check)               cmd_check "$@" ;;
    check-connectivity)  cmd_check_connectivity "$@" ;;
    verify)              cmd_verify "$@" ;;
    reconcile)           cmd_reconcile "$@" ;;
    apply-indexes)       cmd_apply_indexes "$@" ;;
    refresh-publication) cmd_refresh_publication "$@" ;;
    cutover)             cmd_cutover "$@" ;;
    cleanup)             cmd_cleanup "$@" ;;
    update-check)   cmd_update_check "$@" ;;
    -h|--help|help) usage ;;
    *)       die "Unknown command: ${command}. Run './livesync.sh --help' for usage." ;;
  esac
}

main "$@"
