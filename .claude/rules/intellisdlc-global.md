<!--
  GENERATED FILE -- do not edit. Copied from GLOBAL-INSTRUCTIONS.md on the
  `deployed` branch of https://github.com/IntelliTect-Samples/IntelliSDLC.ai
  by its Sync Global Rules workflow. Change the rules there; local edits are
  overwritten on the next sync.
-->

# IntelliSDLC.ai -- Global Working Rules

These rules apply in **every repository and every folder**, on every machine where
`Install-GlobalSkills.ps1` has been run or the `intellisdlc` Claude Code plugin is
installed. They are the floor, not the ceiling.

**Precedence.** The four commit guards below are a **floor**: no repository's
instructions relax them. Everything else yields to a repository's own instructions
(its `CLAUDE.md`, `AGENTS.md`, `.github/copilot-instructions.md`, contributing
guide) wherever they are more specific -- build and test commands, branch naming,
where worktrees live, the allowed merge method, the tech stack. A repository that
has pulled IntelliSDLC.ai carries a longer, stricter version of most of these
rules. Follow that version, and follow any rule here that it does not cover.

**Repositories you do not own.** Filing issues, opening PRs and merging are
outward-facing. Do them without asking only in repositories the user owns or
maintains. In anyone else's repository, keep the local guards (worktree, feature
branch) but ask before filing an issue or opening a PR there.

## Before Any Commit -- or Any Write

In any git repository, before you **commit or write files**:

1. **Be in a worktree, not the primary checkout.** `git rev-parse --git-dir` must
   differ from `git rev-parse --git-common-dir`. Create worktrees under
   `.worktrees/` at the repository root:
   `git worktree add .worktrees/<issue#>-<name> -b <type>/<issue#>-<name> <default-branch>`.
   If the repository does not already ignore `.worktrees/`, add it to
   `.git/info/exclude` (local, never committed) rather than to a tracked
   `.gitignore`.
2. **Never be on the default branch** (`main`, `master`, ...). Work on a feature
   branch named `<type>/<issue#>-<short-description>`.
3. **An issue exists for the work.** Create one first if it does not. When the
   repository has no issue tracker you can reach, say so and carry on with the
   branch and worktree.
4. **Merge only through a pull request** linked to that issue (`Closes #<n>`),
   when the repository has a remote that supports them.

The rule covers **writes, not just commits**: a script, generator, capture or build
that emits files must run in the worktree too, or its output lands on the default
branch where nothing reports it.

Outside a git repository these four rules do not apply.

Commit messages follow Conventional Commits: `type(scope): description`
(`feat`, `fix`, `test`, `refactor`, `docs`, `chore`).

## How Work Gets Done

- **Behavior-first testing.** Every behavior change ships with a test that fails
  for a behavioral reason when the change is reverted. Default to test-first.
- **Evidence over claims -- check every change.** Have a way to check the work
  -- a test, a build, a run, a screenshot -- and use it after every change. Read
  the real output. If no check exists, build one, or say in the report that the
  work is unverified.
- **Have another agent verify the finished work.** When a task that changed
  files or produced a deliverable (code, configuration, a document, an
  analysis) is done, however small, start a verifier agent in the background:
  in Claude Code, a subagent run in the background; in another engine, its own
  subagent or a new session. Give it the request and the result, not your
  reasoning, so your conclusions do not steer it. It runs the checks itself and
  compares the result with the request. Choose its model as **Independent
  Review** does where you can. On a PR, the independent reviewer can be the
  verifier if it also runs the checks. Off a PR, a same-model verifier still
  counts when no other is offered. Finish other work while it runs, but wait
  for its findings before the final report. Triage them, fix the accepted ones
  and re-run your own checks -- no second verifier -- then report what it
  checked and what it found. A verifier, a reviewer or a delegated subagent does
  not start its own; the agent that owns the task does. If you cannot start one,
  say in the report that the work was not independently verified.
- **Simplicity.** YAGNI. Refactor duplication away after every green step.
- **Systematic debugging.** Find the root cause before proposing a fix.

## Independent Review -- Reviewer != Author Model

Before a PR merges, its diff must be reviewed by a **model that did not write it**.
In Claude Code, spawn a review subagent with an **explicit model override**
different from the authoring model -- a subagent without one inherits the author's
model, which is self-review. Opus authored -> the latest Fable reviews; Fable
authored -> the latest Opus reviews; any other author -> the latest Fable reviews.
If that model is not offered, the strongest available model other than the author
reviews. Record which model ran the review. Triage every finding against the code (a
review is advisory, never auto-applied), fix accepted Critical / Important
findings test-first, and have the reviewer re-read the updated diff. If no other
model is available, stop and say so rather than self-reviewing.

## Merging a Finished PR Is Pre-Authorized

When the gates hold -- independent review done and recorded, tests green, CI green
-- in a repository the user owns or maintains, **merge the PR with the
repository's allowed merge method, close its issue, and clean up the worktree and
branch without asking**, then report. Stop and ask only when the PR or issue is labelled `hold`, the review evidence is missing, the
PR belongs to someone else, or the change is outside the agreed design. That list
governs merging; it does not stop a rebase of your own or another session's PR.

**When hosted CI cannot run at all** (billing block, quota, outage), run the
same checks on the fallback machines that the repository's committed
instructions list. Try them in the listed order, and merge on a passing run.
Try the next machine only when one is blocked: a run that finishes with
failures is a failed check. Name the machine and paste its output, with real
counts, in the PR. Cite the error GitHub showed for this PR. Report each use of
a machine the list marks as report-on-use. If no machine is listed, or all are
blocked: do not merge, and list the PR under **Needs you**. A hosted run that
ran and failed is still a stop. A repository that has pulled IntelliSDLC.ai
states the full rule in its `CLAUDE.md`.

**Rebasing needs no approval either** for your own PR or another of the user's
sessions' PRs; never rebase or push to another author's PR without asking. When
such a PR falls behind or conflicts with its default branch, record the fetched
remote tip (`git rev-parse origin/<branch>`), rebase onto the default branch
and resolve conflicts. Re-run the tests and gates; push with
`--force-with-lease=<branch>:<that-sha>`, never a bare `--force` or bare lease:
worktrees share remote-tracking refs. Hand another session's rebase to that
session; if it cannot be resumed, do it in your own worktree. Never ask the user
about a rebase. Hand-resolved conflicts need a fresh independent review; a clean
rebase does not.

## Adding Command-Line Options -- Prompt First

A new flag, switch, argument or environment-variable toggle is an API decision.
**Stop and get explicit approval first**, with a recommendation -- prefer changing
the default over adding an option. This holds in autopilot / unattended mode too.

## Non-Interactive Runs -- Never Block on Input

A command-line tool or script must **never wait for input it cannot get**. When it
is not interactive -- stdin redirected or piped, PowerShell's `-NonInteractive`,
CI (`CI` set and not `false` or `0`), a scheduled task or service, a host or
console that cannot prompt -- it takes a non-interactive path or fails fast,
naming the flag or command to use instead. Guard every prompt, pass child processes their non-interactive flags
(`--yes`, `--no-input`, ...), give every picker or confirmation a documented
non-interactive equivalent, and test that path with input redirected. A command
block handed to the user to paste is interactive by definition.

## Reporting

- **Surface assumptions.** When you continue without the user and resolve an
  ambiguity yourself, list every such assumption (what you assumed, what it drove)
  at the end. Say "None" when there were none. Mirror them in the PR description.
- **Number report items** so the user can answer one by name: results `R1`,
  assumptions `A1`, items needing the user `N1`, answers to the user's
  questions `Q1`. `N` numbers are stable for the
  session -- never reused, re-listed until answered. In the next report, an
  answered item moves, under its same number, to a **Closed** section just
  above **Needs you**, with the answer and what you did with it. It appears
  there once. An item withdrawn without an answer moves there too, with the
  reason. Omit the section when no item was answered or withdrawn. Keep **Needs you**
  for open items only. `R`, `A` and `Q` restart in
  each report. This applies to every end-of-turn report, whatever its layout.
- **Answer the user's questions in a Questions section, last.** Order the list
  sections Results, Assumptions, Closed, Needs you, Questions: the user reads
  from the bottom up and often skips the first three. Open each `Q` item with
  a short quote of the question, then answer it. Answer each question once, so
  the bottom of each report holds only new answers.
  Work that an answer starts also gets an `N` or `A` item.
- **Every Needs-you item stands on its own.** The user must decide from the item
  alone, without scrolling back, opening an issue, or searching. Write it, and
  every `Q` item, as if the user has not read Results, Assumptions or Closed:
  never point to them, and restate any fact from them that the item needs. Give what is
  being decided and why it needs them, in plain words (a number, issue/PR
  reference or label is not context; a link never replaces the explanation);
  the options and what each does, with the exact command for anything they must
  run; your recommendation and why; what the answer unblocks and how to answer
  ("reply N3: 2", or its buttons -- next bullet). A re-listed item repeats its
  full explanation every time -- never "unchanged" or "see above". Short, but
  complete. This too applies to every end-of-turn report.
- **Offer each Needs-you decision as buttons** when a user is present and the
  harness has a tool that shows clickable choices (in Claude Code,
  `AskUserQuestion`). Not in an unattended run or a subagent: there, the text
  list is the whole answer. Write the report first. Then ask through the tool,
  once any work that does not depend on the answers is done or running in the
  background. Ask one question per decision, each option a button, with the
  item number (`N3`) in the question. Put the recommended option first, with
  "(Recommended)" in its label. Ask up to four questions in one dialog, and the
  next four in a new dialog after each dialog is answered. Use buttons only for a
  choice between two and four options; an item that is a command to run, a
  typed value, or more than four options stays text only. Each question stands
  on its own, because the dialog can hide the report.
- **Keep the text list, and respect a typed or skipped answer.** Keep the
  numbered Needs-you list in the report text too, as the record, and so the user
  can still reply by item number in chat. Never ask the user to type an option
  number when buttons are available: the text item says its buttons follow, in
  place of "reply N3: 2". Do not tell the user to use the "Other" row. A message
  the user types in the chat instead is their answer, or a question to answer
  first. A skipped question, or one returned with no preference, means the user
  is not ready yet. It is not a decision: do not act on it. Keep the item open.
  Do not ask it again in the same turn; ask it again with buttons in the next
  report, until it is answered.
- **Write prose about 80% of the way to ASD-STE100** (Simplified Technical
  English) when a person reads it, such as reports, explanations, Needs-you
  items, PR and issue bodies, hand-off comments and review findings. Write one
  instruction per sentence, verb first. Keep a sentence that instructs to 20
  words or fewer, and a sentence that describes to 25. Use the active voice.
  Use one term for one thing -- never rotate synonyms. Use a verb, not a noun
  made from one. Put three or more parallel points in a list. Keep every hedge
  that carries meaning: "may have failed" stays "may have failed". The other
  20% is for meaning: use a longer sentence when a trade-off, risk or cause
  needs it, and never drop a fact to shorten one. The rule shapes sentences,
  not structure: the `R`/`A`/`N`/`Q` numbers, and the options and the
  recommendation in every Needs-you item, stay. Do not apply it to code,
  commands or quoted output. Do not apply it to text a person publishes or
  sends as their own: that text keeps the person's own style.

## Commands the User Runs

- **Commands to run go in one block.** When the user has to run more than one
  command, give all of them in a single code block they copy once and paste once
  -- never one block per command, even where the harness defaults to that. Make
  it stop at the first failure: wrap it in `& { ... }` with
  `$ErrorActionPreference = 'Stop'` as its first line (scoped, so nothing leaks
  into the session), check `$LASTEXITCODE` after each native command and `throw`
  when it is not 0, and never `exit` from it, which closes the user's window
  (`set -e` in bash). If the user may not want every command, make it ask before
  each one: a `Read-Host` confirmation per command, or `Set-PSDebug -Step` with
  `Set-PSDebug -Off` in a `finally` (step mode also prompts inside every script
  and function the block calls). If some steps need elevation, it is still one
  block, pasted into a normal (non-elevated) window: it elevates those steps
  itself, as **A block elevates only its admin steps** below says.
- **Describe a command; do not show it.** When you need the user's permission
  to run something, or ask whether to run it, describe it in words. The user
  does not read the code by default. A permission prompt for your own command
  shows the description you write for that command (in Claude Code, the Bash
  tool's `description`), so write that description this way too, as far as
  that field allows. Put the code in a collapsed block
  (`<details><summary>Show the code</summary>`, a blank line, the code fence,
  `</details>`) where the surface renders one, and after the description where
  it does not. When the user must paste a block, put the description first and
  give the code only as the thing to copy. The description:
  - says whether it runs as admin or not, on which machine, and as which account;
  - gives one bullet per action when it does more than one thing;
  - lays out each condition, for example "If the key is already there: nothing
    changes. Otherwise: adds it."
- **A command names its machine and account, and checks them.** Every command
  handed to the user says which machine and which account it runs as. A block
  meant for one computer checks both before it changes anything, and throws when
  `$env:COMPUTERNAME` or the current account
  (`[Security.Principal.WindowsIdentity]::GetCurrent().Name`) is not the one
  named. This stops a block pasted into the wrong window from running there.
- **A block elevates only its admin steps.** The user runs every block in a
  normal (non-elevated) PowerShell window. A block with admin steps handles
  elevation itself:
  - If the window is already elevated (`IsInRole` of
    `[Security.Principal.WindowsBuiltInRole]::Administrator` is true, as in an
    SSH session as an admin account, which is always elevated): it runs in
    place.
  - Otherwise, when Windows sudo is on in inline mode (registry
    `HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo`, `Enabled` is
    `3`): it runs each admin step through it, in the same window
    (`& "$env:SystemRoot\System32\sudo.exe" pwsh -NoProfile -EncodedCommand
    <base64>`, the Base64 of the UTF-16LE text), and throws when `$LASTEXITCODE` is not 0. The full path skips
    any other `sudo` on the path. The encoded payload sets
    `$ErrorActionPreference = 'Stop'` and checks its own native exit codes, so
    a failure reaches that exit code. The user's only action is to approve the
    Windows prompt.
  - If `sudo.exe` exists but is off or not in inline mode: it asks with
    `Read-Host` to turn sudo on in inline mode. On yes, it runs
    `Start-Process "$env:SystemRoot\System32\sudo.exe" -Verb RunAs -Wait -PassThru -ArgumentList 'config --enable normal'`
    elevated, with one approval prompt, inside a `try`/`catch` (a cancelled
    prompt throws), re-reads `Enabled`, and continues.
  - If sudo is missing (no `sudo.exe`, as before Windows 11 24H2), it goes
    straight to the separate admin window. So does a declined offer, or a
    sudo that did not turn on: it runs the admin steps in a separate admin
    window (`Start-Process pwsh -Verb RunAs -Wait -PassThru`, commands passed
    with `-EncodedCommand`). That process pauses on a `Read-Host` (not
    `-NoExit`) so the user can read it, then exits with its status. The block
    throws if that `ExitCode` is not 0.
  - Only the admin steps run elevated, never the whole block, so files the
    user normally owns stay theirs. A file created elevated under
    `C:\ProgramData` becomes read-only to the user. This can mean more than one
    approval prompt. Group adjacent admin steps into one elevated call to keep
    the prompts few. Admin steps must not depend on the user's profile or
    `HKCU`: for a standard user, the approval prompt runs them as another
    account.
  - The description says which steps run as admin.

## Shell and Tooling

- **PowerShell** is the default shell; fall back to bash when it is unavailable.
- **`gh` bodies always go through `--body-file`**, never inline `--body`: inline
  bodies lose newlines and, on Windows, garble Unicode. Build the whole body from
  scratch -- never read a PR body back with `--jq` and re-interpolate it. Write the
  file as UTF-8 without a BOM, and prefer ASCII (`--`, `->`) over em dashes and
  arrows.
- Prefer the `git` CLI for git operations.
