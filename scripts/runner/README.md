# Ephemeral Windows runner

A self-hosted GitHub Actions runner for this repository where **every job runs
in a fresh Windows Server Core LTSC 2025 container** with Hyper-V isolation,
which is deleted when the job ends.

| File | Role |
|---|---|
| `Dockerfile` | Server Core ltsc2025 + PowerShell 7 + MinGit + the Actions runner |
| `entrypoint.ps1` | Container entrypoint: `run.cmd --jitconfig`, one job, exit |
| `RunnerLauncher.psm1` | Helpers: JIT config request, `docker run` arguments, DPAPI token store |
| `Start-EphemeralRunnerLoop.ps1` | Loop: get a JIT config, `docker run --rm`, repeat |
| `Install-RunnerHost.ps1` | One-time host setup (elevated, idempotent, never reboots) |

## How it works

The launcher runs as a scheduled task (at startup, as SYSTEM). Each iteration
asks GitHub for a **just-in-time runner config** (`generate-jitconfig`), which is
single-use by design, and starts
`docker run --rm --isolation=hyperv ... scoop-runner:ltsc2025`. The runner picks
up one job, exits, and Docker removes the container. The config is passed as an
environment variable by name, so it never appears on a command line.

Hyper-V isolation is required on a Windows 11 host: the ltsc2025 image's build
(26100) differs from the host's, which process isolation does not allow.

## Setup (elevated PowerShell, on the host)

1. Create a fine-grained PAT scoped to this repository with
   **Administration: read and write** (needed to create JIT runners).
2. Run `.\scripts\runner\Install-RunnerHost.ps1 -Token <PAT>`.
   * If the Containers feature was off, the script enables it with
     `-NoRestart`, then **stops** and asks for a reboot. It never reboots on
     its own. Reboot, then run it again (the token is not needed again once
     stored).
3. The second run installs Docker Engine, builds the image and starts the
   `ScoopBucket ephemeral runner` task. Log:
   `%ProgramData%\scoop-runner\launcher.log`.

The runner registers with labels `self-hosted, Windows, X64,
servercore-ltsc2025`. Point a job at it with
`runs-on: [self-hosted, servercore-ltsc2025]`.

## Tests

```powershell
Invoke-Pester .\scripts\runner\RunnerLauncher.Tests.ps1
```

These cover the launcher helpers without Docker. The Dockerfile and the host
setup can only be exercised on a host with Containers and Docker enabled.
