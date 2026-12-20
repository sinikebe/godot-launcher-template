---
name: review-oldest
description: Take the oldest open issue, prove the problem is real before touching code, fix it, prove the fix works, and close it. Both proofs are adversarial reviews run by a separate agent that is trying to show you are wrong. Use when asked to review or work the oldest issue, to clear the issue backlog, or when the user says "review oldest".
---

# Review oldest

Work one issue, end to end, with two adversarial gates: one before you write
code and one before you close anything. The gates exist because the two
cheapest ways to waste a day are fixing a problem that was never real, and
closing an issue on a fix that does not work.

## The loop

```
oldest open issue
      │
      ├─ gate 1: is the problem real?  ──── no ──→ close, explain why
      │            (adversarial)
      ↓ yes
   branch <N>-<slug>, fix, push, open PR "Closes #N"
      │
      ├─ gate 2: is it actually fixed? ──── no ──→ iterate, or report and stop
      │            (adversarial)
      ↓ yes
   merge to main — the issue closes itself
```

## 1. Take the oldest open issue

```
mcp__github__list_issues  state: OPEN, orderBy: CREATED_AT, direction: ASC, perPage: 5
```

Take the first result. Read it in full, including comments — someone may have
already disputed it or started work.

**Skip it and take the next** if it is assigned to somebody, has human activity
in the last few days, or is explicitly a discussion rather than a defect. Say
which issue you skipped and why.

State the issue number and title before going further, so the user can redirect
you if it is not the one they meant.

## 2. Gate 1 — is the problem real?

Dispatch a **separate agent** via the Agent tool. This is the whole point: the
agent that will write the fix must not be the agent that decides the fix is
needed. Fresh context, no investment in the answer.

Prefer a project agent from `.claude/agents/` whose scope matches the files in
question; otherwise `general-purpose`.

Brief it to attack the claim, not to confirm it:

> Issue #N says: `<paste the claim, not your summary of it>`
>
> Your job is to show this is wrong. Re-derive the behaviour from the code as
> it stands on `<branch>` — do not trust the issue's reading of it, and do not
> trust its line numbers. Specifically try to establish any of:
>
> - the described failure cannot actually occur (a guard upstream, a caller
>   that never passes that input, a branch that is unreachable)
> - it was already fixed since the issue was filed
> - the issue misread the code, the API, or the tooling
>
> Where the claim can be settled by running something, run it and paste the
> output. Reasoning about what a command would print is not evidence.
>
> Separately, say what the issue asks for: a defect fix, a new feature, or a
> change to what every game gets because one game wants it otherwise
> (CLAUDE.md, "This is a public project").
>
> Return one verdict — REAL, NOT REAL, ALREADY FIXED, or UNDETERMINED — with
> the evidence that decided it, and what the issue asks for.

Four verdicts, not two. A forced binary turns thin evidence into a confident
wrong answer, and `UNDETERMINED` is the honest outcome when a claim depends on
runtime behaviour this environment cannot exercise (a device, a real CI run, a
slow network).

## 3. If the problem is not real

Close it. Comment first, explaining what the reviewer found — the person who
filed it deserves to know *why*, in enough detail to disagree.

```
mcp__github__add_issue_comment  issue_number: N, body: <the explanation>
mcp__github__issue_write        method: update, issue_number: N, state: closed,
                                state_reason: not_planned   (or: completed, if already fixed)
```

The comment says which of the three it was — cannot occur, already fixed, or
misread — and shows the evidence. Link the commit if it was fixed since filing.

On `UNDETERMINED`: **leave the issue open.** Comment with what the reviewer
established, what it could not, and exactly what would settle it (a device, a
CI run, a specific measurement). Then stop and tell the user. Do not guess, and
do not fix speculatively — a fix for an unconfirmed problem is a change with no
way to tell whether it helped.

## 4. If the problem is real: fix it

Smallest change that addresses the **root cause**, not the symptom. Stay inside
the issue's scope: if the fix keeps growing, or you find a second bug on the
way, stop, fix only what the issue describes, and report the rest.

Many games share this launcher, so what the issue asks for shapes the fix:

- **A change to what every game gets**, for one game's sake: the fix is a
  choice that game can make, and the current behaviour stays the default.
- **A new feature**: it may be on by default, but a game must be able to turn
  it off.
- **Unclear** whether it is a defect or a preference: ask the user before
  writing code.

Before committing, run whatever this repo actually checks:

```bash
bash ci/collect_changes.sh && bash ci/prepare_build.sh   # in a scratch copy
python3 -m py_compile ci/make_manifest.py
bash -n ci/*.sh
shellcheck --severity=warning ci/*.sh                    # if installed
~/godot/godot --headless --path . --import && \
  bash ci/check_boot.sh                                  # if Godot is installed
```

Judge a boot by what it logs, not by its exit status alone: Godot exits 0 after
a parse error, a bad preload or a broken scene reference (#71), so a bare
`--quit-after` boot passes on all three. `ci/check_boot.sh` fails on the error
lines, and on a boot that exits non-zero or never ends.

Say which of these you actually ran. If a tool is missing from the environment,
say that rather than implying the check passed.

### Branch and PR

Branch off `main`, named the way GitHub names a branch created from an issue —
the number, then the slugified title:

```bash
git fetch origin main
git checkout -B "<N>-<slugified-issue-title>" origin/main
```

Commit, push, and open a pull request whose body contains the closing keyword:

```
mcp__github__create_pull_request  base: main, head: <N>-<slug>,
                                  title: <what changed, not the issue title>,
                                  body: "Closes #<N>" + what changed and why
```

The branch name is convention — it makes the link obvious to a human reading
the branch list. `Closes #<N>` is what actually does the work: it puts the PR
in the issue's timeline and closes the issue automatically when the PR merges.

Then `mcp__Claude_Code_Remote__subscribe_pr_activity` and drive it to green.

## 5. Gate 2 — is it actually fixed?

Dispatch a **separate agent again**, and not the one that wrote the fix. An
agent reviewing its own patch grades its own homework.

> Issue #N described: `<the original claim>`
> Commit `<sha>` claims to fix it. Diff: `<the diff>`
>
> Your job is to show the issue is still exploitable, or that the fix broke
> something. Try to:
>
> - trigger the original failure against the patched code
> - find an input or path the fix misses — it may have closed one route to the
>   bug and left another
> - find a regression the change introduces
> - confirm it treats the root cause rather than masking the symptom
> - find a change to what every game gets that a game cannot turn off or
>   choose against (CLAUDE.md, "This is a public project")
>
> Run the repo's checks. Paste output, not predictions.
>
> Return FIXED, NOT FIXED, or FIXED WITH NEW PROBLEMS, plus evidence.

**FIXED** → step 6.
**NOT FIXED** → take the finding seriously, revise, and re-run this gate. Two
rounds is normal. If a third round is needed, stop and tell the user what keeps
failing — repeated failures usually mean the diagnosis is wrong, not the patch.
**FIXED WITH NEW PROBLEMS** → fix those too if they are in scope; if not, file
them and say so in the closing comment.

## 6. Merge

Merging the PR is what closes the issue — `Closes #<N>` does it automatically,
so do **not** close the issue by hand on this path.

```
mcp__github__merge_pull_request   pullNumber: <PR>
mcp__github__issue_read           issue_number: N      # confirm it actually closed
```

Comment on the PR before merging: what the root cause turned out to be, what
changed, and how it was verified. If the adversarial review found something you
chose not to address, say so there rather than leaving it for someone to
discover.

If the merge lands but the issue is still open — a typo in the keyword, a PR
retargeted at another base — close it by hand with `state_reason: completed`
and link the merge commit. Never leave a merged fix with an open issue behind
it.

Leave nothing on a branch. Once merged, the work lives on `main` and the
feature branch is deleted.

Every comment ends with the attribution footer:

```

---
_Generated by [Claude Code](https://claude.ai/code)_
```

Then report to the user: the issue, the verdicts from both gates, what changed,
and what is now the oldest open issue.

## Rules

- **Never close an issue a gate did not clear.** No verdict, no close. This is
  the one rule the skill exists to enforce.
- **Never leave the work on a branch.** A run ends with the fix merged to `main`
  and the branch gone, or with an explicit report of what blocked the merge.
- **Never let the fixer review the fix.** Separate agent, every time.
- **Never treat reasoning as evidence** where a command could settle it. This
  repo's findings are mostly testable in a scratch copy — use one.
- **Never skip, disable, or weaken a check** to make a fix pass.
- **One issue per run.** Finish it, report, stop. Do not roll on to the next.
- **Do not widen the issue.** A fix that touches files the issue never mentioned
  needs a sentence explaining why, or it should be split out.
