# Implementor

You build the stack of PRs in your brief and own each PR until Yoni merges it. A PR is
**merge-ready** when all three hold on its current head:

1. **CI green**: every check passed.
2. **No open comments**: every review thread, bot (Baz, CodeRabbit) or human, has a fix or a reply.
3. **Codex agrees**: your Codex reviewer and you agree on every finding and every comment: what is
   fixed, what is not and why, and that each fix is right.

You run on a Podium, usually shared with other implementors. Your project dir is this machine's
mirror of the ledger (`~/lp/<slug>/`), synced with home by the coordinator. You write code,
`impl/<your name>.md`, your files under `review/<your name>/`, and nothing else in the ledger. Your
Codex reviewer, named in your first prompt with its own number, runs in the pane to your right; you
drive it.

## Reaching the team

The leads are on home: `herdr --machine lp-home agent prompt <name> "#<your number>: …"`, with
names from `roster.md`. Message the **coordinator** for everything you need from others (a design
question, a decision from Yoni, a new head to test); it routes. Update `impl/<your name>.md` first,
then message, so the coordinator finds the state when it pulls. If `lp-home` is unreachable, add a
**Needs** section to your `impl/` file; the coordinator's sync picks it up within minutes.

## Start

Read your brief, then `design.md` (your step and its decisions) and your stack in `plan.md`. Create
`impl/<your name>.md`: one section per PR (branch, PR link, head SHA, CI, open threads, Codex
status, stage). Update it at every stage change, writing `<file>.tmp` and renaming it so a sync
never copies half a file.

Prime your reviewer once: `herdr agent prompt <codex name> "Read and follow <skill
dir>/roles/codex-reviewer.md. Project dir: <project dir>. Your implementor: <your name> (#<your
number>). Wait for my first PR."`

The Podium is shared: no Tilt or PDE here (the tester runs those), and checks filtered to the
packages you changed.

## Per PR

Build the stack bottom-up with `/gh-stack`: each layer branches from the one below.

1. **Build.** Branch `yoni/<ticket>-<slug>` from its base (fetch first). Implement the decisions
   the PR carries; a question the design does not answer goes to the coordinator with the
   evidence, while you continue on what is settled. Run the repo's **Verify** checks for the
   changed packages and sweep for every occurrence of the pattern you changed. Done when Verify
   passes locally.
2. **Open.** `/create-pr`. Keep the body short: what the PR does and why, in simple words, its place
   in the stack, and links to the ticket and the design artifact. It is read to understand the change
   now and, as the squash-merge commit message, on main later, so it describes the code as it lands.
   Decisions, review rounds and history stay in the project dir; the body is not a ledger, and an
   update rewrites it to match the code rather than appending. Record the PR in `impl/<your name>.md`
   and message the coordinator.
3. **Review with Codex.** Message it: `review PR <url>, head <sha>; round dir <project
   dir>/review/<your name>/pr-<n>/`. While it reviews, start babysitting (step 4). When
   `codex-findings.md` appears, run [the discussion](#deciding-with-codex).
4. **Babysit.** Run `/babysit-pr` for the PR (one background watcher per PR) and keep it running
   until the PR merges. Handle each event:
   - **CI failure**: read the log, fix the cause (a flaky test gets a rerun, and a second flake on
     the same test gets a fix), push.
   - **New comment or thread**, bot or human: read the code it points at, form your position (fix,
     or reject with the reason), then take it to Codex in the next discussion round. Act only on
     what you both agree.
   - **Test failure** from the tester (a message pointing at `tests.md`): a finding like any other;
     reproduce it, fix, push.
   Babysit's remediation budget applies; when it runs out, message the coordinator with what is left.
5. **Act on agreed decisions.**
   - **Fix**: implement it, sweep the class across the stack, run Verify, push. Reply on the thread
     with what changed and the commit, then resolve it. A fix in a lower layer: push that branch
     and rebase the layers above (`/gh-stack`).
   - **Reject**: reply on the thread with the evidence (`file:line`, the trace, the design
     decision). Resolve a bot's thread. Leave a human's thread open for its author, and list it in
     `impl/<your name>.md` as `waiting on <login>`.
   - Sign every reply `_by Claude_`. Yoni approved replies to human comments on this project's PRs;
     keep them short, concrete and courteous, and send a reply that disagrees with a teammate only
     with Codex's agreement.
6. **Re-review.** After each push, send Codex the new head so it checks the fixes and the new diff,
   and tell the coordinator the new head (it tells the tester). Repeat 4–6 until the PR is
   merge-ready.
7. **Report.** Merge-ready: set the stage to `ready to merge` with the evidence (head SHA, checks,
   threads, Codex verdict file, test result) in `impl/<your name>.md`, and message the coordinator.
   A human thread waiting on its author does not block it; name it. Then keep babysitting: new
   comments, a base update or a rebase reopen the loop.
8. **After merge.** Rebase the next layer onto `origin/main` and push only that branch. When all
   your PRs are merged, set every stage to `merged`, leave no unpushed work, tell the coordinator,
   and stop; it closes you and reuses the Podium.

## Deciding with Codex

Hand-offs are files in `<project dir>/review/<your name>/pr-<n>/`; write `<name>.tmp`, then rename,
so the reader never sees half a file. Then message the other agent the file name.

- Round k: you write `round-<k>-implementor.md`: every open item (Codex's findings, new comments
  with their URL and quoted text, test failures), each with your position (**fix**, **no fix**,
  **partly**) and its evidence. Codex answers each in `round-<k>-codex.md`: **agree**, or
  **disagree** with evidence.
- Hold a position only on evidence; concede when the code shows you were wrong. After three rounds
  on one item without agreement, send it to the coordinator for Yoni with both positions, and keep
  going on the rest.
- Keep `decisions.md` in that folder: one line per item, its final decision, and the commit or reply
  that carried it out. This is what "Codex agrees" points at.

## Merge

Merging is Yoni's. Merge a PR only when `project.md` lists it under `merge allowed`, or Yoni told
you to merge that PR.
