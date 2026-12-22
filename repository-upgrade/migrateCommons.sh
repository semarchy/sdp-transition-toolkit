#!/bin/bash

function available() { # commands
  for cmd in "$@"; do
    >/dev/null 2>&1 type "$cmd" || die "$cmd: command required by this script, you must install it"
  done
}

function run { # command args...
  local command=("$@")
  >&2 echo "Executing command: ${command[*]}"
  "${command[@]}"
}

function die() { # message
  local message="$1"
  >&2 echo "FATAL: $message"
  exit 1
}

ORANGE="$(tput setaf 3 2>/dev/null || true)"
RESET="$(tput sgr0 2>/dev/null || true)"

function warnBanner() { # line...
  local line
  >&2 echo "${ORANGE}################################################################################"
  for line in "$@"; do >&2 echo "#  $line"; done
  >&2 echo "################################################################################${RESET}"
}

# MIGRATION_MODE selects which phases run in this environment: export, import or both (default).
function checkMigrationMode() {
  MIGRATION_MODE="${MIGRATION_MODE:-both}"
  MIGRATION_MODE="${MIGRATION_MODE,,}"
  case "$MIGRATION_MODE" in
    export|import|both) echo "Migration mode: $MIGRATION_MODE" ;;
    *) die "MIGRATION_MODE must be export, import or both (got '$MIGRATION_MODE')" ;;
  esac
}

# Returns 0 when the given phase runs in the current MIGRATION_MODE, otherwise warns and returns 1.
# Skipped steps are not recorded in the status file, so a later run in the other mode resumes them.
function runPhase() { # export|import
  if [ "$MIGRATION_MODE" = both ] || [ "$MIGRATION_MODE" = "$1" ]; then
    return 0
  fi
  echo
  warnBanner "MIGRATION_MODE is '$MIGRATION_MODE': ${1^^} steps are skipped in this run." \
    "If you intend to only $MIGRATION_MODE in this environment, this is fine." \
    "Run again with MIGRATION_MODE=$1 (or both) where that access is available."
  return 1
}

function startLog() { # logName
  local logDir="$WORKSPACE_DIR/logs"
  mkdir -p "$logDir"
  LOG_FILE="$logDir/$1-$(date +%Y%m%d-%H%M%S).log"
  # Screen keeps colours and spinner; the log file gets plain text:
  # strip spinner frames (backspace + cyan + frame + reset), then any other terminal codes and backspaces
  exec > >(tee >(sed -u -E 's/\x08\x1b\[36m[^\x1b]*\x1b\(B\x1b\[m//g; s/\x1b\[[0-9;?]*[A-Za-z]//g; s/\x1b\(B//g; s/\x08//g' >> "$LOG_FILE")) 2>&1
  echo "Logging to: $LOG_FILE"
  echo "Started: $(date '+%Y-%m-%d %H:%M:%S')  Command: ${0##*/} $SCRIPT_ARGS"
}

# Writes a Markdown summary of the run to $WORKSPACE_DIR/reports/<reportName>-<timestamp>.md:
# steps completed (status file), exported files with item counts (workspace content),
# and per-resource import results (the "... imported in ..." summary lines printed by importXdm.sh).
# Only names and counts are read: never put exported JSON content or user details in the report.
function writeReport() { # reportName exportDir...
  local name="$1"; shift
  local reportDir="$WORKSPACE_DIR/reports" dir file count importLines
  mkdir -p "$reportDir"
  REPORT_FILE="$reportDir/$name-$(date +%Y%m%d-%H%M%S).md"
  {
    echo "# $name"
    echo
    echo "Generated $(date '+%Y-%m-%d %H:%M:%S') | xDM: $XDM_URL | SDP: $SDP_URL | Log: ${LOG_FILE##*/}"
    echo
    echo "## Steps completed"
    echo
    if [ -s "$STATUS_FILE" ]; then
      cut -d: -f1 "$STATUS_FILE" | sed 's/^/- /'
    else
      echo "_None_"
    fi
    echo
    echo "## Exported (workspace content)"
    echo
    echo "| File | Items |"
    echo "|---|---|"
    for dir in "$@"; do
      for file in "$dir"/*; do
        [ -f "$file" ] || continue
        case "$file" in
          *.json) count="$(jq 'if type=="array" then length else 1 end' "$file" 2>/dev/null || echo "?")" ;;
          *)      count="file" ;;
        esac
        echo "| ${file#"$WORKSPACE_DIR"/} | $count |"
      done
    done
    echo
    echo "## Imported (this run)"
    echo
    importLines="$(grep -a "imported in" "$LOG_FILE" 2>/dev/null || true)"
    if [ -n "$importLines" ]; then
      sed -E 's/\x1b\[[0-9;]*m//g; s/^-+ *//; s/ *-+ *$//; s/^/- /' <<<"$importLines"
    else
      echo "_No import results in this run's log (import not run in this run, or no log)_"
    fi
  } >"$REPORT_FILE"
  echo
  echo "Report written to: $REPORT_FILE"
}

function askForValue() { # message defaultValue
  local message="$1"
  local defaultValue="$2"

  local response
  read -rp "$message [$defaultValue]: " response
  response=${response:-$defaultValue}
  echo "$response"
}

function prompt() { # message options
  local message="$1"
  local options="$2"

  local response
  while true; do
    read -rp "$message [$options]: " response
    [[ "$response" =~ ^[$options]$ ]] && break
  done
  echo "$response"
}

function executeOrSkip() { # stepName
  local stepName="$1"
  local executionStatus outputs

  echo
  executionStatus="$(grep -F "$stepName: " "$STATUS_FILE" 2>/dev/null)"
  [ -n "$executionStatus" ] && {
    echo "[$stepName] Already executed"
    outputs="${executionStatus#$stepName: }"
    [ -n "$outputs" ] && echo "$outputs" && eval "$outputs"
    return 1
  }
  echo -n "[$stepName] Press ENTER to execute or CTRL+C to interrupt... " && read -r
  echo "[$stepName] Executing..."
}

function executed() { # stepName outputs
  local stepName="$1"; shift
  local outputs="$*"
  echo "[$stepName] Executed"
  echo "$stepName: $outputs" >> "$STATUS_FILE"
}

function require() { # [var1 ...]
  local param failed
  for var in "$@"; do
    local param="--${var//_/-}"; param="${param,,}"
    [ -z "${!var}" ] &&
      >&2 echo "Error: environment variable $var must be set to execute this step (you can also use the option $param)" &&
     failed=true
  done
  [ -z "$failed" ] || exit 1
}

function checkSemAuthentication() { # sdpUrl
  local sdpUrl="${1%/}"
  if [ -z "$sdpUrl" ]; then return; fi
  if [ -n "$SEM_CLIENT_ID" ]; then
    sem auth token --url "$sdpUrl" >/dev/null 2>&1 ||
      die "You must provide valid Client ID and Client Secret parameters or environment variables to authenticate against $sdpUrl."
    return
  fi
  sem auth | grep -q "$sdpUrl" >/dev/null 2>&1 ||
    die "You must be authenticated against $sdpUrl. Please run 'sem auth login $sdpUrl' and try again."
  sem auth | grep -q "authenticated to" >/dev/null 2>&1 ||
    die "Your authentication token has expired. Please run 'sem auth login' and try again."
}

function accessToken() {
  if [ -n "$SEM_CLIENT_ID" ]; then
    sem auth token --url "$SDP_URL" 2>/dev/null
  else
    sem auth token 2>/dev/null
  fi
}
