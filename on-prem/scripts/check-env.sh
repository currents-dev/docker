#!/bin/bash
#
# Check for missing environment variables
# Compares .env against .env.example to find variables that may need to be added
#
# Usage:
#   ./scripts/check-env.sh

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ON_PREM_DIR="$SCRIPT_DIR/.."

ENV_FILE="$ON_PREM_DIR/.env"
EXAMPLE_FILE="$ON_PREM_DIR/.env.example"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

if [ ! -f "$ENV_FILE" ]; then
    echo -e "${RED}Error: .env file not found${NC}"
    echo "Run ./scripts/setup.sh first to create your .env file"
    exit 1
fi

if [ ! -f "$EXAMPLE_FILE" ]; then
    echo -e "${RED}Error: .env.example file not found${NC}"
    exit 1
fi

echo "Checking for missing environment variables..."
echo ""

MISSING=()
COMMENTED=()

while IFS= read -r line || [ -n "$line" ]; do
    # Skip comments and empty lines
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "$line" ]] && continue
    
    # Extract variable name (handle lines with or without values)
    var_name=$(echo "$line" | cut -d'=' -f1 | tr -d '[:space:]')
    
    # Skip if empty
    [ -z "$var_name" ] && continue
    
    # Check if variable exists in .env (either set or commented)
    if grep -q "^${var_name}=" "$ENV_FILE" 2>/dev/null; then
        continue
    elif grep -q "^#.*${var_name}=" "$ENV_FILE" 2>/dev/null; then
        COMMENTED+=("$var_name")
    else
        MISSING+=("$var_name")
    fi
done < "$EXAMPLE_FILE"

# =============================================================================
# Check for version discrepancy
# =============================================================================
VERSION_FILE="$ON_PREM_DIR/VERSION"
if [ -f "$VERSION_FILE" ]; then
    expected_version=$(cat "$VERSION_FILE" | tr -d '[:space:]')
    if grep -q "^DC_CURRENTS_IMAGE_TAG=" "$ENV_FILE"; then
        current_tag=$(grep "^DC_CURRENTS_IMAGE_TAG=" "$ENV_FILE" | cut -d'=' -f2 | tr -d '[:space:]')
        if [ -n "$current_tag" ] && [ "$current_tag" != "$expected_version" ]; then
            echo -e "${YELLOW}Note: Version discrepancy detected${NC}"
            echo "  Your .env has DC_CURRENTS_IMAGE_TAG=$current_tag"
            echo "  The VERSION file specifies: $expected_version"
            echo ""
            echo "  To upgrade, update DC_CURRENTS_IMAGE_TAG in your .env file,"
            echo "  then run: docker compose pull && docker compose up -d"
            echo ""
        fi
    fi
fi

# =============================================================================
# Check for corrupted values (e.g., line wrapping from terminal editors)
# =============================================================================
CORRUPTED=()

# Check MONGODB_URI for spaces (indicates line wrapping corruption)
if grep -q "^MONGODB_URI=" "$ENV_FILE"; then
    mongodb_uri=$(grep "^MONGODB_URI=" "$ENV_FILE" | cut -d'=' -f2-)
    if [[ "$mongodb_uri" =~ [[:space:]] ]]; then
        CORRUPTED+=("MONGODB_URI contains spaces - likely corrupted by editor line wrapping")
    fi
    # Check if it looks like it was split across lines (missing expected parts)
    if [[ ! "$mongodb_uri" =~ ^mongodb(\+srv)?:\/\/ ]] || [[ ! "$mongodb_uri" =~ "@" ]]; then
        CORRUPTED+=("MONGODB_URI appears incomplete - may have been split by line wrapping")
    fi
fi

# Check for orphan lines that look like continuation of MONGODB_URI
if grep -qE "^(authSource|replicaSet|mongodb:|27017)" "$ENV_FILE"; then
    CORRUPTED+=("Found orphan lines that may be fragments of a wrapped MONGODB_URI")
fi

if [ ${#CORRUPTED[@]} -gt 0 ]; then
    echo -e "${RED}Corrupted values detected:${NC}"
    for msg in "${CORRUPTED[@]}"; do
        echo -e "  ${RED}!${NC} $msg"
    done
    echo ""
    echo -e "${YELLOW}This usually happens when editing .env with a terminal editor that wraps long lines.${NC}"
    echo "To fix:"
    echo "  1. Delete the corrupted lines from .env"
    echo "  2. Re-edit using: nano -w .env  (the -w flag disables line wrapping)"
    echo "  3. Or copy the original from .env.example: grep 'MONGODB_URI' .env.example"
    echo ""
    exit 1
fi

# =============================================================================
# Check API_SECRET
# =============================================================================
api_secret=$(grep "^API_SECRET=" "$ENV_FILE" | tail -n 1 | cut -d'=' -f2- | tr -d "[:space:]\"'" || true)
if [ "${#api_secret}" -lt 32 ]; then
    echo -e "${RED}API_SECRET must have at least 32 characters${NC}"
    echo "  The api refuses to start with a shorter or empty value. Set it in .env:"
    echo "    API_SECRET=<the output of: openssl rand -hex 32>"
    echo "  The director reads the same value."
    echo ""
    exit 1
fi

# =============================================================================
# Check the credential encryption key
# =============================================================================
credentials_keys=$(grep "^CREDENTIALS_ENCRYPTION_KEYS=" "$ENV_FILE" | tail -n 1 | cut -d'=' -f2- | tr -d '[:space:]"' || true)
if [ -z "$credentials_keys" ]; then
    echo -e "${YELLOW}Warning: CREDENTIALS_ENCRYPTION_KEYS is not set${NC}"
    echo "  Integration credentials are stored as plain text, and the next release"
    echo "  does not start without a key. Add one to .env:"
    echo "    echo \"CREDENTIALS_ENCRYPTION_KEYS=k1:\$(openssl rand -base64 32)\" >> .env"
    echo "  and back it up apart from the database."
    echo ""
else
    IFS=',' read -ra credentials_entries <<< "$credentials_keys"
    credentials_key_ids=" "
    for i in "${!credentials_entries[@]}"; do
        entry="${credentials_entries[$i]}"
        [ -z "$entry" ] && continue
        key="${entry#*:}"
        if [[ "$entry" != *:* ]] || [ -z "${entry%%:*}" ] || \
            [ "$(printf '%s' "$key" | base64 -d 2>/dev/null | wc -c | tr -d ' ')" != "32" ] || \
            [[ "$credentials_key_ids" == *" ${entry%%:*} "* ]]; then
            echo -e "${RED}CREDENTIALS_ENCRYPTION_KEYS entry $i must be <keyId>:<base64 32-byte key>, with an id no other entry uses${NC}"
            echo "  Until it is fixed, saving an integration fails, and so does every"
            echo "  notification that reads an encrypted credential."
            echo ""
            exit 1
        fi
        credentials_key_ids="$credentials_key_ids${entry%%:*} "
    done
fi

if [ ${#MISSING[@]} -eq 0 ] && [ ${#COMMENTED[@]} -eq 0 ]; then
    echo -e "${GREEN}All environment variables are present in .env${NC}"
    exit 0
fi

if [ ${#MISSING[@]} -gt 0 ]; then
    echo -e "${RED}Missing variables (not in .env):${NC}"
    for var in "${MISSING[@]}"; do
        echo "  - $var"
    done
    echo ""
    echo "To add missing variables, copy them from .env.example:"
    echo "  grep 'VARIABLE_NAME' .env.example >> .env"
    echo ""
    # Also show commented variables before exiting if any
    if [ ${#COMMENTED[@]} -gt 0 ]; then
        echo -e "${YELLOW}Commented variables (may need review):${NC}"
        for var in "${COMMENTED[@]}"; do
            echo "  - $var"
        done
        echo ""
    fi
    exit 1
fi

if [ ${#COMMENTED[@]} -gt 0 ]; then
    echo -e "${YELLOW}Commented variables (may need review):${NC}"
    for var in "${COMMENTED[@]}"; do
        echo "  - $var"
    done
    echo ""
fi

exit 0
