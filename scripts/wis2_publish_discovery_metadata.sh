#!/bin/bash
# =================================================================
#
# Terms and Conditions of Use
#
# Unless otherwise noted, computer program source code of this
# distribution is covered under Crown Copyright, Government of
# Canada, and is distributed under the MIT License.
#
# The Canada wordmark and related graphics associated with this
# distribution are protected under trademark law and copyright law.
# No permission is granted to use them outside the parameters of
# the Government of Canada's corporate identity program. For
# more information, see
# https://www.canada.ca/en/treasury-board-secretariat/services/government-communications/federal-identity-program.html
#
# Copyright title to all 3rd party software distributed with this
# software is held by the respective copyright holders as noted in
# those files. Users are asked to read the 3rd Party Licenses
# referenced with those assets.
#
# Copyright (c) 2026 Government of Canada
#
# Permission is hereby granted, free of charge, to any person
# obtaining a copy of this software and associated documentation
# files (the "Software"), to deal in the Software without
# restriction, including without limitation the rights to use,
# copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the
# Software is furnished to do so, subject to the following
# conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
# OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
# HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
# WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
# FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
# OTHER DEALINGS IN THE SOFTWARE.
#
# =================================================================
#
# Publish WOUDC discovery metadata to WIS2 via MQTTS (pywis-pubsub).
#
# Usage:
#   bash wis2_publish_discovery_metadata.sh dev|stage|ops
#
# Per-environment settings come from the caller's environment: load the matching
# env file before running this script, e.g. in cron:
#
#   . ~/path/to/dev.env && bash /path/to/scripts/wis2_publish_discovery_metadata.sh dev
#
# Variables expected from the environment:
#   WDR_SCRIPT_API_URL                    (required)
#   WDR_SCRIPT_BROKER_CONFIG              (required) full path to broker config YAML
#   WDR_SCRIPT_DISCOVERY_LOG_FILE         (required) full path to log file
#   WDR_SCRIPT_PYWIS_PUBSUB_VENV_ACTIVATE (required) full path to venv bin/activate
#   WDR_SCRIPT_EMAIL_FROM                 (required)
#   WDR_SCRIPT_EMAIL_TO                   (required)
#
# Optional, with defaults:
#   WDR_SCRIPT_DISCOVERY_TOPIC            origin/a/wis2/org-woudc/metadata

HOSTNAME=$(hostname)
SCRIPT_NAME="$(basename "$0")"

# --- Validate environment argument ---
usage() {
  echo "Usage: bash $SCRIPT_NAME dev|stage|ops" >&2
  exit 2
}

[[ $# -eq 1 ]] || usage
ENVIRONMENT="$1"
case "$ENVIRONMENT" in
  dev|stage|ops) ;;
  *) echo "Error: invalid environment '$ENVIRONMENT'" >&2; usage ;;
esac

# --- Resolve configurations ---
API_URL="${WDR_SCRIPT_API_URL:-}"
EMAIL_FROM="${WDR_SCRIPT_EMAIL_FROM:-}"
EMAIL_TO="${WDR_SCRIPT_EMAIL_TO:-}"
BROKER_CONFIG="${WDR_SCRIPT_BROKER_CONFIG:-}"
VENV_ACTIVATE="${WDR_SCRIPT_PYWIS_PUBSUB_VENV_ACTIVATE:-}"
TOPIC="${WDR_SCRIPT_DISCOVERY_TOPIC:-origin/a/wis2/org-woudc/metadata}"
LOG_FILE="${WDR_SCRIPT_DISCOVERY_LOG_FILE:-}"

missing=()
[[ -n "$API_URL" ]]       || missing+=("WDR_SCRIPT_API_URL")
[[ -n "$BROKER_CONFIG" ]] || missing+=("WDR_SCRIPT_BROKER_CONFIG")
[[ -n "$LOG_FILE" ]]      || missing+=("WDR_SCRIPT_DISCOVERY_LOG_FILE")
[[ -n "$VENV_ACTIVATE" ]] || missing+=("WDR_SCRIPT_PYWIS_PUBSUB_VENV_ACTIVATE")
[[ -n "$EMAIL_FROM" ]] || missing+=("WDR_SCRIPT_EMAIL_FROM")
[[ -n "$EMAIL_TO" ]]   || missing+=("WDR_SCRIPT_EMAIL_TO")
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "Error: missing required variable(s): ${missing[*]}" >&2
  echo "Load and export the $ENVIRONMENT env file before running this script." >&2
  exit 1
fi

# --- Truncate (empty) the log file at the start of every execution ---
: > "$LOG_FILE" || { echo "Error: cannot write log file $LOG_FILE" >&2; exit 1; }

# Logging function
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"
}

# Function to send error email
send_error_email() {
    local script_log_content
    script_log_content=$(tail -100 "$LOG_FILE" 2>/dev/null || echo "Log file not accessible")

    /usr/sbin/sendmail -t << EOF
From: ${EMAIL_FROM}
To: ${EMAIL_TO}
Subject: WOUDC MQTT discovery_metadata Publish Failed [${ENVIRONMENT}] - ${SCRIPT_NAME} on ${HOSTNAME}
Content-Type: text/html; charset=UTF-8

<html>
<body>
<pre>
<b>ERROR: ${SCRIPT_NAME} (${ENVIRONMENT}) failed on ${HOSTNAME}</b>
Timestamp: $(date '+%Y-%m-%d %H:%M:%S')

==========================================
Script Log (${LOG_FILE}):
==========================================
${script_log_content}
</pre>
</body>
</html>
EOF
}

# Send email on any non-zero exit (only registered once the log/email settings are valid)
on_exit() {
    local rc=$?
    if [[ $rc -ne 0 ]]; then
        send_error_email
    fi
}
trap on_exit EXIT

log "Starting discovery metadata publish for environment: $ENVIRONMENT"
log "API: $API_URL | Topic: $TOPIC | Broker config: $BROKER_CONFIG"

# --- Check if config file exists and is readable ---
if [[ ! -f "$BROKER_CONFIG" ]]; then
  log "Error: Config file $BROKER_CONFIG not found!"
  exit 1
fi
if [[ ! -r "$BROKER_CONFIG" ]]; then
  log "Error: Config file $BROKER_CONFIG is not readable!"
  exit 1
fi

# --- Check if virtual environment exists ---
if [[ ! -f "$VENV_ACTIVATE" ]]; then
  log "Error: Virtual environment activation script $VENV_ACTIVATE not found!"
  exit 1
fi
if [[ ! -r "$VENV_ACTIVATE" ]]; then
  log "Error: Virtual environment activation script $VENV_ACTIVATE is not readable!"
  exit 1
fi

# --- Activate virtual environment ---
# shellcheck disable=SC1090
source "$VENV_ACTIVATE"
if [[ $? -ne 0 ]]; then
  log "Error: Failed to activate virtual environment"
  exit 1
fi

# --- Fetch JSON from API ---
json=$(curl -k -s "$API_URL/collections/discovery_metadata/items?limit=100&f=json")
if [[ -z "$json" ]]; then
  log "Error: curl returned empty result from $API_URL"
  exit 1
fi

# Parse JSON out for each ID
ids=($(echo "$json" | jq -r '.features[].id'))

if [[ ${#ids[@]} -eq 0 ]]; then
  log "Error: No IDs found in API response"
  exit 1
fi

# Track failed publishes
FAILED_IDS=()

for id in "${ids[@]}"; do
    log "Publishing discovery metadata for: $id"
    pywis-pubsub publish -c "$BROKER_CONFIG" -v DEBUG --topic "$TOPIC" -u "$API_URL/collections/discovery_metadata/items/$id?f=json" 2>&1 | tee -a "$LOG_FILE"
    rc=${PIPESTATUS[0]}
    if [[ $rc -ne 0 ]]; then
        log "pywis-pubsub failed for $id: exit code $rc"
        FAILED_IDS+=("$id")
    fi
done

# Check if any publishes failed
if [[ ${#FAILED_IDS[@]} -gt 0 ]]; then
    log "Error: Failed to publish ${#FAILED_IDS[@]} items: ${FAILED_IDS[*]}"
    exit 1
fi

log "All discovery metadata published successfully"