# Ephemeral Windows runner

A self-hosted GitHub Actions runner for this repository where **every job runs
in a fresh Windows Server LTSC 2025 container** with Hyper-V isolation,
which is deleted when the job ends.

| File | Role |
|---|---|
| `Dockerfile` | Windows Server ltsc2025 + PowerShell 7 + MinGit + the Actions runner (no bash: `shell: bash` steps will not work) |
| `entrypoint.ps1` | Container entrypoint: `run.cmd`, one job, exit |
| `RunnerLauncher.psm1` | Helpers: JIT config request, `docker run` arguments, DPAPI token store |
| `Start-EphemeralRunnerLoop.ps1` | Loop: get a JIT config, `docker run --rm`, repeat |
| `Install-Winget.ps1` | Run by a job: puts winget on the PATH, because the image has no App Installer |
| `Install-RunnerHost.ps1` | One-time host setup (elevated, idempotent, never reboots) |

## How it works

The launcher runs as a scheduled task (at startup, as SYSTEM). Each iteration
asks GitHub for a **just-in-time runner config** (`generate-jitconfig`), which is
single-use by design, and starts
`docker run --rm --isolation=hyperv ... scoop-runner:ltsc2025`. The runner picks
up one job, exits, and Docker removes the container. The config travels in
`ACTIONS_RUNNER_INPUT_JITCONFIG`, passed by name, which the runner reads and removes
from its environment, so it never appears on a command line or to job steps.

Docker images and containers live in `D:\docker` (`data-root`). Rerunning the setup
script rebuilds the image when the Dockerfile or entrypoint changed and restarts
the launcher when its code changed.

Hyper-V isolation is required on a Windows 11 host: the ltsc2025 image's build
(26100) differs from the host's, which process isolation does not allow.

## Setup (elevated PowerShell, on the host)

1. Create a fine-grained PAT scoped to this repository with
   **Administration: read and write** (needed to create JIT runners).
2. In an elevated PowerShell 7 window, from the repo root:
   `$env:SCOOP_RUNNER_TOKEN = Read-Host -MaskInput 'PAT'; .\scripts\runner\Install-RunnerHost.ps1; Remove-Item Env:SCOOP_RUNNER_TOKEN`
   (the prompt keeps the PAT out of PSReadLine history).
   * If the Containers feature was off, the script enables it with
     `-NoRestart`, then **stops** before storing anything and asks for a
     reboot. It never reboots on its own. Reboot, then run the same command
     again.
3. The run after the reboot stores the token, installs Docker Engine, builds the image and starts the
   `ScoopBucket ephemeral runner` task. Log:
   `%ProgramData%\scoop-runner\launcher.log`.

The runner registers with labels `self-hosted, Windows, X64,
servercore-ltsc2025`. Point a job at it with
`runs-on: [self-hosted, servercore-ltsc2025]`. The label keeps its first name,
because workflows on open branches use it. The image is the full Windows Server
one: winget needs Windows classes that Server Core does not have.

`.github/workflows/validate-installs.yml` installs every package here after each
merge. `.github/workflows/fallback-ci.yml` runs the PR checks here when GitHub-hosted
runners cannot run. See **Local CI Fallback** in
`.github/instructions/project.instructions.md`.

This repository is public, and a fork PR can edit a workflow to use these labels.
Keep **Require approval for all external contributors** on in Settings, Actions,
General, so that no such run starts without the owner.

## What cannot run here

- **Apps from the Microsoft Store**: a job has no Store sign-in.
- **App packages for one user** (`Add-AppxPackage`, App Installer itself): a job
  has no signed-in session, so Windows refuses with `0x80073D19`.
- **App packages that need the Windows Firewall service**, such as Notion and
  Microsoft Teams (`0x800706D9`): Windows keeps that service disabled in a
  container. Other app packages for all users do install.
- **Tailscale**: its Windows service does not start in a container, so its
  installer fails.
- **Anything that needs a window or a person**, such as a wizard or a sign-in.
- **Checks that expect Visual Studio**: GitHub's image has it, this one does not.

## Tests

```powershell
Invoke-Pester .\scripts\runner\RunnerLauncher.Tests.ps1
```

These cover the launcher helpers without Docker. The Dockerfile and the host
setup can only be exercised on a host with Containers and Docker enabled.
