#!/usr/bin/env bash
# Run one CI command exactly once, recording the complete argument list and
# the result.  There is deliberately no retry here: a failed build must be
# diagnosed from its log, not hidden behind repeated macOS runs.
set -uo pipefail

if [[ $# -lt 3 || "$2" != "--" ]]; then
  echo "usage: $0 <label> -- <command> [args...]" >&2
  exit 2
fi

LABEL="$1"
shift 2

DIAGNOSTICS_DIR="${CI_DIAGNOSTICS_DIR:-build/diagnostics}"
mkdir -p "$DIAGNOSTICS_DIR"
COMMAND_LOG="$DIAGNOSTICS_DIR/commands.log"

# Shell-escape every argument so the recorded command is unambiguous.
printf -v COMMAND_TEXT '%q ' "$@"
COMMAND_TEXT="${COMMAND_TEXT% }"

{
  echo "[$LABEL] $COMMAND_TEXT"
} | tee -a "$COMMAND_LOG"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo
    echo "### ${LABEL}"
    echo
    echo '```bash'
    echo "$COMMAND_TEXT"
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
fi

START_SECONDS=$SECONDS
"$@"
STATUS=$?
ELAPSED=$((SECONDS - START_SECONDS))

{
  echo "[$LABEL] exit=$STATUS elapsed=${ELAPSED}s"
} | tee -a "$COMMAND_LOG"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  if [[ $STATUS -eq 0 ]]; then
    echo "Result: **success** (${ELAPSED}s)" >> "$GITHUB_STEP_SUMMARY"
  else
    echo "Result: **failure** (exit ${STATUS}, ${ELAPSED}s)" >> "$GITHUB_STEP_SUMMARY"
  fi
fi

exit "$STATUS"
