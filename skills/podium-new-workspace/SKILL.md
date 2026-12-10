---
name: podium-new-workspace
description: Create a new Act Podium workspace (dx ws) and make it ready to work in - branch checked out, booted with credentials and dotfiles, linked in Herdr, optionally with agents started. Use whenever Yoni asks to open, start, spin up or create a Podium workspace, a remote PDE, or "a machine" for a PR, a branch, a review, or new work, even if he doesn't say "Podium". Also covers closing/deleting a workspace. Do not use for operating an existing workspace (that is the repo's podium skill).
---

# New Podium workspace

One workspace = one checkout. A workspace sets itself up on boot: Podium injects the credentials
(Claude, Azure, AWS, `GH_TOKEN`) and clones and installs the dotfiles repo (`dx ws dotfiles show`),
which brings Claude settings, skills, Codex and Herdr. Never hand-edit ssh config for a workspace:
`dx ws` writes the alias `podium.<scope>.<full name>`, and `~/conf/ssh/podium.conf` keeps it working
across pod restarts.

New workspaces go to the US gateway: `--env us1` (env `prod-us1`, ssh scope `prod-us1`, Herdr label
`prod-us1/<name>`). Israel (`--env prod`, scope `prod-il`) only when Yoni asks for it. Every later
`dx ws` command on the workspace takes the same `--env`, since dx defaults to Israel. Existing
workspaces stay where they are: find a workspace's env in `dx ws ls --all-envs -o json` (its `env`
field). Below, `<env>` is `us1` or `prod` and `<scope>` is `prod-us1` or `prod-il` to match.

## 1. Decide the checkout and the name

Starting from a PR is optional. Yoni often opens a workspace to *create* a PR.

| Ask                          | `--ref`                                                           |
| ---------------------------- | ----------------------------------------------------------------- |
| A PR URL or number           | its head branch: `gh pr view <n> --json headRefName,baseRefName`  |
| A stack of PRs               | the **top** branch, so one workspace covers the chain             |
| An existing branch           | that branch                                                       |
| New work / no branch named   | `main` (create the branch inside the workspace later)             |

Name: lowercase, digits, hyphens. dx prefixes it with the login, so `pr-6518-review` becomes
`yoni-londner-pr-6518-review`.

## 2. Create

```bash
cd ~/dev/act && eval "$(mise activate zsh)"     # on a Podium: cd /workspace/act
dx ws create <name> --env us1 --ref <branch> --wait    # --env prod only when Yoni asks for Israel
```

Useful flags (`dx ws create --template-help` lists all): `--no-autostart` when no PDE is needed,
`--tilt <resources>` to start only some. Workspaces come up on Spot; pass `--capacity on-demand`
only when Yoni asks to keep one off Spot (Spot costs less but can be reclaimed). A workspace keeps
the capacity it was created with, so a later `dx ws start` lands on the same kind. Takes about 3
minutes. Default lifecycle: 24h minimum, then stop after 1h idle; `dx ws keepalive <name> --env <env>
--for 4h` for long agent runs.

A Podium that is to reach another one in Israel (`dx ws ssh <other> --env prod`, Herdr) needs a
Cloudflare Access sign-in for the IL gateway as well as its own; see the repo's podium skill.

## 3. Wait for boot

```bash
dx ws wait <name> --env <env> --step Dotfiles
dx ws wait <name> --env <env> --step "Agent skills"
dx ws wait <name> --env <env> --tilt dev-worker    # only when the task needs services up
```

`dx ws describe <name> --env <env>` shows every boot step.

## 4. Link it in Herdr

- **On the laptop**: `dx ws link <name> --env <env>` saves it in the local Herdr and Claude Desktop
  and keeps it connected. When Ovis runs on the Mac, also
  `ovis-connect podium.<scope>.yoni-londner-<name>`.
- **On another Podium** (no link daemon there): `dx ws ssh <name> --env <env> -- true` writes the
  alias, then `herdr machine add podium.<scope>.yoni-londner-<name> --label "<label>" --remote-session main`.

## 5. Verify before reporting done

```bash
ssh podium.<scope>.yoni-londner-<name> 'cd /workspace/act && eval "$(mise activate bash)" \
  && git rev-parse --abbrev-ref HEAD \
  && gh auth status 2>&1 | grep Logged \
  && claude -p "reply with exactly: ok" 2>&1 | tail -1 \
  && codex exec --skip-git-repo-check "reply with exactly: ok" </dev/null 2>&1 | tail -1'
herdr machine list | grep "<name>"
```

Expected: the branch, `Logged in`, `ok`, `ok`, and the Herdr row. A missing tool or login means a
boot step failed: `dx ws describe <name> --env <env>` and `dx ws logs <name> --env <env>`.

## 6. Optional: start agents on it

Only when asked. Drive the remote Herdr from here with `herdr --machine "<label>" …`:

```bash
herdr --machine "<label>" pane list
herdr --machine "<label>" agent start claude-review --kind claude --pane w1:p1
```

- Write a long prompt to a file and `scp` it over, then prompt with
  `herdr --machine "<label>" agent prompt <name> "Read and follow /tmp/p.md"`.
- Codex blocks on a trust dialog for the repo's Stop hook the first time: if the pane shows
  "Hook 1 · new", `send-keys <name> t`, then `esc` three times, then prompt.
- `agent wait <name>`, then `agent read <name> --source recent-unwrapped --lines 200`; empty read
  means alternate screen, use `--source visible`.

## Closing a workspace

Check for unpushed work, then tear down in this order:

```bash
ssh podium.<scope>.yoni-londner-<name> 'cd /workspace/act && git status --short && git stash list'
dx ws link --remove <name> --env <env>    # or herdr machine remove <id> for a machine added by hand
dx ws rm <name> --env <env> --yes
```

A lone modified `libs/act-dx/src/completion/.completions.gen.txt` is generated noise. Use
`dx ws stop <name> --env <env>` when Yoni says stop or pause; volumes persist and
`dx ws start <name> --env <env>` resumes.

## Report

Lead with the Herdr label (it carries the env) and what to do next ("open it in Herdr"). Then one line per verified
item. Mention anything skipped rather than leaving it implied.
