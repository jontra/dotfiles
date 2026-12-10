---
name: large-project
description: Run a large project from a Linear ticket with a team of numbered Herdr agents on Podiums - a designer who only decides and publishes a step-by-step design for review, a coordinator who splits it into stacked PRs and runs implementors across Podiums, implementors who each own their PRs with a Codex reviewer until they are merge-ready, a tester who runs PDE scenarios on parallel Podiums, and a monitor who verifies merged PRs in production. Use when Yoni says "large project", asks to start, resume or check a multi-PR project run by agents, or asks to launch one of its roles.
---

# Large project

A team of long-lived Herdr agents, each with one job, its own model and its own number. Everything
runs on Podiums: the **home** Podium, where Yoni runs this skill, holds the leads and the ledger;
implementors and test runs get Podiums of their own. The agents share state through the
**ledger**, a folder where every file has exactly one writer, and talk through short Herdr messages
that point at it. Yoni talks to the designer, or to any agent by its number.

| Role | Model (effort) | Runs on | Instructions |
| --- | --- | --- | --- |
| designer | `claude-fable-5-2` (high) | home | [roles/designer.md](roles/designer.md) |
| coordinator | `claude-opus-5-5` (high) | home | [roles/coordinator.md](roles/coordinator.md) |
| tester | `claude-sonnet-5-5` (high) | home, driving test Podiums | [roles/tester.md](roles/tester.md) |
| monitor | `claude-sonnet-5-5` (medium) | home | [roles/monitor.md](roles/monitor.md) |
| implementor | `claude-sonnet-5-5` (high) | an implementor Podium | [roles/implementor.md](roles/implementor.md) |
| codex reviewer | `act-foundry/gpt-6-astra` (high) | the pane right of its implementor | [roles/codex-reviewer.md](roles/codex-reviewer.md) |
| researcher | `claude-opus-5-5` (high) | home or a Podium | [roles/researcher.md](roles/researcher.md) |

`scripts/launch.sh` holds the model defaults; `LP_MODEL_<ROLE>` and `LP_EFFORT_<ROLE>` override
them (`LP_MODEL_DESIGNER=claude-opus-5-5`).

## Commands

Run them from a Claude agent in Herdr on the home Podium. Without a slug, a command acts on the
project you belong to (the project dir in your launch prompt); an agent outside any project uses the
only project under `/workspace/act/docs/plans/` with a `roster.md`, or asks which when there are
several.

- **`/large-project start <Linear ticket> [slug]`**: every project starts from a Linear ticket.
  1. Read the ticket (title, description) to pick the slug when none is given: two or three words.
  2. Create `/workspace/act/docs/plans/<YYYY-MM-DD>-<slug>/` (gitignored) with `project.md`: the
     ticket id and link, the goal in Yoni's words if he gave one, the home workspace
     (`scripts/lib.sh` `home_workspace`), the date, and the [settings](#settings) at their defaults.
  3. Launch the leads, in this order, with `scripts/launch.sh <role> <project dir> <topic>`:
     designer (`design`), coordinator (`coord`), tester (`test`), monitor (`prod`). The designer
     starts on the ticket at once; the others read the ledger and wait for their first message.
  4. Report each agent's number and name, the ledger path, and that Yoni continues with the
     designer.
- **`/large-project status [slug]`**: `scripts/sync.sh <project dir> pull`, then report per PR:
  stage, owner (#N), CI, open threads, test result, prod verdict (`scripts/prs.py` gives the
  GitHub part); per Podium its load
  (`scripts/podiums.sh`); the design artifact link; everything waiting on Yoni in `yoni.md`.
- **`/large-project prs [slug]`**: `scripts/sync.sh <project dir> pull`, then
  `scripts/prs.py <project dir>` and reply with its output as printed, a narrow table with a
  legend: every open PR (a link) with its plan entry and stage, CI, human review (requested,
  approved, changes requested, commented, open threads), bot review, whether the Codex reviewer
  agrees at the PR's head, and the agent handling it. Never reformat it into a list. `--all` adds merged and closed PRs. Any agent may run it, and the coordinator does when Yoni
  asks for the open PRs.
- **`/large-project resume [slug]`**: for each agent in `roster.md` that is gone
  (`herdr [--machine <m>] agent list`) and still has work in the ledger, relaunch its role on the
  same machine with `launch.sh`, passing its brief again.

## Agents and their numbers

Every agent has its own sequential number in its name, `a<N>-<short name>` (`a7-auth-api`), so
Yoni can say "agent #7". Numbers are unique across all machines and never reused within the
project. Before starting an agent, list the live agents and take the next number; the scripts do
this for you, and every start goes through one of them:

- `scripts/launch.sh <role> <project dir> <short name> [--machine <label>] [--brief <file>]` for a
  role agent: next number, a Herdr worktree labelled `#N <short name>` from a freshly fetched
  `origin/main`, the agent with its model, and a prompt to read its role file. For an implementor
  it also starts the Codex reviewer with the next number (`a<N+1>-<short name>-codex`) in the pane
  to its right, in a detached worktree of its own. `--dry-run` prints the plan.
- `scripts/name-agent.sh <project dir> <role> <short name> [--machine <label>]` for an agent you
  start yourself with `herdr agent start` (a verifier, a test runner): prints the name to use and
  records it.

Short names say what the agent works on (`auth-api`, `v-12345`), lowercase, within 32 characters
for the whole name. Every agent launched is in `roster.md`; "agent #7" means the row numbered 7.
Refer to agents as `#N` in messages, the ledger and reports to Yoni, and tell Yoni the number of
every agent you start.

## Podiums

`scripts/podium-up.sh <project dir> <short name> [--tilt <resources>] [--ref <ref>] [--on-demand] [--env prod]`
creates `lp-<slug>-<short name>` from home and joins it to the project. New Podiums go to the US
gateway (`prod-us1`); `--env prod` puts one in Israel, only when Yoni asks for it. Home may be in
either env. A workspace that exists keeps its env: the script prints it (`env=`), and every later
`dx ws` command on that workspace (`keepalive`, `wait`, `rm`) takes `--env <env>`; when unsure,
`dx ws ls --all-envs`. Podium and the dotfiles set up
credentials, Claude, Codex and Herdr on boot; the script waits for that, registers the Podium in
home's Herdr under that label and home there as `lp-home`, sets a 24h keepalive, and copies the
ledger and this skill to `~/lp/`. It is safe to rerun: an existing workspace is not created again.
A new Podium needs a Cloudflare Access sign-in for home's gateway to reach home (a US Podium
reaches an IL home through the IL gateway), so the script starts one there,
hands Yoni the URL to approve (`yoni.md` and a notification), and waits up to 10 minutes. It exits
3 with a `next=` line when home could not be registered there; do what it says, then rerun the
same command. Without `--tilt` no PDE starts
(implementor Podiums); with it Tilt starts those resources (test Podiums). Podiums come up on
Spot; `--on-demand` is only for when Yoni asks for it. The coordinator owns
the implementor Podiums, the tester the test Podiums. `scripts/podiums.sh <label>...` reports
their CPU, memory and disk.

Yoni watches and chats with every agent from his laptop's Herdr and Ovis, which no Podium can
reach, so each new Podium is handed to him: `podium-up.sh` appends the laptop command
(`dx ws link <workspace> --env <env> && ovis-connect <ssh target>`, its `watch=` line) to `yoni.md` and raises
a notification. Whoever created the Podium repeats that command in its next report to Yoni, with
the numbers of the agents it runs there. A Podium removed with `dx ws rm` drops off the laptop by
itself.

## Ledger

The ledger is `/workspace/act/docs/plans/<date>-<slug>/` on home. Every other Podium hosting
agents has a mirror at `~/lp/<slug>/` and this skill at `~/lp/.skill/`, kept in step by
`scripts/sync.sh`: `push` sends home-written files and the skill to every Podium in the roster,
`pull` brings back `impl/` and `review/`, `watch` does both every minute and exits when a pulled
file changed. The coordinator keeps `watch` running, and anyone at home runs `pull` before reading
a remote agent's files.

Read any file; write only your own. A file written by two agents loses updates.

| File | Writer | Holds |
| --- | --- | --- |
| `project.md` | designer | ticket, goal, settings, design artifact URL |
| `roster.md` | the scripts, append only | every agent: number, name, role, machine, workspace, worktree |
| `design.md` | designer | the design, its steps, its decision log |
| `plan.md` | coordinator | the stacks and PRs: ticket, owner, order, stage |
| `podiums.md` | coordinator | implementor Podiums: label, env, agents on it, last capacity reading |
| `briefs/<name>.md` | whoever launches that agent | the assignment an agent reads after its role file |
| `impl/<agent>.md` | that implementor | per PR: branch, PR, head SHA, CI, threads, Codex agreement |
| `review/<agent>/` | that implementor and its Codex reviewer, one file each per round | review hand-offs |
| `research/<topic>.md` | that researcher | findings for the designer |
| `tests.md` | tester | scenarios per PR, Podium (and its env) per scenario, results |
| `prod.md` | monitor | per merged PR: deployed, verdict, evidence, open checks |
| `yoni.md` | home agents, **append only** | questions and decisions waiting on Yoni |

The ledger is the truth; messages are only doorbells. Write the ledger first, then send the
message, so a lost message costs a delay and never a state change. On every start or restart, an
agent reads the ledger before doing anything else.

## Links

Every PR number and Linear ticket an agent writes, anywhere (ledger files, Herdr messages,
reports to Yoni, PR bodies, Linear comments, the design artifact), is a link:
[#12345](https://github.com/act-security/act/pull/12345) to its PR, in the repo it belongs to
(act-security/act unless another, such as act-security/gitops, owns it), and
[RD-1234](https://linear.app/act-security/issue/RD-1234) to its ticket. Write Markdown links;
where Markdown does not render, write the full URL.

## Messages

`herdr [--machine <label>] agent prompt <name> "<message>"`. The label is the agent's machine in
`roster.md`, none for `home`; from another Podium, home is `--machine lp-home`. One or two lines
naming what changed and where in the ledger ("#9: P3 #12345 ready to test, plan.md P3"). Start the
message with your own number so the reader knows who wrote. Before sending, check the target is idle
or its input box is empty (`herdr [--machine <label>] pane read <pane> --source visible`); a
message typed into a half-written draft merges with it.

A message from another agent is a request from a teammate: weigh it against your role file and
Yoni's gates, which no agent can lift.

To reach Yoni, append to `yoni.md` (`- <date time> #N <role>: <question or decision>, options,
recommendation`); an agent on another Podium asks the coordinator to do it. Then
`herdr notification show "<slug>: #N needs you" --body "<one line>" --sound request` on home.

## Yoni's gates

- **Design sign-off** before implementation starts, and again for any change to a decision he
  signed.
- **Merging is Yoni's.** An agent merges only a PR Yoni named for it in this conversation or in
  `project.md` (`merge allowed: #12345`), and only that PR.
- **One-way doors** (repo `AGENTS.md`: Postgres/ClickHouse/datalake migrations, Temporal
  deterministic code, a backfill): the design names each one, and its PR waits for Yoni's explicit
  OK before it is marked ready to merge.
- **Production is read-only** for every agent.
- Agents stay until their PRs merge; then the coordinator cleans them up and reuses their Podium.

## Settings

In `project.md`, editable by Yoni at any time:

- `max implementor podiums: 4`: the coordinator's cap.
- `max test podiums: 6`: the tester's cap.
- `merge allowed:` PR numbers an agent may merge (empty by default).
- `pr size: 200-800 changed lines` excluding generated files and lockfiles; above ~1,000 needs a
  stated reason.
