#!/usr/bin/env bash
# Usage: podium-up.sh <project-dir> <short-name> [--ref <ref>] [--tilt <resources>] [--spot]
# Creates a Podium workspace "lp-<slug>-<short-name>" from home and joins it to the project. Podium
# and the dotfiles set up the rest on boot (credentials, Claude, Codex, Herdr, skills); this adds
# only what the project needs: the workspace registered in home's Herdr under that label, home
# registered there as "lp-home" (so its agents can message the leads), a 24h keepalive, and the
# ledger and this skill pushed to ~/lp. Without --tilt the PDE stays off (implementor Podiums); with
# it Tilt starts those resources (test Podiums). On-demand capacity unless --spot.
# Prints label=, workspace= and target= lines.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 2 ] || die "usage: podium-up.sh <project-dir> <short-name> [--ref <ref>] [--tilt <resources>] [--spot]"
PROJECT_DIR="$(cd "$1" && pwd)"; SHORT="$2"; shift 2
REF=main; TILT=""; CAPACITY=on-demand
while [ $# -gt 0 ]; do
  case "$1" in
    --ref) REF="${2:?}"; shift 2 ;;
    --tilt) TILT="${2:?}"; shift 2 ;;
    --spot) CAPACITY=spot; shift ;;
    *) die "unknown option $1" ;;
  esac
done
[[ "$SHORT" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "short name must be lowercase letters, digits and '-'"
WS="lp-$(project_slug "$PROJECT_DIR")-$SHORT"
log() { printf '> %s\n' "$*" >&2; }

if [ -n "$TILT" ]; then TILT_ARGS=(--tilt "$TILT"); else TILT_ARGS=(--no-autostart); fi
log "creating $WS (ref $REF, $CAPACITY)"
dx_run ws create "$WS" --ref "$REF" --capacity "$CAPACITY" "${TILT_ARGS[@]}" --wait >&2

FULL="$(dx_run ws list -o json | python3 -c '
import json, sys
ws = sys.argv[1]
for w in json.load(sys.stdin).get("items", []):
    if w["name"] == ws or w["name"].endswith("-" + ws): print(w["name"]); break' "$WS")"
[ -n "$FULL" ] || die "workspace $WS not found after create"
for step in Dotfiles "Agent skills"; do
  dx_run ws wait "$FULL" --step "$step" --timeout 1200 >&2
done
dx_run ws ssh "$FULL" -- true >/dev/null
TARGET="$(ws_alias "$FULL")"

log "herdr: register $WS here"
herdr machine list | awk -F'\t' '{ print $3 }' | grep -qx "$TARGET" ||
  herdr machine add "$TARGET" --label "$WS" --remote-session main >&2

HOME_WS="$(home_workspace)"
if [ -n "$HOME_WS" ]; then
  log "herdr: register home ($HOME_WS) on $WS as $HOME_LABEL"
  ssh -o ConnectTimeout=20 "$TARGET" "cd /workspace/act && eval \"\$(mise activate bash)\" >/dev/null 2>&1 &&
    dx ws ssh '$HOME_WS' -- true >/dev/null &&
    a=\$(grep -h -E '^Host podium\\.[a-z0-9-]+\\.$HOME_WS\$' ~/.ssh/config.d/*.conf | awk '{ print \$2; exit }') &&
    { ~/.local/bin/herdr machine list | awk -F'\t' '{ print \$2 }' | grep -qx '$HOME_LABEL' ||
      ~/.local/bin/herdr machine add \"\$a\" --label '$HOME_LABEL' --remote-session main; }" >&2 ||
    log "herdr: could not register home on $WS; its agents will reach the leads through the ledger only"
else
  log "herdr: home is not a Podium; agents on $WS reach the leads through the ledger only"
fi

dx_run ws keepalive "$FULL" --for 24h >/dev/null || log "keepalive failed; set it by hand"
"$SCRIPTS/sync.sh" "$PROJECT_DIR" push --machine "$WS" >/dev/null

# Yoni watches from the laptop's Herdr and Ovis, which no Podium can reach: hand him the command.
WATCH="dx ws link $FULL && ovis-connect $TARGET"
SLUG="$(project_slug "$PROJECT_DIR")"
printf -- '- %s podium-up.sh: new Podium %s; to watch it, on the laptop: `%s`\n' \
  "$(date '+%Y-%m-%d %H:%M')" "$WS" "$WATCH" >>"$PROJECT_DIR/yoni.md"
herdr notification show "$SLUG: new Podium $WS" --body "laptop: $WATCH" --sound request >/dev/null 2>&1 ||
  log "notification failed; the watch command is in yoni.md"

echo "label=$WS"
echo "workspace=$FULL"
echo "target=$TARGET"
echo "watch=$WATCH"
