#!/usr/bin/env bash
# Usage: launch.sh <role> <project-dir> <topic> [--machine <herdr machine label>] [--brief <file>] [--dry-run]
# Launches one large-project agent: the next free agent number N (lib.sh reserve_agent_name), a
# Herdr worktree labelled "#N <topic>" from a freshly fetched origin/main, the agent "a<N>-<topic>"
# with the role's model, and a prompt to read its role file. An implementor also gets its Codex
# reviewer, with the next number, "a<N+1>-<topic>-codex", in a pane to its right, in a detached
# worktree of its own. Without --machine the agent runs here, on the home machine; with it, on that
# Podium (made by podium-up.sh), after the ledger and this skill are pushed to its ~/lp. Appends the agent to <project-dir>/roster.md.
set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPTS/lib.sh"

[ $# -ge 3 ] || die "usage: launch.sh <role> <project-dir> <topic> [--machine <label>] [--brief <file>] [--dry-run]"
ROLE="$1"; PROJECT_DIR="$2"; TOPIC="$3"; shift 3
BRIEF=""; DRY_RUN=""; MACHINE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --brief) BRIEF="${2:?--brief needs a file}"; shift 2 ;;
    --machine) MACHINE="${2:?--machine needs a label}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) die "unknown option $1" ;;
  esac
done

[ "${HERDR_ENV:-}" = 1 ] || die "not running inside a Herdr pane"
[ -d "$PROJECT_DIR" ] || die "project dir $PROJECT_DIR does not exist"
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
if [ -n "$BRIEF" ]; then
  [ -f "$BRIEF" ] || die "brief $BRIEF does not exist"
  BRIEF="$(cd "$(dirname "$BRIEF")" && pwd)/$(basename "$BRIEF")"
  case "$BRIEF" in "$PROJECT_DIR"/briefs/*) ;; *) die "brief must live in $PROJECT_DIR/briefs/" ;; esac
fi
[ -f "$SKILL_DIR/roles/$ROLE.md" ] || die "unknown role '$ROLE' (no $SKILL_DIR/roles/$ROLE.md)"
[[ "$TOPIC" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "topic must be lowercase letters, digits and '-'"

# Role defaults; LP_MODEL_<ROLE> / LP_EFFORT_<ROLE> override (e.g. LP_MODEL_DESIGNER).
case "$ROLE" in
  designer)    DEF_MODEL=claude-fable-5-2;  DEF_EFFORT=high ;;
  coordinator) DEF_MODEL=claude-opus-5-5;   DEF_EFFORT=high ;;
  implementor) DEF_MODEL=claude-sonnet-5-5; DEF_EFFORT=high ;;
  researcher)  DEF_MODEL=claude-opus-5-5;   DEF_EFFORT=high ;;
  tester)      DEF_MODEL=claude-sonnet-5-5; DEF_EFFORT=high ;;
  monitor)     DEF_MODEL=claude-sonnet-5-5; DEF_EFFORT=medium ;;
  *) die "role '$ROLE' has no model default in launch.sh" ;;
esac
ROLE_UP="$(echo "$ROLE" | tr '[:lower:]' '[:upper:]')"
MODEL_VAR="LP_MODEL_$ROLE_UP"; EFFORT_VAR="LP_EFFORT_$ROLE_UP"
MODEL="${!MODEL_VAR:-$DEF_MODEL}"; EFFORT="${!EFFORT_VAR:-$DEF_EFFORT}"
CODEX_MODEL="${LP_MODEL_CODEX:-act-foundry/gpt-6-astra}"; CODEX_EFFORT="${LP_EFFORT_CODEX:-high}"

SLUG="$(project_slug "$PROJECT_DIR")"
if [ -n "$MACHINE" ]; then
  TARGET="$(machine_target "$MACHINE")"
  H=(herdr --machine "$MACHINE")
  REPO="$REMOTE_REPO"
  rsh() { ssh -n -o ConnectTimeout=20 "$TARGET" "$@"; }
  # shellcheck disable=SC2016
  REMOTE_HOME="$(rsh 'echo $HOME')"
  MIRROR="$REMOTE_HOME/$REMOTE_ROOT/$SLUG"
  AGENT_SKILL_DIR="$REMOTE_HOME/$REMOTE_ROOT/.skill"
else
  MACHINE=home
  H=(herdr)
  REPO="$HOME_REPO"
  rsh() { bash -c "$*"; }
  MIRROR="$PROJECT_DIR"
  AGENT_SKILL_DIR="$SKILL_DIR"
fi

rsh "git -C '$REPO' fetch --quiet origin main"

if [ -n "$DRY_RUN" ]; then
  echo "machine=$MACHINE repo=$REPO mirror=$MIRROR"
  echo "would reserve a<N>-$TOPIC (role $ROLE, model $MODEL/$EFFORT) in a worktree labelled '#<N> $TOPIC' from origin/main"
  if [ "$ROLE" = implementor ]; then echo "and a<N+1>-$TOPIC-codex (model $CODEX_MODEL/$CODEX_EFFORT) in the pane to its right"; fi
  exit 0
fi

# Every agent gets its own sequential number; the Codex reviewer takes the next one.
NAME="$(reserve_agent_name "$PROJECT_DIR" "$TOPIC")"
N="$(agent_number "$NAME")"
CODEX_NAME=""
[ "$ROLE" = implementor ] && CODEX_NAME="$(reserve_agent_name "$PROJECT_DIR" "$TOPIC-codex")"
BRANCH="yoni/lp-$SLUG-a$N"
LABEL="#$N $TOPIC"
[ -n "$CODEX_NAME" ] && LABEL="#$N $TOPIC + #$(agent_number "$CODEX_NAME") codex"
BRIEF_AT="${BRIEF:+$MIRROR/briefs/$(basename "$BRIEF")}"
PROMPT="You are agent #$N ($NAME), the $ROLE of a large project. Project dir (the ledger): $MIRROR. Skill dir: $AGENT_SKILL_DIR. Machine: $MACHINE.${CODEX_NAME:+ Your Codex reviewer is agent #$(agent_number "$CODEX_NAME") ($CODEX_NAME), in the pane to your right.} Read and follow $AGENT_SKILL_DIR/roles/$ROLE.md, with $AGENT_SKILL_DIR/SKILL.md for the ledger, messages and Yoni's gates.${BRIEF_AT:+ Your brief: $BRIEF_AT.}"

rsh "git -C '$REPO' show-ref --verify --quiet 'refs/heads/$BRANCH'" && die "branch $BRANCH already exists on $MACHINE"

# Remote agents read the ledger from their machine's mirror; push it before they start.
if [ "$MACHINE" != home ]; then
  "$SCRIPTS/sync.sh" "$PROJECT_DIR" push --machine "$MACHINE" >/dev/null
fi

# Waits until a new pane's shell is in the given directory (the shell profile may cd elsewhere).
cd_pane() {
  "${H[@]}" pane run "$1" "cd '$2'" >/dev/null
  for _ in $(seq 1 30); do
    "${H[@]}" pane get "$1" | grep -q "\"cwd\":\"$2\"" && return 0
    sleep 1
  done
  die "pane $1 never reached $2"
}

CREATE_JSON="$("${H[@]}" worktree create --cwd "$REPO" --branch "$BRANCH" --base origin/main \
  --label "$LABEL" --no-focus --trust-repository)"
read -r WORKSPACE PANE WORKTREE < <(python3 -c '
import json,sys; r=json.loads(sys.argv[1])["result"]
print(r["workspace"]["workspace_id"], r["root_pane"]["pane_id"], r["worktree"]["path"])' "$CREATE_JSON")
cd_pane "$PANE" "$WORKTREE"

"${H[@]}" agent start "$NAME" --kind claude --pane "$PANE" --timeout 60000 -- \
  --model "$MODEL" --effort "$EFFORT" >/dev/null || true
# A fresh worktree can make Claude ask to trust the folder.
if "${H[@]}" agent get "$NAME" | grep -q '"agent_status":"blocked"'; then
  "${H[@]}" agent send-keys "$NAME" Enter >/dev/null; sleep 3
fi

CODEX_WT=""; CODEX_PANE=""
if [ "$ROLE" = implementor ]; then
  CODEX_WT="$WORKTREE-codex"
  rsh "git -C '$REPO' worktree add --quiet --detach '$CODEX_WT' origin/main"
  SPLIT_JSON="$("${H[@]}" pane split "$PANE" --direction right --cwd "$CODEX_WT" --no-focus)"
  CODEX_PANE="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["result"]["pane"]["pane_id"])' "$SPLIT_JSON")"
  cd_pane "$CODEX_PANE" "$CODEX_WT"
  "${H[@]}" agent start "$CODEX_NAME" --kind codex --pane "$CODEX_PANE" --timeout 60000 -- \
    -m "$CODEX_MODEL" -c "model_reasoning_effort=$CODEX_EFFORT" >/dev/null || true
  # The repo's Stop hook trust prompt and the "Update available" dialog can block a fresh Codex.
  if "${H[@]}" agent get "$CODEX_NAME" | grep -q '"agent_status":"blocked"'; then
    "${H[@]}" agent send-keys "$CODEX_NAME" t >/dev/null
    for _ in 1 2 3; do "${H[@]}" agent send-keys "$CODEX_NAME" esc >/dev/null; sleep 1; done
  fi
fi

"${H[@]}" agent prompt "$NAME" "$PROMPT" >/dev/null

NOW="$(date '+%Y-%m-%d %H:%M')"
roster_add "$PROJECT_DIR" "$N" "$NAME" "$ROLE" "$MACHINE" "$WORKSPACE" "$WORKTREE" "$NOW"
if [ -n "$CODEX_NAME" ]; then
  roster_add "$PROJECT_DIR" "$(agent_number "$CODEX_NAME")" "$CODEX_NAME" "codex reviewer of #$N" "$MACHINE" "$WORKSPACE" "$CODEX_WT" "$NOW"
fi

echo "number=$N agent=$NAME role=$ROLE model=$MODEL/$EFFORT machine=$MACHINE"
echo "workspace=$WORKSPACE label='$LABEL' pane=$PANE"
echo "worktree=$WORKTREE branch=$BRANCH ledger=$MIRROR"
if [ -n "$CODEX_NAME" ]; then echo "number=$(agent_number "$CODEX_NAME") codex=$CODEX_NAME pane=$CODEX_PANE worktree=$CODEX_WT model=$CODEX_MODEL/$CODEX_EFFORT"; fi
echo "status: $("${H[@]}" agent get "$NAME" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["agent"]["agent_status"])' 2>/dev/null || echo unknown)"
