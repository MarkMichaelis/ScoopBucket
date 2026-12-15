@{
    # Declarative post-install verification hints consumed by
    # ManifestInstall.Tests.ps1. One entry per single-package <name>.json
    # manifest in bucket/ that participates in the data-driven harness.
    #
    # Fields:
    #   Verify              — 'Cli' | 'GetProgram' | 'Choco' | 'Custom' | 'Scoop'
    #                         (defaults to 'Scoop' when the entry is omitted)
    #   Cli                 — bare command name when Verify='Cli'
    #   Pattern             — Get-Program -Filter glob when Verify='GetProgram'
    #   ChocoPackage        — chocolatey package id when Verify='Choco'
    #   Script              — scriptblock returning a truthy value when
    #                         Verify='Custom'. Runs after install + idempotent
    #                         checks.
    #   Manual              — $true to mark the case with the 'Manual' tag
    #                         (excluded from CI Heavy runs)
    #   PreserveIfInstalled — $true to skip the BeforeAll `scoop uninstall`
    #                         step (for heavyweight / destructive packages).
    #                         Also skips the 'installs from the local manifest'
    #                         assertion when the package is already present.
    #   Reason              — free text rationale (carries forward the inline
    #                         comments that lived in the old per-package
    #                         Tests.ps1 files).
    #
    # Manifests intentionally NOT covered by this table:
    #   * Declarative bundles (OSBasePackages, DeveloperBasePackages, etc.) —
    #     exercised by Bundles.Tests.ps1.
    #   * Bespoke manifests with one-off Pester files (McAfeeUninstall, Git
    #     Config*, AddLocalRepoBucket, AddMarkMichaelisScoopBucket).
    #   * Manifests whose only signal is "scoop reports it installed" — they
    #     pick up the default Verify='Scoop' behaviour without an entry.

    # --- Cluster A: Test-Command '<cli>' ----------------------------------
    Aspire                     = @{ Verify = 'Cli'; Cli = 'aspire' }
    DbxCli                     = @{ Verify = 'Cli'; Cli = 'dbxcli' }
    PowerShellCore             = @{ Verify = 'Cli'; Cli = 'pwsh' }
    Chocolatey                 = @{ Verify = 'Cli'; Cli = 'choco' }

    # --- Cluster B: Get-Program '*pattern*' --------------------------------
    SmugMug                    = @{ Verify = 'GetProgram'; Pattern = '*SmugMug*' }
    Epubor                     = @{ Verify = 'GetProgram'; Pattern = '*Epubor*' }
    AdobeLightroomClassic      = @{ Verify = 'GetProgram'; Pattern = '*Lightroom*' }
    GeoSetter                  = @{ Verify = 'GetProgram'; Pattern = '*GeoSetter*' }

    # --- Cluster C: per-user MSIX verification ------------------------------
    PowerShellCorePreview      = @{ Verify = 'Custom'; Script = { [bool](Get-AppxPackage -Name 'Microsoft.PowerShellPreview*' -ErrorAction Ignore) }
                                    Reason = "Manifest installs winget Microsoft.PowerShell.Preview, which is MSIX-only and installs per user (#636). Its pwsh is not uniquely named, so check the Appx package." }

    # --- Cluster D: Custom one-liner verification --------------------------
    EnableHybernate            = @{ Verify = 'Custom'; Script = { ((powercfg /AVAILABLESLEEPSTATES) -join "`n") -match 'Hibernate' } }
    EnableSudo                 = @{ Verify = 'Custom'; Script = { -not (Test-Path "$env:SystemRoot\System32\sudo.exe") -or [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' -Name Enabled -ErrorAction Ignore).Enabled -gt 0 } }
    SetPowerConfiguration      = @{ Verify = 'Custom'; Script = { ((powercfg /GETACTIVESCHEME) -join "`n") -match 'Power Scheme GUID' } }
    OpenSSHServer              = @{ Verify = 'Custom'; Manual = $true; PreserveIfInstalled = $true
                                    Script = {
                                        # NetSecurity lives in the Windows PowerShell module folder, which a replaced PSModulePath can drop (#611).
                                        Import-Module (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules\NetSecurity') -ErrorAction SilentlyContinue
                                        $sshd = Get-Service sshd -ErrorAction SilentlyContinue
                                        $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
                                        ($sshd.Status -eq 'Running') -and ([string]$sshd.StartType -in @('Automatic', 'AutomaticDelayedStart')) -and ([string]$rule.Enabled -eq 'True')
                                    }
                                    Reason = "Opens inbound TCP 22, so it runs only by hand on a machine meant to accept SSH. Uninstalling stops sshd, which would cut off a test run over SSH, so an installed server is kept." }
    SshOwnerAccess             = @{ Verify = 'Custom'; Manual = $true; PreserveIfInstalled = $true
                                    Script = {
                                        $name = $env:COMPUTERNAME.ToLowerInvariant()
                                        $null = ssh -o BatchMode=yes -o ConnectTimeout=20 $name 'exit 0' 2>$null
                                        $LASTEXITCODE -eq 0
                                    }
                                    Reason = "Trusts the shared key for an administrator account and needs the owner's Dropbox-shared key, so it runs only by hand on one of the owner's PCs. Uninstalling would cut off the SSH access other sessions rely on, so an installed one is kept." }
    RemapShiftLockToWindowsKey = @{ Verify = 'Custom'; Script = {
                                        $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Keyboard Layout'
                                        $value = (Get-ItemProperty -Path $key -Name 'Scancode Map' -ErrorAction Ignore).'Scancode Map'
                                        [bool]$value
                                    } }

    # --- PowerShell modules ------------------------------------------------
    # (PSCompletions hint removed in #241 along with the PSCompletions.ps1 bundle.)

    # --- Manual / heavyweight installs -------------------------------------
    ChatGPT                    = @{ Verify = 'Custom'; Manual = $true
                                    Script = { [bool](Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue) }
                                    Reason = "ChatGPT.ps1 installs Microsoft Store product 9PLM9XGG6VKS (Appx package OpenAI.Codex) through winget's msstore source, which hosted Windows Server runners cannot reach. Not ChatGPT Classic's OpenAI.ChatGPT-Desktop (#511)." }
    Gemini                     = @{ Verify = 'Custom'
                                    Script = { $null = winget list --id Google.GeminiDesktop --exact --accept-source-agreements 2>$null; $LASTEXITCODE -eq 0 }
                                    Reason = "Gemini.ps1 installs Google's Gemini desktop app from winget (Google.GeminiDesktop, user-scope nullsoft). Not the Google app for desktop it installed before #534." }
    MicrosoftCopilot           = @{ Verify = 'Scoop'
                                    Reason = "Manifest is a no-op: it only emits a Write-Warning noting that the consumer Copilot desktop app is built into Windows 11. No external app to verify; post-install assertion is limited to scoop bookkeeping." }
    VisualStudio2026Enterprise = @{ Verify = 'Custom'; Manual = $true; PreserveIfInstalled = $true
                                    Script = {
                                        # Full path: vswhere is no longer on PATH once choco is gone (#636).
                                        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
                                        if (Test-Path -LiteralPath $vswhere) {
                                            $installations = & $vswhere -prerelease -products '*' -property installationPath 2>$null
                                            [bool]($installations | Where-Object { $_ -match '2026' })
                                        } else {
                                            [bool](Get-Program -Filter '*Visual Studio*2026*')
                                        }
                                    }
                                    Reason = "Uninstalling Visual Studio is destructive; if already installed, skip the install assertion (idempotency check still validates re-run)." }
    WSLUbuntu                  = @{ Verify = 'Custom'; Manual = $true; PreserveIfInstalled = $true
                                    Script = {
                                        # `wsl --list --quiet` emits UTF-16; drop the NULs so -match
                                        # operates on plain text.
                                        $distros = ((& wsl.exe --list --quiet 2>$null) | Out-String) -replace "`0", ''
                                        [bool]($distros -match 'Ubuntu-24\.04')
                                    }
                                    Reason = "Uninstalling a WSL distro is destructive; if already installed, skip the install assertion (idempotency check still validates re-run)." }

    # --- Git set-up items (#563) -------------------------------------------
    GitSshAgent                = @{ Verify = 'Custom'; Script = { (Get-Service ssh-agent -ErrorAction SilentlyContinue).StartType -ne 'Disabled' } }
    GitGlobalSettings          = @{ Verify = 'Custom'; Script = { (git config --global --get core.autocrlf) -eq 'input' } }
    GitDebugDiffTools          = @{ Verify = 'Custom'; Script = { [bool](git config --global --get difftool.debug-powershell.cmd) } }
    GitCommitIdentity          = @{ Verify = 'Custom'; Script = { [bool](git config --global --get user.email) } }
    PoshGit                    = @{ Verify = 'Custom'; Script = { [bool](Get-Module -ListAvailable -Name posh-git) } }
    GitLinkSshToData           = @{ Verify = 'Scoop'; Manual = $true
                                    Reason = "Links ~\.ssh to the synced Data folder when ~\.ssh does not exist yet; run it only on a machine meant to share its SSH keys." }
    RcloneRemotes              = @{ Verify = 'Scoop'; Manual = $true
                                    Reason = "Each new rclone remote opens a browser sign-in to one of the owner's cloud accounts; only the owner can complete it (#665)." }
}
