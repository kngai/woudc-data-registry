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
# Publish WOUDC WIS2 notification messages (woudc-data-registry publish-notification).
#
# Usage:
#   bash wis2_publish_notification_message.sh dev|stage|ops
#
# Per-environment settings come from the caller's environment: load the matching
# env file before running this script:
#
#   . ~/path/to/dev.env && bash /path/to/scripts/wis2_publish_notification_message.sh dev
#
# Variables expected from the environment (all required):
#   WDR_SCRIPT_MESSAGE_LOG_FILE           full path to this script's log file
#   WDR_SCRIPT_VENV_PATH                  woudc-data-registry venv directory
#   WDR_SCRIPT_EMAIL_FROM
#   WDR_SCRIPT_EMAIL_TO
#   WDR_MQTT_NOTIFICATION_TEMPLATE_PATH   used by woudc-data-registry

# Exit immediately if a command exits with a non-zero status, unset variables cause an error, and catch errors in pipes
set -euo pipefail

HOSTNAME=$(hostname)
SCRIPT_NAME="$(basename "$0")"
LAST_PUBLISH_HOURS=6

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

# --- Resolve settings from inherited environment (dev/stage/ops) ---
VENV_PATH="${WDR_SCRIPT_VENV_PATH:-}"
LOG_FILE="${WDR_SCRIPT_MESSAGE_LOG_FILE:-}"
EMAIL_FROM="${WDR_SCRIPT_EMAIL_FROM:-}"
EMAIL_TO="${WDR_SCRIPT_EMAIL_TO:-}"
TEMPLATE_PATH="${WDR_MQTT_NOTIFICATION_TEMPLATE_PATH:-}"

missing=()
[[ -n "$LOG_FILE" ]]      || missing+=("WDR_SCRIPT_MESSAGE_LOG_FILE")
[[ -n "$VENV_PATH" ]]     || missing+=("WDR_SCRIPT_VENV_PATH")
[[ -n "$EMAIL_FROM" ]]    || missing+=("WDR_SCRIPT_EMAIL_FROM")
[[ -n "$EMAIL_TO" ]]      || missing+=("WDR_SCRIPT_EMAIL_TO")
[[ -n "$TEMPLATE_PATH" ]] || missing+=("WDR_MQTT_NOTIFICATION_TEMPLATE_PATH")
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "Error: missing required variable(s): ${missing[*]}" >&2
  echo "Load and export the $ENVIRONMENT env file before running this script." >&2
  exit 1
fi

# --- Clear old script log at the start of every execution ---
: > "$LOG_FILE" || { echo "Error: cannot write log file $LOG_FILE" >&2; exit 1; }

# Function to log messages with timestamps
log_message() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"
}

# Function to send error email
send_error_email() {
    local error_message="$1"
    local script_log_content

    script_log_content=$(tail -100 "$LOG_FILE" 2>/dev/null || echo "Log file not accessible")

    /usr/sbin/sendmail -t << EOF
From: ${EMAIL_FROM}
To: ${EMAIL_TO}
Subject: WOUDC MQTT Publish Failed [${ENVIRONMENT}] - ${SCRIPT_NAME} on ${HOSTNAME}
Content-Type: text/html; charset=UTF-8

<html>
<body>
<pre>
<b>ERROR: ${SCRIPT_NAME} (${ENVIRONMENT}) failed on ${HOSTNAME}</b>
Timestamp: $(date '+%Y-%m-%d %H:%M:%S')

Error: ${error_message}

==========================================
Script Log (${LOG_FILE}):
==========================================
${script_log_content}
</pre>
</body>
</html>
EOF
}

# Send email on any non-zero exit (only registered once the arguments and settings are valid)
on_exit() {
    local rc=$?
    if [[ $rc -ne 0 ]]; then
        send_error_email "Script exited with error code $rc"
    fi
}
trap on_exit EXIT

log_message "Script started for environment: $ENVIRONMENT"

# Check if required files and directories exist
if [[ ! -d "$VENV_PATH" ]]; then
    log_message "Error: Virtual environment directory $VENV_PATH does not exist"
    exit 1
fi

# Activate the virtual environment
set +u
# shellcheck disable=SC1091
if ! source "$VENV_PATH/bin/activate"; then
    set -u
    log_message "Error: Failed to activate virtual environment"
    exit 1
fi
set -u

log_message "Virtual environment activated"

log_message "WDR_MQTT_NOTIFICATION_TEMPLATE_PATH was set: $TEMPLATE_PATH"

# Run the Python script with appropriate options
log_message "Running publish-notification with --hours ${LAST_PUBLISH_HOURS}"
if ! woudc-data-registry publish publish-notification --hours "${LAST_PUBLISH_HOURS}"; then
    log_message "Error: Failed to run WDR publish-message command"
    deactivate || true
    exit 1
fi

log_message "Python script executed successfully"

# Deactivate the virtual environment
if ! deactivate; then
    log_message "Error: Failed to deactivate virtual environment"
    exit 1
fi

log_message "Virtual environment deactivated"
log_message "Script completed successfully"