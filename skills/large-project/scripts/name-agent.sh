#!/usr/bin/env bash
# Usage: name-agent.sh <project-dir> <role> <short-name> [--machine <label>]
# For an agent you start by hand (herdr agent start), not through launch.sh: lists the live agents
# on every machine, reserves the next agent number N, records the agent in <project-dir>/roster.md,
# and prints its name "a<N>-<short-name>". Start the agent under exactly that name.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 3 ] || die "usage: name-agent.sh <project-dir> <role> <short-name> [--machine <label>]"
PROJECT_DIR="$(cd "$1" && pwd)"; ROLE="$2"; SHORT="$3"; shift 3
MACHINE=home
while [ $# -gt 0 ]; do
  case "$1" in
    --machine) MACHINE="${2:?}"; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done

NAME="$(reserve_agent_name "$PROJECT_DIR" "$SHORT")"
roster_add "$PROJECT_DIR" "$(agent_number "$NAME")" "$NAME" "$ROLE" "$MACHINE" - - "$(date '+%Y-%m-%d %H:%M')"
echo "$NAME"
