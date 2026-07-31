#!/bin/bash
# Helper script to restart PostgreSQL on SOURCE database
# Safe restart with pre/post-restart validation

SOURCE_HOST="130.131.194.46"
SOURCE_USER="postgres"
SOURCE_CONNSTR="postgres://postgres:123@130.131.194.46:5432/fleet_service?sslmode=require"

echo "🔄 PostgreSQL Restart Helper for SOURCE Database"
echo "=================================================="
echo ""
echo "This script will:"
echo "  1. Verify connectivity to SOURCE"
echo "  2. Confirm PostgreSQL is running"
echo "  3. Stop PostgreSQL service"
echo "  4. Wait 5 seconds"
echo "  5. Start PostgreSQL service"
echo "  6. Verify PostgreSQL is back online"
echo ""

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Function to check connectivity
check_connectivity() {
  psql "$SOURCE_CONNSTR" -c "SELECT version();" > /dev/null 2>&1
  return $?
}

# Function to wait for PostgreSQL
wait_for_postgres() {
  local max_attempts=30
  local attempt=0
  
  while [ $attempt -lt $max_attempts ]; do
    if check_connectivity; then
      echo -e "${GREEN}✅ PostgreSQL is online${NC}"
      return 0
    fi
    
    attempt=$((attempt + 1))
    echo "  Waiting for PostgreSQL... ($attempt/$max_attempts)"
    sleep 1
  done
  
  echo -e "${RED}❌ PostgreSQL failed to start${NC}"
  return 1
}

# Pre-restart check
echo "Pre-restart checks..."
if check_connectivity; then
  echo -e "${GREEN}✅ SOURCE connectivity OK${NC}"
else
  echo -e "${RED}❌ Cannot reach SOURCE. Check network/firewall.${NC}"
  exit 1
fi

# Get PostgreSQL version
echo ""
echo "Current PostgreSQL version:"
psql "$SOURCE_CONNSTR" -c "SELECT version();" 2>/dev/null | head -1

# Confirm restart
echo ""
echo -e "${YELLOW}⚠️  Ready to restart PostgreSQL on $SOURCE_HOST${NC}"
read -p "Continue? (yes/no): " confirm

if [ "$confirm" != "yes" ]; then
  echo "Aborted."
  exit 0
fi

# Option 1: SSH Restart (if you have SSH access)
echo ""
echo "Method 1: SSH restart (requires SSH key)"
read -p "Do you have SSH access to $SOURCE_HOST? (yes/no): " has_ssh

if [ "$has_ssh" == "yes" ]; then
  SSH_KEY="${HOME}/.ssh/azure_tiger_data"
  SSH_USER="azureadmin"
  
  if [ -f "$SSH_KEY" ]; then
    echo ""
    echo "🔄 Stopping PostgreSQL via SSH..."
    ssh -i "$SSH_KEY" "$SSH_USER@$SOURCE_HOST" "sudo systemctl stop postgresql"
    
    echo "⏳ Waiting 5 seconds..."
    sleep 5
    
    echo "🔄 Starting PostgreSQL via SSH..."
    ssh -i "$SSH_KEY" "$SSH_USER@$SOURCE_HOST" "sudo systemctl start postgresql"
    
    echo "⏳ Waiting for PostgreSQL to come online..."
    sleep 10
    
    # Post-restart check
    echo "Post-restart checks..."
    if check_connectivity; then
      echo -e "${GREEN}✅ Restart successful!${NC}"
      echo ""
      echo "Current PostgreSQL version:"
      psql "$SOURCE_CONNSTR" -c "SELECT version();" 2>/dev/null | head -1
      exit 0
    else
      echo -e "${RED}❌ Restart failed. Check PostgreSQL logs on $SOURCE_HOST${NC}"
      exit 1
    fi
  else
    echo -e "${RED}SSH key not found at $SSH_KEY${NC}"
    echo "Please provide the path to your SSH key:"
    read -p "SSH key path: " custom_ssh_key
    
    if [ -f "$custom_ssh_key" ]; then
      echo ""
      echo "🔄 Stopping PostgreSQL via SSH..."
      ssh -i "$custom_ssh_key" "$SSH_USER@$SOURCE_HOST" "sudo systemctl stop postgresql"
      
      echo "⏳ Waiting 5 seconds..."
      sleep 5
      
      echo "🔄 Starting PostgreSQL via SSH..."
      ssh -i "$custom_ssh_key" "$SSH_USER@$SOURCE_HOST" "sudo systemctl start postgresql"
      
      echo "⏳ Waiting for PostgreSQL to come online..."
      sleep 10
      
      if check_connectivity; then
        echo -e "${GREEN}✅ Restart successful!${NC}"
        exit 0
      else
        echo -e "${RED}❌ Restart failed${NC}"
        exit 1
      fi
    else
      echo -e "${RED}SSH key not found${NC}"
      exit 1
    fi
  fi
else
  echo ""
  echo "Method 2: Manual restart"
  echo "SSH into your SOURCE machine and run:"
  echo ""
  echo "  ssh -i ~/.ssh/azure_tiger_data azureadmin@$SOURCE_HOST"
  echo "  sudo systemctl stop postgresql"
  echo "  # Wait 5 seconds"
  echo "  sudo systemctl start postgresql"
  echo ""
  echo "Then come back here and I'll verify it's back online."
  echo ""
  read -p "Press ENTER when PostgreSQL has been restarted..."
  
  echo "Verifying PostgreSQL is back online..."
  if wait_for_postgres; then
    echo -e "${GREEN}✅ PostgreSQL restart verified!${NC}"
    exit 0
  else
    echo -e "${RED}❌ PostgreSQL verification failed${NC}"
    exit 1
  fi
fi
