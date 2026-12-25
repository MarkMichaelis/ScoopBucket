---
description: 'Project-specific instructions and conventions. Edit this file in the consuming project; it is never overwritten by Pull-SDLC.ai.ps1.'
applyTo: '**/*'
---

<!--
This file is OWNED BY THE CONSUMING PROJECT.

It was created from `project.instructions.md.template` (shipped by
IntelliSDLC.ai) and is never modified by `Pull-SDLC.ai.ps1`.

Use this file for ANY project-specific guidance that AI agents should follow.
The upstream instruction files (`CLAUDE.md`, `.github/copilot-instructions.md`,
`.github/agents/*`, generic `.github/instructions/*`, `.github/skills/*`) must
NOT contain project-specific content -- put it here instead.
-->

# Project Instructions

## Project Overview

ScoopBucket is a personal [Scoop](https://scoop.sh/) bucket of Windows
install/configuration scripts: base package bundles for client, developer, and
AI workflows; an `AIAgents` bundle that wires up Claude/ChatGPT/Gemini/Microsoft
Copilot plus a curated set of MCP servers; and miscellaneous one-shot system
configurations. The target user is a Windows developer bootstrapping a fresh
machine from `install.ps1`.

## Architecture

- `bucket/<category>/` -- Scoop manifests (`*.json`) paired with the PowerShell
  script they install (`*.ps1`) and their Pester tests (`*.Tests.ps1`).
  Categories: `admin`, `ai`, `client`, `developer`, `os`.
- `bucket/*.Tests.ps1` (category-less) -- cross-cutting guard suites that assert
  invariants over the whole bucket: structure, manifest version bumps, bundle
  module-import drift, completion coverage.
- `module/MarkMichaelis.ScoopBucket/` -- the shared PowerShell module every
  script imports via the standard `#region ... bundle module import` header.
- Bundle scripts (`OSBasePackages`, `DeveloperBasePackages`, `ClientBasePackages`,
  `AIAgents`) are the opt-in entry points; individual configurators are
  installable on their own and are also dot-sourced from a bundle.

## Tech Stack

| Layer            | Technology |
|------------------|------------|
| Language/Runtime | PowerShell 7+ (pwsh) on Windows |
| Packaging        | Scoop manifests; Chocolatey, winget, and `Install-Module` as install backends |
| Testing          | Pester v5+ (v6 locally), tag-partitioned `Light` / `Heavy` / `Install` |

## Build, Test, Format

There is no compile step. The test suite is the build.

```powershell
# Fast pre-push gate (what CI's "Light suite" runs)
.\bucket\Invoke-Tests.ps1

# Full integration run -- installs/uninstalls real packages; only on a real dev machine
.\bucket\Invoke-Tests.ps1 -Tag Heavy,Install

# One manifest's tests
.\bucket\Invoke-Tests.ps1 -Pattern <ManifestName> -Tag All

# Manifest version-bump guard (also enforced in CI)
.\Test-ManifestVersionBumps.ps1
```

**Gotcha:** the PR gate (`.github/workflows/ci.yml`) runs `Light` only, plus
`PackagePickerRemovalReal`, `OtherInstallReal` and `PackageMoveReal.Tests.ps1`, each on
a machine of its own. `Heavy`
tests do run in CI, but in `.github/workflows/validate-installs.yml`, which
triggers on push to `main` and `workflow_dispatch` -- i.e. *after* merge, too
late to gate a PR. It always runs in the Windows container on DAKAR (#730), one
job after the other. To run it before a merge:
`gh workflow run validate-installs.yml --ref <branch>`. That workflow also names five specific test files rather than
running every `Heavy` test, so a new manifest's `Heavy` / `Install` tests -- where
`Install-LocalManifest` coverage lives -- get no CI coverage at all until they
are added to it. Run them locally before merging any change to a manifest or its
installer script.

## Local CI Fallback

When GitHub-hosted CI cannot run at all (used-up build minutes, billing block,
outage), run the PR checks on DAKAR, in this order. The checks need Windows, so
do not use a Linux computer. This list is the owner's standing confirmation
(issue #719), so do not ask again each time.

1. **The Windows container on DAKAR.** Start the `Fallback CI` workflow on the
   PR's branch, from any computer:
   `gh workflow run fallback-ci.yml --ref <branch>`. If the branch does not have
   that workflow yet: rebase it first. The workflow runs the version-bump check
   and the Light suite in a fresh container (`scripts/runner/`), and uses no
   GitHub-hosted minutes. Check that the run's commit is the PR's head commit.
2. **DAKAR itself**, only when the container is blocked: the run stays queued
   for 15 minutes, or GitHub refuses to start it. Use a clean worktree at the
   PR's head commit, in an elevated session, because one Light
   test installs through the picker with fake packages that need admin rights
   (#645). Run `.\Test-ManifestVersionBumps.ps1`, then
   `.\bucket\Invoke-Tests.ps1`. The first passes when `$LASTEXITCODE` is 0. The
   second passes when its last line says `Failed: 0`, because it does not throw
   on a failure. Run only the Light suite there. Tests tagged `Heavy` or
   `Install` install and remove real apps, so they run only in a throwaway
   container.

Then:

- Merge on a passing run, when the other gates hold. Put the run's link, or the
  output with real counts, passed and skipped, in the PR, and quote the error GitHub showed for the
  hosted run.
- If the version-bump check fails: run `.\Test-ManifestVersionBumps.ps1 -Fix` in
  the PR's worktree, commit, push, and start the workflow again. Hosted CI makes
  that fix itself; the fallback only checks, because its token cannot write.
- If a setup step fails before the checks start, such as a download: start the
  workflow again once. If it fails again: the container is blocked.
- A run that finishes with failures is a failed check: fix the failure, and do
  not move to the next place.
- The fallback does not cover the package list in a real console
  (`PackagePickerConsole.Tests.ps1`), or the `removal` and `no-second-copy` jobs
  in `ci.yml`. They skip themselves off a GitHub-hosted machine, because they
  need a desktop, or install and remove apps. Say in the PR that they did not run. If the PR
  changes the code that lists, installs or removes packages under `module/`, or
  one of those tests: do not merge until hosted CI runs them, because no other
  check covers it.
- Do not run a PR from a fork in either place: this repository is public, so
  anyone can open one, and the run executes its code on DAKAR. A fork PR waits
  for hosted CI. For the same reason, do not add a `pull_request` trigger to a
  workflow that uses the container, and do not approve a fork PR's workflow run
  when the PR changes a file in `.github/workflows/`. A fork PR can edit
  `ci.yml` to use the container, so keep **Require approval for all external
  contributors** on in Settings, Actions, General. If it is off: list it under
  **Needs you**.
- If both places are blocked: do not merge. List the PR under **Needs you**,
  with what blocked each one.

## Run / Debug

Register the bucket's module against the working tree, then invoke a configurator
directly:

```powershell
.\Register-BucketModule.ps1
& .\bucket\<category>\<Name>.ps1
```

Most scripts self-invoke their primary function on the last line of the file, so
dot-sourcing one runs it. The function name varies by shape (see the checklist
below) -- it is not uniformly `Invoke-<Name>`.

## Key Conventions

Only deviations from and additions to the upstream conventions:

### PR review is done by an Anthropic model, not Copilot

This project **replaces** the `@copilot` review step in the upstream dev loop
(Phase 7, `dev-loop.agent.md` Step 5, and the corresponding
`dev-loop-phase-gate` checklist item). Do **not** run
`gh pr edit <pr-number> --add-reviewer "@copilot"`.

Instead, review every PR with an Anthropic model **other than the one that wrote
the code**, dispatched as a subagent:

- Determine the authoring model from the `Co-Authored-By:` trailer on the
  branch's commits.
- Spawn a review subagent with an explicit `model` override naming a *different*
  Anthropic model (e.g. code written by Opus 5 is reviewed by Sonnet 5).
- Give the reviewer the diff (`git diff main...HEAD`), the linked issue, the
  sibling files that establish the pattern being followed, and any behavior
  already verified by hand, so it spends its effort on uncovered paths.
- Treat its findings as the upstream loop treats Copilot threads: fix, push, and
  re-review until a review introduces zero new findings. Report the findings to
  the user rather than silently acting on all of them -- a subagent's findings
  are not automatically correct.

**Why:** Copilot review adds little on a PowerShell/Scoop codebase whose
correctness lives in shell quoting, idempotency, and Pester tagging, and a model
reviewing its own output reproduces its own blind spots. A second, different
model reads the diff cold.

The rest of Phase 7 is unchanged: CI must be green, the dry run must pass, and
merges are rebase-only via `gh pr merge <n> --rebase --delete-branch`.

### Idempotency contract

**Every script in this bucket must be safely re-runnable** -- a second
invocation must not throw and must not create duplicate links, files, registry
entries, or profile imports. See the "Idempotency contract" section of
`README.md` for the full contract and the patterns that honor it (guarded
`New-Item`, always `git config --global`, `-y`/`--silent` on package managers,
`Get-Command` early-exit guards, read-mutate-write for config files). Run any
new or changed script **twice** locally before pushing.

### Manifest changes require a version bump

Any change to a `bucket/**/*.ps1` shipped by a manifest requires bumping the
`version` in every manifest whose `url` list includes that file -- including
bundle manifests that ship it transitively. `Test-ManifestVersionBumps.ps1`
enforces this and CI fails without it. Versions are `M.NN.000`.

### New script checklist -- pick the right shape first

There is no single template. Three shapes recur, and about a third of the
scripts under `bucket/*/` are one-offs matching none of them cleanly
(`Invoke-GitDiffCode.ps1`, `PowerShellSetup.ps1`,
`PowerToysSettingsBackup.ps1`, `SetPowerConfiguration.ps1`). **Copy the nearest
sibling in the category you are adding to** rather than applying a shape from
elsewhere.

**Package-list shape** (`ChatGPT.ps1`, `Aspire.ps1`, the four top-level bundles):
declares a `$Packages` array and ends by calling the shared engine,
`Invoke-PackageInstall -Packages $Packages -Bundle '<Name>'`. The usual shape
when the job is "install these packages" -- the engine owns install sequencing
and reporting, so the script does not re-implement them.

**Configurator shape** (`GitConfigVSCode.ps1`, `GitConfigBeyondCompare.ps1`,
`GitConfigVisualStudio.ps1`): configures an already-installed tool. Guards on
`Get-Command <tool>`, warns and returns when the tool is absent, then self-invokes
its `Invoke-<Name>` function on the last line.

**Bespoke shape** (`Chocolatey.ps1`, `McAfeeUninstall.ps1`): a single purpose-built `Install-<Name>` /
`Uninstall-<Name>` function, self-invoked on the last line. No `$Packages` array,
no tool guard. Common for installers that drive a vendor bootstrapper or an
uninstall sweep.

A `Get-Command` guard is not a reliable shape marker: five scripts use one, and
they span these shapes -- `Aspire.ps1` uses it mid-script to probe for `dotnet`
rather than as an early-exit guard.

All three shapes share:

- One `bucket/<category>/` directory holding `<Name>.ps1`, `<Name>.json`,
  `<Name>.Tests.ps1`, plus any data file the script reads.
- The verbatim bundle module-import header, copied from a sibling.
  `BundleModuleImportDrift.Tests.ps1` asserts an exact hard-coded count of files
  carrying it, so adding one means bumping that count deliberately.
- Every file needed at runtime listed in the manifest's `url` array -- Scoop
  downloads only the listed files into the app dir, so a data file omitted there
  is missing at install time even though it sits next to the script in the repo.

## Domain Glossary

- **Bundle** -- a manifest whose script dot-sources several individual
  configurators (e.g. `DeveloperBasePackages`, `AIAgents`). Installed by users
  directly; the constituent configurators are also individually installable.
- **Configurator** -- a single-purpose script that configures an already-installed
  tool rather than installing it (e.g. `GitConfigVSCode`, `GitConfigVisualStudio`).
- **Companion** -- a configurator dot-sourced by a parent script, following the
  parent's naming prefix (`GitConfigVSCode` beside `Invoke-GitDiffCode`).
- **Sidecar** -- a generated completion script written alongside a registered CLI
  completion.
- **Light / Heavy / Install** -- Pester tags. `Light` is side-effect-free and is
  the PR gate. `Heavy` and `Install` mutate the machine; `Install` runs only
  locally, and `Heavy` runs locally plus, for five named files, post-merge in
  `validate-installs.yml` (see **Build, Test, Format** above).

## External Dependencies & Secrets

No secrets live in the repo. Scripts shell out to `choco`, `scoop`, `winget`, and
`gh`; `gh` relies on the developer's existing `gh auth login` credentials, and
per-user tool config (e.g. `%APPDATA%\GitHub CLI\config.yml`, `~\.gitconfig`) is
treated as user state the scripts provision but never overwrite wholesale.

## Known Limitations / Don'ts

- Never edit upstream-managed files (`CLAUDE.md`, `.github/copilot-instructions.md`,
  `.github/agents/*`, `.github/skills/*`, and `.github/instructions/*` other than
  this file). Changes there belong in the IntelliSDLC.ai repo.
- Do not assume a green PR check means the change is verified -- the PR gate runs
  `Light` only, and the `Heavy` workflow runs post-merge over five named files.
- Do not use bare `git config`; always `git config --global`.
- Do not expect SSH **key** sign-in for a work (Azure AD / Entra ID) account:
  Win32-OpenSSH does not support it (PowerShell/Win32-OpenSSH#1787). Observed:
  the bare name gets `Invalid user`, `azuread\<name>` gets `Connection reset`.
  Use a local account for SSH automation (see #611).
- Note: on one PC, `Get-/Add-WindowsCapability` failed under PowerShell 7 with
  "Class not registered", while other Windows PowerShell modules did not load
  either; the cause is unconfirmed. Check `$env:PSModulePath` for
  `...\WindowsPowerShell\v1.0\Modules`, or fall back to the elevated
  `dism.exe /Online /Add-Capability /CapabilityName:<name> /NoRestart` (3010 =
  success, restart pending). The `OpenSSHServer` item calls `Add-WindowsCapability`
  today; see #611.
- Do write SSH `authorized_keys` files as ASCII: Windows PowerShell 5.1's `>`
  writes UTF-16, which sshd cannot read. An administrator's keys go in
  `C:\ProgramData\ssh\administrators_authorized_keys` (Administrators and
  SYSTEM only).
- Note: over SSH a Windows PC runs commands through `cmd.exe` (8,191 characters).
  `pwsh -EncodedCommand` avoids quoting problems but grows the script about
  2.7x, so keep it under about 3,000 characters; copy a longer script with
  `scp` and run `pwsh -File`. Observed: run `pwsh -OutputFormat Text`, or
  warnings and errors come back as CLIXML.
- Note: since #610, `Import-ClaudeCodeSettings` merges the committed Claude Code
  settings into a PC's settings one level down, so the PC's own plugins,
  marketplaces and other keys stay. A committed value always wins. The settings
  it applies reach Windows only; a Linux machine needs its own copy.
- Note: observed with Claude Code CLI 2.1.332 (re-check on newer versions):
  after `ref` is added to a marketplace's settings entry, `claude plugin
  marketplace update` reports "not found"; `claude plugin marketplace add
  <owner>/<repo>#<ref>` re-registers it but drops `autoUpdate` from the entry,
  so set it again. `Import-ClaudeCodeSettings` does both steps when `claude` is
  on PATH; this matters only for a manual change.
