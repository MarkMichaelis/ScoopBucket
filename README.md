# ScoopBucket

A personal [Scoop](https://scoop.sh/) bucket of Windows install/config
scripts: base packages for client, developer, and AI workflows; an
`AIAgents` bundle that wires up Claude/ChatGPT/Gemini/Microsoft Copilot
and a curated set of MCP servers; and miscellaneous one-shot system
configurations.

> **Claude Design** has no separate installer: use Claude Code's `/design`
> (and `/design-sync`) to work on design projects in a local folder, or the web
> canvas at [`claude.ai/design`](https://claude.ai/design). It also surfaces in
> the Claude Desktop sidebar once Anthropic enables the rollout for your account.

## Bootstrap

```powershell
iex (irm https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/install.ps1)
```

`install.ps1` needs an elevated shell, so open one (Run as administrator) before
running the command above. From a normal shell it stops without changing
anything. A saved copy of the script can instead ask, then relaunch itself in a
new window through the Windows admin prompt. The web command never relaunches,
because Microsoft Defender blocks an elevated command that downloads and runs a
script.

It installs Scoop, registers this bucket plus `extras`, and installs
PowerShell 7 if it is missing. It does not install Chocolatey: the first
package that needs it installs it on demand (#624). Then, under
PowerShell 7 whichever shell you started from, it opens the **package list**:
every installable item in the bucket as a tree, with the default set and
anything already installed pre-checked. Check what this machine should have,
press Enter to review, and `y` to install (see
[Choosing what to install](#choosing-what-to-install-install-package-with-no-arguments)).
Nothing beyond the engines is installed without your say-so, and re-running the
bootstrap opens the list again with what is installed already checked.

If the machine has no git, the bootstrap first installs a temporary one from
Scoop, because adding a bucket needs git. The `Git` package in OS Base Packages
replaces that copy and `Update-Package` keeps it current like any other package.

Without an interactive console the bootstrap stops after the engines and names
the commands instead. From PowerShell 7 you can install the default set, or
open the list again, at any time:

```powershell
Install-Package -Name '*'   # the default set, no questions
Install-Package             # choose from the list
```

## Idempotency contract

**Every script in this bucket must be safely re-runnable.** Concretely:

- A second invocation must not throw.
- It must not create duplicate links, files, registry entries, or profile
  imports.
- It must not unconditionally reinstall PowerShell modules (no
  `Install-Module -Force` without a guard).
- It is allowed to be slower than the first run — `choco`, `scoop`,
  `winget`, and `Install-Module` will each hit their source and confirm
  "already installed". That is fine.

Patterns we use to honor the contract:

- Wrap `New-Item` (Junction, HardLink, SymbolicLink, Directory) in
  `if (-not (Test-Path …))` *or* use `-Force`.
- Use `git config --global` (never bare `git config`) so re-runs don't
  pollute the cwd repo.
- Always pass `--silent`, `-y`, or `--accept-…` to package managers so
  they exit deterministically.
- Use `Get-Command <cli>` / `Test-Path <marker>` early-exit guards for
  expensive paths (browser-watch installers, Node.js bootstrap, etc.).
- For config files (JSON, TOML), read → mutate the named entry → write,
  rather than appending.

When adding a new script, run it twice locally before pushing — see the
testing notes below.

## Repository structure

Each bundle in this bucket is a Scoop manifest (a `.json` file under
`bucket/`) that points at a sibling `.ps1` script which does the actual
installation work. A single JSON manifest typically corresponds to a
*group* of packages, and the matching `.ps1` enumerates and installs each
member of that group (e.g. `ClientBasePackages.json` →
`ClientBasePackages.ps1`, which installs Kindle, Bitwarden, Dropbox,
etc.). Shared helpers live in the `ScoopBucket` PowerShell module under
`module/MarkMichaelis.ScoopBucket/`, which every bundle script imports at the top.

### `ScoopBucket` PowerShell module

The repo ships a companion PowerShell module under `module/MarkMichaelis.ScoopBucket/`
that exposes a declarative `[Package]` class plus the helpers
`Install-Package`, `Get-Package`, and `Invoke-PackageInstall`. Most
bundles have been migrated to a declarative
`$Packages = [Package[]]@( ... )` collection driven by
`Invoke-PackageInstall`, replacing per-bundle imperative install loops,
ad-hoc completion try/catch boilerplate, and the override map in
`.github/scripts/Get-PackageCommands.ps1` (which now consumes
`Get-Package` directly for migrated bundles and falls back to text
parsing only for legacy ones).

Each migrated bundle now looks like:

```powershell
#region MarkMichaelis.ScoopBucket bundle module import (scoop-portable; see README)
$scoopBucketModule = 'MarkMichaelis.ScoopBucket'
$scoopBucketPsd1 = Join-Path $PSScriptRoot "..\module\$scoopBucketModule\$scoopBucketModule.psd1"
if (-not (Test-Path $scoopBucketPsd1)) {
    $scoopBucketRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $PSScriptRoot '..\..\..' }
    $scoopBucketFound = Get-ChildItem -Path (Join-Path $scoopBucketRoot "buckets\*\module\$scoopBucketModule\$scoopBucketModule.psd1") -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($scoopBucketFound) { $scoopBucketPsd1 = $scoopBucketFound.FullName }
}
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module $scoopBucketModule -Force }
#endregion MarkMichaelis.ScoopBucket bundle module import

$Packages = [Package[]]@(
    [Package]@{
        Name = 'ripgrep'; Installer = 'winget'; Id = 'BurntSushi.ripgrep.MSVC'
        CliCommands = @('rg'); Completion = 'native'
        NativeCommandScript = { rg --generate complete-powershell }
    }
    # ...
)

Invoke-PackageInstall -Packages $Packages -Bundle 'OSBasePackages'
```

The import block is deliberately portable across three run contexts, in
priority order: (1) a repo checkout, where the module lives at
`..\module\...` next to the bundle; (2) a `scoop install`/`update`, where
scoop downloads only the single bundle `.ps1` into
`~\scoop\apps\<bundle>\<version>\` and runs it under `-NoProfile` -- so the
block searches the bucket clone scoop always keeps on disk at
`<scoopRoot>\buckets\*\module\MarkMichaelis.ScoopBucket\...` (preferring
`$env:SCOOP`, else walking up from the app dir); and (3) a by-name
`Import-Module` fallback for machines where the module is already on the
`PSModulePath`. Because a manifest `url` points at its bundle `.ps1`, any
edit to this block requires a minor version bump in the referencing
manifest(s) (see Manifest versioning below).

The `[Package]` class enforces enums on `Installer` / `Source` / `Scope` /
`Completion` and rejects misspelled property names at load time. See
`module/MarkMichaelis.ScoopBucket/Classes/Package.ps1` for the full schema (also
`Package.Validate()` for cross-field invariants).

**`DependsOn` is an install set, not an install order.** Two semantics
catch authors out (#450):

* `Resolve-PackageOrder` **BFS-expands `DependsOn` transitively** whenever
  `-Name` is passed, and `Install-Package` passes `-Name` for every package
  asked for by package name — only its whole-bundle dispatch omits it, and
  that path installs everything regardless. So
  `Install-Package -Name A` where `A.DependsOn = @('B')` installs `B` too,
  plus `B`'s own `DependsOn`, transitively. Listing a heavyweight package
  to express "nice to have it first" silently forces it on anyone who asks
  for the small one — Aspire once listed `'Visual Studio'` and
  `Install-Package -Name Aspire` resolved a multi-GB IDE to obtain a small
  CLI. There is deliberately **no** "install after X but do not drag X in"
  concept: if the package works without X, do not list X.
* `DependsOn` is **same-bundle only** (as is `Companions`).
  `Resolve-PackageOrder` runs per bundle and throws
  `Package 'X' DependsOn 'dotnet' which is not defined in this bundle.`
  A bundle needing a package another bundle owns declares its own entry for
  it (the way `AIAgents` redeclares `Node.js`) rather than reaching across.

The driver pipeline (validate → topo sort by `DependsOn` → engine
dispatch → `PostInstallScript` → `ConfigScript` → completion register →
completion verify via `[CommandCompletion]::CompleteInput`) closes the
long-standing gap where tab-completion was registered but never
end-to-end verified. `ConfigScript` (see below) is the declarative,
always-run configuration hook -- it is re-applied on every install and
every update, surviving the bundle AST harvest the module helper paths
use.

To use the module locally:

```powershell
& .\module\Install-Module.ps1
Import-Module MarkMichaelis.ScoopBucket -Force
Get-Command -Module MarkMichaelis.ScoopBucket
```

#### Turn on sudo

Windows 11 (24H2 and later) ships `sudo` turned off, so the `sudo scoop
install ...` lines below fail with "Sudo is disabled on this machine" until it
is on. OS Base installs `EnableSudo`, which turns it on in inline mode (the
elevated command runs in the same window) and leaves a mode you chose
yourself alone. The first time, sudo is not on yet: run it from a Run as
administrator window:

```powershell
scoop install MarkMichaelis/EnableSudo
```

#### Installing from a normal (non-admin) window

`Install-Package` elevates only what needs it (#630). From an elevated window
it installs everything in place, as always. From a normal window it first
lists the packages that need admin -- machine-wide scoop and winget installs,
Chocolatey, and bare bucket manifests -- and asks once:

- **Y** (default): installs those first in one elevated run (inline `sudo`
  in the same window when it is on; otherwise it offers to turn sudo on, or
  opens one admin window), then installs the rest in this window, and shows one
  summary.
- **S**: skips them and installs the rest.
- **N**: installs nothing.

A non-interactive session, or an SSH session that is not elevated, never asks:
it stops before installing anything and says how to run it elevated. `-DryRun`
lists the admin packages without asking.

#### When a package name is not found

`Install-Package` refreshes the bucket once (`scoop update`) and looks again
(#684), so a package added since your last refresh installs without a manual
step. A name that is found never causes a refresh.

- When Scoop is machine-wide (`C:\ProgramData\scoop`), a normal window asks
  first, because the refresh needs admin (one Windows prompt). A session that
  cannot answer does not refresh; the error says how to.
- When the refresh also updated this module, nothing is installed. Open a new
  PowerShell window and run the command there. If the module was updated
  earlier, the install continues with a warning.
- `-DryRun` never refreshes, and neither does a bucket folder that Scoop does
  not manage, such as a repository checkout.

#### When the buckets cannot be refreshed

`Update-Package` refreshes the buckets before it looks for newer versions, and
warns when that did not work, naming the buckets that were left behind (#703).
It then continues with the definitions it has.

- When Scoop is machine-wide (`C:\ProgramData\scoop`), a normal window asks
  first, because the refresh needs admin (one Windows prompt).
- A session that cannot answer, or `-Confirm:$false`, does not refresh and
  warns instead.
- `-SkipBucketRefresh` and `-DryRun` neither refresh nor warn.

Git refuses a bucket folder that another account owns, and `scoop update` then
skips it but reports success. When both accounts are administrators of the PC,
the refresh adds the folder to the `safe.directory` setting of the account that
runs it (#725), so a later `scoop update` typed by hand works too. The refresh
does not add a folder that a standard user owns, or that holds a Git hook from
one, because the hook would run as admin. It checks only when it adds the
folder, and it knows only the accounts that are listed in the Administrators
group themselves. Otherwise `Update-Package` warns, as above.

#### Make the module available on any machine (opt-in)

The bare `Install-Package <name>` wrapper only wins the name clash with
`PackageManagement\Install-Package` when this module is imported by your
profile. To register it on a machine -- a junction at
`<scoopRoot>\modules\MarkMichaelis.ScoopBucket` plus one idempotent
profile block that imports that junction by path (through `$env:SCOOP` when
that is the root) in your `CurrentUserAllHosts` profile -- run either:

```powershell
scoop install MarkMichaelis/RegisterBucketModule    # uses the bucket clone
.\Register-BucketModule.ps1 -FromLocalRepo -WhatIf  # dev machine: preview first
```

This is strictly opt-in (no bundle `depends` on it), idempotent, and
`SupportsShouldProcess` (`-WhatIf`/`-Confirm`). Reverse it with
`scoop uninstall RegisterBucketModule` or
`.\Register-BucketModule.ps1 -Remove`.

#### Update the bucket after Windows Update (opt-in)

`UpdateBucketOnWindowsUpdate` registers a scheduled task
(`\MarkMichaelis.ScoopBucket\UpdateBucketOnWindowsUpdate`) that runs
`Update-Package '*'` 10 minutes after Windows Update logs "Installation
Successful" (System log, `Microsoft-Windows-WindowsUpdateClient` Event ID 19).
Defender definition and Microsoft Store app updates alone do not trigger a
run. Install it from an elevated shell, because the task runs with highest
privileges:

```powershell
sudo scoop install MarkMichaelis/UpdateBucketOnWindowsUpdate
Get-Content "$env:LOCALAPPDATA\MarkMichaelis.ScoopBucket\UpdateBucketOnWindowsUpdate\UpdateBucketOnWindowsUpdate.log" -Tail 50
```

The task starts pwsh inside `conhost.exe --headless`, so a run never flashes
a console or Windows Terminal window. The headless console host always exits
0, so Task Scheduler's Last Run Result shows 0 even after a failure; read the
log instead. Every run that starts writes at least one log line. So if a
Windows update installs while you are logged on and no new line appears
within half an hour (the trigger waits 10 minutes, then pwsh loads the
module), the task did not start, or Task Scheduler dropped the trigger
because a previous run was still going. A failed run is not
retried until the next qualifying Windows
update; retry it immediately by running the staged
`%ProgramData%\MarkMichaelis.ScoopBucket\UpdateBucketOnWindowsUpdate\Invoke-BucketUpdateAfterWindowsUpdate.ps1 -Force`.
Like `RegisterBucketModule`, no bundle depends on it. Reverse it with
`sudo scoop uninstall UpdateBucketOnWindowsUpdate`.

#### Daily update of the PSModules modules

`Install-Package PSModules` also registers a daily scheduled task
(`\MarkMichaelis.ScoopBucket\UpdatePSModules-<user>`). At 08:00, or at the next
chance after a missed start, it installs new versions of the modules in
`FeedPSModules.json`. It runs as you, not elevated and without a window, and
only while you are signed in. It reads the newest `FeedPSModules.json` from
GitHub, so a module added to the list arrives without a `scoop update`.

```powershell
Update-Package PSModules    # update now
Get-Content "$env:LOCALAPPDATA\MarkMichaelis.ScoopBucket\PSModules\PSModules.log" -Tail 20
Disable-ScheduledTask -TaskPath \MarkMichaelis.ScoopBucket\ -TaskName "UpdatePSModules-$env:USERNAME"    # stop it; updates leave it disabled
```

Read the log to see a failure, such as a GitHub sign-in without
`read:packages`: Task Scheduler's Last Run Result is always 0. Ending the task,
or its 30-minute limit, also stops the update that it started. The task does
not replace `UpdateBucketOnWindowsUpdate`, which updates every package.

Every module update, by the task or by hand, also records its result in
`%LOCALAPPDATA%\MachineUpdaters\psmodules.json`, in the
[updater status format](https://github.com/IntelliTect-Samples/IntelliSDLC.ai/blob/deployed/docs/updater-status.md)
that the Claude Code session-start check of IntelliSDLC.ai reads. A PC without
access to the feeds has no such file. Neither does one where you disabled the
task: the next `Update-Package PSModules` removes it.

#### IntelliSDLC.ai updater

`Install-Package IntelliSDLC.ai` installs the
[IntelliSDLC.ai](https://github.com/IntelliTect-Samples/IntelliSDLC.ai) machine
updater, which keeps the shared working rules for AI coding agents current. It
is part of `AIAgents`. The bucket only installs it, for the signed-in user and
without elevation; afterwards the updater keeps itself current through its own
scheduled task, `\IntelliSDLC\Update`. The package skips with a warning when git,
PowerShell 7.5 or Claude Code is missing.

#### Back up the Git folder every day (opt-in)

`GitFolderBackup` registers a daily scheduled task
(`\MarkMichaelis.ScoopBucket\GitFolderBackup`) that uploads `D:\Git`, or
`C:\Git`, to `Backup/Git/<computer name>` in Dropbox with rclone, one way. It
protects work that is not pushed yet. It runs at 03:00, or at the next chance
after a missed start, as you, not elevated and without a window. Dropbox limits
how fast rclone may compare folders: 16,000 folders take about an hour.

rclone uploads straight to Dropbox with its own sign-in, not through the
Dropbox app. The first command below opens the browser, where you approve
rclone; do it once on each PC. rclone keeps that sign-in, which can reach your
whole Dropbox, in `%APPDATA%\rclone\rclone.conf`. If the Dropbox app runs on
the PC too, turn off `Backup\Git` in its Selective Sync, or the app downloads
the backups of all your PCs. Do not delete a synced `Backup\Git` folder in
Explorer: the app then deletes the backup in Dropbox too.

```powershell
rclone config create dropbox dropbox --no-output    # sign in, once
scoop install MarkMichaelis/GitFolderBackup
Start-ScheduledTask -TaskPath \MarkMichaelis.ScoopBucket\ -TaskName GitFolderBackup    # copy now
Get-Content "$env:LOCALAPPDATA\MarkMichaelis.ScoopBucket\GitFolderBackup\GitFolderBackup.log" -Tail 20
```

A file that was deleted or changed in the Git folder moves to
`<computer name>-replaced` beside the backup, which keeps the newest such
version of each file. Nothing cleans that folder, and each `git gc` adds old
Git data to it: delete it when it gets too large. When a file cannot be read or uploaded,
that run copies the rest but moves no deleted files; the next clean run does.
The `.git` folder of each repository is copied, without empty folders: if Git
does not accept a restored repository, create an empty `.git\refs` folder in it.
These are left out:

- what a tool can make again: `node_modules`, `.vs`, Python environments, and
  build and test output, such as `bin`, `obj`, `dist`, `TestResults` and
  coverage reports. Committed files are safe in `.git`: after a restore,
  `git restore -- dist` brings back a committed `dist` folder. Do not run
  `git restore .`, which discards your uncommitted work;
- agent worktrees (`.worktrees`, `.claude\worktrees`): their commits are in the
  `.git` folder, but uncommitted files in them have no backup;
- files that can hold a live sign-in: web recordings (`*.har`,
  `.har-captures`), `.env` files, saved cookies, tokens and passwords (such as
  `auth.json`; see `GitFolderBackup.filter.txt`), and browser profiles, which
  are all folders with a `Local State` or `cookies.sqlite` file. So do not keep a profile in
  the root of a repository: that leaves out the whole repository;
- files that Dropbox refuses, such as `desktop.ini`, `Thumbs.db` and the lock
  files of Office.

A new version can leave out more. Files that are already in the backup then
stay there; delete them by hand.

A `.env` file has no backup, so keep its keys in a password manager.

Read the log to see a failure: Task Scheduler's Last Run Result is always 0. Ending the task does not stop a copy that is running;
stop `rclone.exe` to do that. Remove the task with
`scoop uninstall GitFolderBackup`; the backup stays.

#### Accept SSH connections (opt-in)

`OpenSSHServer` lets other machines connect to this one over SSH. It adds the
Windows OpenSSH Server feature, starts `sshd` automatically, makes sure the
`OpenSSH-Server-In-TCP` firewall rule (inbound TCP 22) is enabled, and starts
sessions in PowerShell 7 when it is installed machine-wide (cmd.exe
otherwise). Sign-in stays at the Windows default: your Windows password or an
SSH key, with an administrator account's keys in
`C:\ProgramData\ssh\administrators_authorized_keys`. It opens a port, so no
bundle declares it and `Install-Package '*'` never adds it; the picker lists it
under OS Base Packages. Install it from an elevated shell:

```powershell
sudo scoop install MarkMichaelis/OpenSSHServer
ssh $env:USERNAME@localhost       # check it from this machine
```

A run with nothing to change needs no elevation. Reverse it with
`sudo scoop uninstall OpenSSHServer`, which stops and disables `sshd` and the
firewall rule but leaves the Windows feature and host keys.

A work (Entra ID / Azure AD) account cannot sign in with a key: Windows
OpenSSH does not support it
([Win32-OpenSSH#1787](https://github.com/PowerShell/Win32-OpenSSH/issues/1787)).
Sign in as a local account, or one linked to a personal Microsoft account,
instead; `SshOwnerAccess` below sets that up. To accept connections only from
a VPN range, such as Tailscale's, run the script directly from an elevated
shell; later runs keep the range:

```powershell
& "$(scoop prefix OpenSSHServer)\OpenSSHServer.ps1" -RemoteAddress 100.64.0.0/10
```

#### Reach each of your PCs over SSH (opt-in)

`SshOwnerAccess` makes this PC reachable from your other PCs with
`ssh <pc>`, using the keys and config shared through Dropbox
(`$env:Data\Profile\.ssh`, what `GitLinkSshToData` links `~\.ssh` to). It
installs `OpenSSHServer`, then:

- adds a `Host <pc> <PC>` entry for this PC to the shared config, unless one
  already names it;
- signs sessions in as that entry's `User` or, without one, the only enabled
  local administrator account (it never creates accounts; with several, it
  names them and you add the entry by hand);
- creates the sudo key `id_ed25519_sudo` in the shared folder, once, if it is
  not there yet, and gives the SSH account its own copy in
  `C:\ProgramData\ssh\sudo` (Windows OpenSSH refuses a private key that
  another account can read, and Dropbox does not carry permissions);
- builds `SshNormalSession.exe` (with Windows PowerShell 5.1, so no SDK) and
  puts it and `SshSudo.ps1` in `C:\ProgramData\ssh\bin`, which only
  administrators can change;
- trusts both keys in `C:\ProgramData\ssh\administrators_authorized_keys`,
  which it keeps readable by SYSTEM and Administrators only: the shared
  `id_ed25519` with a forced command that starts every session through
  `SshNormalSession.exe`, the sudo key without one;
- defines `sudo` for SSH sessions in the machine-wide PowerShell 7 profile;
- adds the git folders that exist (`D:\Git`, `C:\Git`) to that account's
  `safe.directory`, over SSH as the account.

SSH sessions start **non-elevated**, like a desktop window, even though the
account is an administrator (#617). Windows OpenSSH would otherwise give an
administrator a fully elevated session
([Win32-OpenSSH#1652](https://github.com/PowerShell/Win32-OpenSSH/issues/1652)),
and Windows' own `sudo.exe` cannot elevate over SSH, because its UAC prompt
appears on the PC's screen. Inside an SSH session, `sudo <command>` runs one
command elevated and `sudo` alone opens an elevated shell, by signing in to
the same PC again with the sudo key. There is no password prompt: holding the
sudo key is the permission. The desktop keeps Windows' `sudo.exe`.

The install never locks you out: it proves the sudo key opens an elevated
session before it adds the forced command to the shared key, and puts the
shared key's line back if that key then does not open a non-elevated one.

Installing needs an elevated shell; a run on a PC already set up changes
nothing from any shell:

```powershell
sudo scoop install MarkMichaelis/SshOwnerAccess
ssh -o BatchMode=yes $env:COMPUTERNAME whoami   # prints <pc>\<account>
```

`sudo scoop uninstall SshOwnerAccess` stops trusting the sudo key and removes
`C:\ProgramData\ssh\bin` and the `sudo` profile block. It removes the shared
key only when a record shows its install added that key. Without that record,
the shared key stays trusted and loses only the launcher's forced command
(#651). An install from before #651 left no record, so remove its shared-key
line by hand if it should go. It keeps the
config entry, `safe.directory` and the keys in Dropbox.

Top-level helpers for cross-bundle queries:

```powershell
Get-Package                       # list every declared package, across bundles
Get-Package -Installer scoop      # filter by engine
Get-Package -Name 'rip*','Bit*'   # wildcard
Install-Package -Name 'BitwardenCli'   # auto-pulls Bitwarden via DependsOn (closure, see above)
Install-Package -Name beyon<Tab>       # Tab-completes to 'Beyond Compare'
Install-Package -Name 'ripgrep' -DryRun   # preview, no real install
Update-Package  -Name 'ripgrep' -DryRun   # preview, no real update
Install-Package -Name '*'                 # converge this machine (see below)
Install-Package                           # choose from a list (see below)
```

#### Choosing what to install: `Install-Package` with no arguments

Run `Install-Package` with no arguments in a console to choose from every
installable item in the bucket, shown as a tree:

```
Space check  Left/Right fold  / filter  d/a/n defaults/all/none  Enter review
[x] on [*] update [>] move [=] keep [R] remove [!] needed [~] some ✓ installed
>   -[~] Client Base Packages  30/35
    ✓  [*] exiftool
      +[x] AI Agents  14/14
       [x] Notion
      +[x] Microsoft Office 365  5/5
    +[~] Developer Base Packages  10/23
    +[~] OS Base Packages  19/26
    +[ ] Admin  0/3
20 new   4 upgrades   0 needed     Space: check all
```

- The tree is built from the bucket each time, never from a list:
  - the bundles at the bucket root are the top level, and a top-level bundle
    is never nested under another one, so a group only ever affects its own
    items;
  - a bundle another one pulls in (Office 365 in Client Base) is nested under
    it;
  - what no bundle installs is listed after the other items of the top-level
    group its folder is named after (`client` -> Client Base Packages, `ai` ->
    AI Agents, ...); a folder no group matches (`admin`) is a group of its own.
- It starts with the default set (see `Default` below) plus everything already
  installed, so `d` (defaults) selects what `Install-Package -Name '*'` installs.
- `McAfeeUninstall` is listed, and installed by `'*'`, only where McAfee is
  installed.
- The legend under the keys explains every box. A `✓` before the box marks an
  installed item: `[*]` is checked and has a newer version, `[=]` is unchecked
  and is left exactly as it is, and `[R]` will be uninstalled.
- An installed app with no newer version says `(latest)`. Checked, it is `[x]`:
  the run looks at it again and re-applies its settings.
  Unchecked, an app with a newer version says `(update available)`. An app says
  neither when its installer cannot tell, as for most Store apps. What Scoop
  calls the latest is as recent as the last `scoop update`.
- An app that something other than the bucket's installer put there says who did,
  such as `(from Chocolatey)`. It cannot be checked, because no app is installed
  twice. **Space** marks it to be moved instead, shown as `[>]`:
  - Where winget installs the app and the old copy is an ordinary Windows
    program, the new version is installed over it. The old copy is uninstalled
    only if the installer put a second one beside it, in another folder.
  - Otherwise the old copy is uninstalled first, once the new one is known to be
    available, and then the new one is installed. Its settings may go. If the
    install fails, a Scoop or Chocolatey copy is put back.
  - Only Space on the app itself marks a move, never a group or `a`. Enter names
    each app that will move, from where, and how, before anything happens.
  - An app with no box cannot be moved: there is more than one copy, nothing
    says how to uninstall it, or it is Office, PowerShell, Windows Terminal or
    something the bucket itself needs. The line at the bottom says which.
- A group counts an item as done when it is installed or checked (`9/9`). A `✓`
  before a group means that everything in it is installed; its box is `[=]`
  when none of it is checked. `[~]` means that some of it is still missing.
- A `+` against the box (`+[x]`) means the row is folded and has more under
  it; `-` means it is open. Right and Left open and close it.
- Space on an item toggles it. Space on a group steps through three states:
  everything in it, then only what is installed (so you can add new installs
  one by one), then back to how it was. The footer says which comes next.
- An app listed in several places is one checkbox: a change on one row changes
  them all. Each row says where else it is, dimmed:
  `(also in Developer Base Packages)`. A note too long for the row is shortened,
  down to `(duplicate)`, and the line at the bottom has as much as fits.
- A package unfolds (`+[x]`) to show its sub-items, taken from its declaration:
  - **companions** (`Companions`), such as Git settings for Beyond Compare or
    DbxCli for Dropbox, are on by their own default, go off and back on with
    their package, and can each be turned off; the install then skips them.
    The Claude add-ins for Office do the same from a group beside it,
    **Microsoft 365 Add-in Apps**. The ChatGPT add-in is there too, unchecked
    until you choose it. Installing a whole bundle by name, such as `AIAgents`,
    includes it, as it does every optional package.
  - **dependencies** (`DependsOn`) stay installed while a package that needs
    them is checked (`[!]`). A dependency another group lists as its own item
    is shown only as a sub-item here.
  - **Chocolatey**, under every package installed with choco.
- Two prerequisites are kept out of the way. Node.js has one row, in Developer
  Base Packages, and none under the packages that need it. Playwright has no
  row: it installs with the Playwright MCP server, or by name with
  `Install-Package -Name Playwright`, and is removed with
  `Uninstall-Package -Name Playwright`. The review names both when something
  you checked needs them.
- A package declared `Required` (Git) is always installed and says
  `(required)`. A run that only uninstalls leaves an installed one as it is.
- Keys: arrows move, Right/Left open and close a group, `/` filters by name
  (a group whose name matches shows all of its items), `?` shows an item's
  engine, id and notes, `d` / `a` / `n` select the defaults, everything, or
  nothing.
- Enter shows what will happen -- new installs, upgrades, what your choices
  need, and what stays as it is -- and `y` installs it. Esc cancels.
- **R** marks an installed app for removal, shown as a red `[R]`; R again keeps
  it. Unchecking an app never removes it: that only leaves it as it is.
  - R works on one app at a time, not on a group. An app's companions stay
    installed unless you mark them too.
  - Enter lists the removals first, in red and by name. Nothing is uninstalled
    before you confirm there. It also warns about apps that stay but still need
    a removed one.
  - R says why when it cannot remove an item: a checked item needs it, it is
    `Required`, another installer put it there (use Windows Settings), or it has
    no uninstaller (most settings-only manifests).
  - Removals run before installs. Those that need admin share the installs' one
    Windows prompt.

It needs an interactive console and never waits for one: anywhere else it
refuses at once, so name what to install or use `Install-Package -Name '*'`.

#### Converging a machine: `Install-Package -Name '*'` and `Default`

`Install-Package -Name '*'` (quote the `*`) brings a machine to the bucket's
default set in one command, from any starting state:

- Every **default** package of every declarative bundle is installed, or
  upgraded with its `ConfigScript` and completions re-applied.
- A package declared with `Default = $false` is **optional**: `*` upgrades it
  when it is already installed, and otherwise leaves it out with a `Skipped`
  row naming the command that installs it. An optional package that a default
  one needs (`DependsOn` / `Companions`) is installed anyway.
- Config-only manifests (`SetPowerConfiguration`,
  `EnableRemoteDesktop`, `OpenSSHServer`, `SshOwnerAccess`, `McAfeeUninstall`, `PowerToysSettingsBackup`, ...) are
  never included; run them by name.
- A package or bundle named explicitly alongside `*` installs regardless of
  its default.

Whether a package is a default is declared on the package itself, so removing
a package removes it from the default set with nothing else to edit:

```powershell
[Package]@{
    Name    = 'Avalonia Developer Tools'
    # ...
    Default = $false   # optional: '*' upgrades it where installed, never adds it
}
```

`Default` is on unless set. `Get-Package` shows it. A package that only links
to another bundle (`Installer = 'scoop'`, `Id = 'MarkMichaelis/<bundle>'`)
carries no default of its own; set it on that bundle's packages.

**Preview is one opt-in mechanism.** `Install-Package` and
`Update-Package` build on PowerShell's standard
`SupportsShouldProcess`, so `-WhatIf` and `-Confirm` work for free.
`-DryRun` is the preferred alias for the same preview: it simply sets
`$WhatIfPreference = $true` for the call, so `-DryRun` and `-WhatIf`
drive identical behavior (plan every action, emit the planned result
rows, invoke no engines). Preview is **opt-in** -- the default actually
installs/updates, and `-WhatIf:$false` forces execution.

**A named package that is not installed is offered (#681).**
`Update-Package -Name 'ripgrep'` on a PC without ripgrep asks whether to
install it; Enter means yes. When nobody can answer (redirected input,
`-NonInteractive`, `CI` set) or with `-Confirm:$false`, it installs without
asking. The install runs through `Install-Package`, so a package that needs
admin still needs an elevated window or the Windows prompt; an unattended run
that is not elevated reports it as Failed. `Update-Package '*'` and a bundle
name skip what is not installed, and a preview installs nothing.

`-Name` on both `Install-Package` and `Get-Package` registers a Tab
completer that suggests every package declared in any bundle (prefix
first, then substring), so you don't need to remember exact spelling.
For the completer to fire on the *very first* Tab in a fresh
PowerShell session, `module\Install-Module.ps1` writes an
idempotent **lazy-import stub (v4)** into `$PROFILE.CurrentUserAllHosts`
(pass `-SkipProfile` to make it session-only). The block prepends this
repo's `module` directory to `$env:PSModulePath` (so the module is
discoverable -- no junction under your, often OneDrive-synced, user
module path) and registers an argument completer; the module itself
loads on the first Tab (or on the first cmdlet call, via PSModulePath
auto-load), adding <10 ms to profile load and saving ~1 s of cold pwsh
startup. The block names no path: this machine's `module` directory is
recorded in `%LOCALAPPDATA%\MarkMichaelis.ScoopBucket\module-dir.txt`, so a
profile that roams through OneDrive works on machines whose clones live in
different places. Re-running `Install-Module.ps1` migrates a legacy v1-v3
block in-place. To remove a legacy `MarkMichaelis.ScoopBucket` junction an
older installer left under your user module path, run it with `-Uninstall`.

Note: PSModulePath auto-load via the profile block does not apply to
`-NoProfile` sessions; there, run
`Import-Module .\module\MarkMichaelis.ScoopBucket` explicitly.

**Per-directory-only usage (no profile footprint):** if you only use this
bucket from inside the repo and don't want *any* profile / persisted
PSModulePath footprint, run:

```powershell
pwsh -File .\module\Install-Module.ps1 -Uninstall
```

`-Uninstall` strips the sentinel block from `$PROFILE.CurrentUserAllHosts`
and removes any legacy `MarkMichaelis.ScoopBucket` junction from your user
module path (only if it points back to this repo). Then load the module on
demand:

```powershell
cd C:\path\to\scoop
Import-Module .\module\MarkMichaelis.ScoopBucket
```

Note: `Install-Package` and `Get-Package` deliberately shadow the
rarely-used built-in `PackageManagement` cmdlets of the same name. The
OneGet cmdlets remain reachable as `PackageManagement\Install-Package`
and `PackageManagement\Get-Package`.

**Migration status:** OSBasePackages, DeveloperBasePackages,
ClientBasePackages, ChatGPT, and Aspire have been migrated to the
declarative pattern. AIAgents is migrated, and its MCP-server matrix
wiring now runs as a declarative `ConfigScript` (see **Refreshing package
configuration** below) so the module helper paths re-apply it. The small
config-only bundles (`GitConfigVisualStudio`, `SetPowerConfiguration`,
`McAfeeUninstall`) remain imperative for now; the discovery and validation
tools handle both forms transparently.

### Personal post-install customization (`MarkMichaelis*` bundles)

A separate category of bundle whose name is prefixed with
`MarkMichaelis*`. These bundles do **not** install software; they
reshape state on the machine (sync roots, Known Folder Move bindings,
per-app settings) to match the author's personal layout. Members of
this family are designed to run **after** all install bundles --
ordering matters because they reference the accounts and folders
those installs created.

Intended run order:

```powershell
# 1. Install bundles first (in any order).
scoop install MarkMichaelis/OSBasePackages
scoop install MarkMichaelis/DeveloperBasePackages
scoop install MarkMichaelis/ClientBasePackages
scoop install MarkMichaelis/MicrosoftOffice365
scoop install MarkMichaelis/AIAgents

# 2. Personal post-install customization runs LAST
#    (no published members at present -- see "Current members" below).
```

Current members: none.

- **`MarkMichaelisOneDriveConfiguration`** (removed) -- aimed to pin every
  signed-in OneDrive account's sync root under a single configurable parent
  (default `C:\OneDrive`), apply tenant-redirection policy, and rewrite KFM
  bindings to follow the canonical Work account. **Abandoned and removed from
  this bucket**: OneDrive reverts external sync-root path rewrites from its
  internal settings DB, and the only working relocation path (the OneDrive UI
  "Change location" re-link) cannot be automated and hangs on the author's
  machine. See
  [#382](https://github.com/MarkMichaelis/ScoopBucket/issues/382) for the full
  rationale. The implementation (with its passing test suite) is preserved on
  branch `archive/onedrive-config-abandoned`.

## Authoring guidelines

### Manifest versioning

Bundle manifests use **semver `major.minor.patch`** with the minor
segment zero-padded to **2 digits** and the patch segment zero-padded
to **3 digits** (e.g. `1.01.000`, `1.12.007`):

- **patch** (3 digits) — bump for bug fixes that don't change the set
  of installed packages or their behavior (e.g. fixing a guard,
  correcting a parameter).
- **minor** (2 digits) — bump when a package is added, removed, or
  otherwise changed (including upgrades, flag changes, or edits to any
  file the manifest references — `.ps1`, embedded configs,
  anything in the manifest's `url` array). Reset patch to `000`.
- **major** — reserved for breaking changes to a bundle's contract.

If a single change touches files referenced by multiple manifests, bump
every affected manifest. The version bump must be in
the same commit as the change, so `scoop update` picks it up.

**This rule is auto-enforced and auto-fixed by CI.** A `verify-versions`
job runs first in both `ci.yml` and `validate-installs.yml`. If a
referenced file changed without a matching bump, it bumps the minor
segment, amends the commit, and force-pushes back to the branch — your
downstream CI jobs then run against the corrected commit. On `main`,
the auto-fix is announced via a `::warning::` annotation (yellow, not
red); no human action is required. On fork PRs (where CI has no write
access) the job fails with instructions to run `-Fix` locally.

For the cleanest local flow, enable the opt-in pre-push hook so the
fix happens on your machine instead of on CI:

```powershell
git config core.hooksPath .githooks
```

The hook runs the same helper (`Test-ManifestVersionBumps.ps1 -Amend`)
and folds any needed bump into the commit being pushed.

> **Note.** For the auto-fix to cover a helper that your bundle's
> `.ps1` dot-sources, the helper must be declared in
> the manifest's `url` array. Files outside the `url` set are
> deliberately not tracked.


### Installation engine preference

When adding a package, choose the installer in this order, falling
through only when the higher-priority option doesn't carry the package
or doesn't work cleanly:

1. **Winget** (`winget install --scope machine --id <Id>`) — preferred
   default for GUI apps and CLIs.
2. **Scoop** (`scoop install <bucket>/<name>`) — for packages this
   bucket itself owns, or when winget lacks the package.
3. **Chocolatey** (`choco install -y <name>`) — last resort. Chocolatey
   itself is installed on demand by the first choco package a machine
   installs, so every choco entry pulls an extra package manager onto the
   machine. Before choosing it, check whether the vendor ships a silent
   installer a bucket manifest can run (GeoSetter, #624).

Microsoft Store-only apps go through `winget install --source msstore
--accept-package-agreements --accept-source-agreements`.

### Changing a package's installation engine (reclassification)

Applying the preference order above to an existing entry is not a
one-line edit. **No engine can see another engine's inventory**, so on
every machine that already installed the package under the old engine:

```
PS> winget list --id Rclone.Rclone --exact
No installed package found matching input criteria.      (exit -1978335212)
```

The new engine concludes the package is absent, installs a **second**
copy, and both shims then exist. Which binary actually runs is decided by
the order of the shim directories on `PATH` — something no package
declaration controls:

```
C:\ProgramData\scoop\shims            <-- first, so the STALE copy wins
C:\Program Files\WinGet\Links
```

`Update-Package` then upgrades the copy that is *not* being executed, so
the machine reports itself current while running an old binary (#464).

**So declare the predecessor.** When you change `Installer`, record what
it was:

```powershell
[Package]@{
    Name              = 'rclone'
    Installer         = 'winget'
    Id                = 'Rclone.Rclone'
    PreviousInstaller = 'scoop'        # engine it used to come from
    PreviousId        = 'main/rclone'  # its id under that engine
    CliCommands       = @('rclone')
    # ...
}
```

With both fields present, `Install-Package` **removes the predecessor
first and then installs** under the new engine (`-DryRun` / `-WhatIf`
previews both commands). If that install then fails and the new copy is
absent, it tries to put the predecessor back, and names the command to run
when that fails too (#640); the row still reports Failed. `Uninstall-Package` removes the predecessor
too so the old copy is never orphaned. The result is exactly one install,
so the `PATH` outcome no longer depends on directory ordering. The fields
are a pair — one without the other is a declaration error — and
`PreviousInstaller` must differ from `Installer`. It is also rejected for
`Installer='custom'`, which owns no engine directories to compare
against; a reclassification to `custom` removes the old install from its
own (idempotent) `CustomInstallScript` / `CustomUninstallScript`.

Leave the pair in place permanently. Detection keys off what currently
answers on `PATH`, so once the predecessor is gone the migration is a
no-op and re-runs are unaffected.

**No app is installed twice** (#699). An app that is here but did not come from
its declared engine (Spotify from its own installer, Office from Microsoft)
counts as installed on every route: the list, `Install-Package`, bundles,
unattended runs and `Update-Package`. The row says `Installed another way` and
names what was found, by the app's name in `winget list` or by its commands on
`PATH`. Its settings and tab completion still apply. To switch to the declared
copy, uninstall the other one first. If an app is found under a name that is not
its package's, add that name to `$OtherInstallNames` in
`Private/OtherInstall.ps1`.

**Undeclared cross-engine duplicates are still caught**, just not fixed
automatically: when both copies are here already, or only some of a package's
commands come from a *different* engine, `Install-Package` refuses the install.
`Update-Package` refuses the upgrade in the same cases. Both name the evidence and the exact command to run:

```
rclone: 'rclone' on PATH resolves to C:\ProgramData\scoop\shims\rclone.exe,
owned by scoop, not the declared winget install. Installing would leave two
copies and PATH order, not this declaration, would decide which one runs.
Remove the scoop copy first: scoop uninstall -g rclone -- or declare
PreviousInstaller/PreviousId on the package so the migration runs
automatically.
```

Nothing is auto-removed in that case on purpose: without the declaration
the other engine's package id can only be guessed from a file path, and
guessing on an uninstall is not acceptable. For the same reason the
command is only *exactly* right for scoop, where the owning app is
recoverable from the app directory or the shim's `.shim` sidecar. For the
other engines an undeclared conflict falls back to the CLI's own file
name, which is often but not always the package id — the resolved path is
printed alongside it so you can confirm before running. Declaring
`PreviousId` removes the guesswork entirely. Only paths owned by a *known*
engine count — a vendor installer that adds its own `PATH` entry (say
`C:\Program Files\Git\cmd`) is not a conflict — and packages that declare
no `CliCommands` are not checked at all, since nothing of theirs lands on
`PATH`.

Migrating user data or application configuration is explicitly **out of
scope**: these are tool installs, not stateful applications.

### Silent installs

Every package must install non-interactively. Always pass `-y`,
`--silent`, `--accept-package-agreements`, `--accept-source-agreements`,
or whatever flag the engine requires so no installer UI appears.

**If a package cannot be installed entirely silently (the installer will
show UI to the user), warn the developer in chat / PR description
*before* implementing it**, and only proceed once the trade-off is
acknowledged.

### Command-line surface (going forward)

These rules apply to *new* package additions; existing installs are not
required to be retrofitted.

- **CLI availability.** If a package ships a CLI, that CLI must be
  invokable from a fresh PowerShell session by its short name (e.g.
  `bw` for Bitwarden CLI, `gh` for GitHub CLI). Prefer creating a Scoop
  **shim** (or equivalent single-file forwarder) over appending the
  install directory to `$env:PATH` — keep `PATH` short.
- **Tab completion.** If the CLI supports tab completion, register it
  using whatever first-party mechanism the tool ships
  (`<tool> completion powershell`, `Register-ArgumentCompleter`, an
  `-Init` hook, etc.). If the tool has no built-in PowerShell completion
  story, hand-author a `NativeCommandScript` scriptblock on the
  `[Package]` declaration that emits the appropriate
  `Register-ArgumentCompleter` calls (see the `Node.js` package in
  `AIAgents.ps1` for an example: a single shared `NativeCommandScript`
  registers completion for `node`, `npm`, and `npx` uniformly).
  Completion registration belongs in the bundle's `.ps1` (idempotent
  — guard so re-runs don't double-register). The bucket used to
  install `abgox/PSCompletions` as a fallback for tools without
  first-party completion; that hard dependency was removed in #241
  once every bucket entry was migrated to native scripts.

### CLI-availability discovery (in progress)

See #45 for the tracking issue. Rolling out in three phases:

- **Phase 1 — Local discovery.** A `Get-PackageCommands.ps1` helper
  parses every `bucket\*.ps1` for winget / scoop / choco / module
  install patterns, derives a probable CLI short name per package, runs
  `Get-Command` against it, and persists the result via the module's
  `Save-Artifact` helper to `$env:TEMP\ScoopBucket\cli-availability\`
  (a rotating snapshot plus a stable `latest.json`; the helper keeps
  the 5 newest snapshots and prunes anything older than 1 day, so
  local diagnostic runs never accumulate in the working tree).
- **Phase 2 — CI integration.** A Pester `Heavy`-tagged test
  (`bucket\PackageCommands.Tests.ps1`) runs the discovery script after
  the installs of each validate-installs job, uploads
  `$env:TEMP\ScoopBucket\cli-availability\latest.json` as the
  `cli-availability-<job>` workflow artifact, and posts a Markdown summary
  to `GITHUB_STEP_SUMMARY`. The test does **not** fail the build at
  this phase — it only reports.
- **Phase 3 — Enforcement.** The test asserts availability for an
  explicit allow-list of "must-have CLI" packages (those covered by the
  rule above). Packages with non-obvious CLI names register themselves
  in an `ExpectedCliMap`, and any package missing its expected CLI
  fails the build.

## CLI tab-completion registration

Every bundle that installs CLI tools registers PowerShell tab completion
for the CLIs it owns. Per-CLI native-completion commands are co-located
with their install (e.g. `NativeCommandScript = { gh completion -s powershell }`
on the `GitHub CLI` package in `GitTools.ps1`), so adding or dropping a CLI
never requires editing the shared module.

Only CLIs whose first-party `<tool> completion powershell` (or
equivalent) emits a real `Register-ArgumentCompleter` script are wired
with `-NativeCommand`. The currently-pinned set is:

| CLI | Owning bundle       | Native command                              |
|-----|---------------------|---------------------------------------------|
| gh  | `GitTools.ps1`      | `gh completion -s powershell`               |
| rg  | `OSBasePackages.ps1`| `rg --generate complete-powershell` (≥ v14) |

CLIs whose `completion` subcommand does **not** support PowerShell
(currently `bw`, `copilot`, `gcloud` — see #73) carry a
hand-authored `NativeCommandScript` on their `[Package]` declaration
that emits the appropriate `Register-ArgumentCompleter` blocks
directly. `Register-CliCompletion` will emit a `Write-Warning` if a
future change re-introduces a dead native command (silent dead
wiring would otherwise hide).

The `AIAgents` bundle calls `Invoke-CliCompletionsSweep -Force` at
the end of its install as a best-effort registration pass. The sweep
delegates to the legacy `Register-AllCliCompletions` /
`Register-CliCompletion` path (not the modern declarative
`NativeCommandScript` resolver), enumerating either bucket-declared
CLIs or `$env:PATH` depending on `-IncludeAllPath`. Per-CLI completion
is resolved via the legacy resolver, which (a) tries any
`-NativeCommand` scriptblock the bundle supplied for that CLI and
(b) opportunistically uses `PSCompletions` *only if the user
installed the module themselves* — post-#241 the bucket never
installs PSCompletions on the user's behalf. To re-run the sweep
manually after installing other tools by hand:

```powershell
Import-Module D:\Git\ScoopBucket\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1 -Force
Invoke-CliCompletionsSweep -Force
```

By default the sweep is **bucket-scoped**: it registers completions only
for CLIs declared in bucket package manifests (the union of `CliCommands`
across every `[Package]` returned by `Get-Package` whose `Completion`
field is not `'none'`). To opt into the legacy behavior of registering
completions for every executable on `PATH`, pass `-IncludeAllPath`:

```powershell
Register-AllCliCompletions -IncludeAllPath
```

`-Names <cli1>,<cli2>` overrides scope entirely.

### Recovering from a broken completion block

The bucket previously shipped an opportunistic
[`PSCompletions`](https://github.com/abgox/PSCompletions) fallback for
CLIs without first-party completion. PSCompletions is third-party
content and occasionally shipped completions whose PSReadLine key
handler referenced a property that doesn't exist on the object
PSReadLine actually passes — the symptom was every Tab press emitting:

```
An exception occurred in custom key handler, see $error for more
information: The property 'buffer' cannot be found on this object.
```

`Register-CliCompletion` defends against this by re-invoking the
freshly-added completion through `[CommandCompletion]::CompleteInput`
in a fresh `pwsh -NoProfile` child runspace. If validation errors the
add is rolled back with `psc remove <cli>` and the result row shows
`Action='Failed'` with the underlying reason — no sentinel block is
written.

If a broken handler nonetheless lands in your shell, restore Tab
behavior immediately with:

```powershell
Set-PSReadLineKeyHandler -Chord Tab -Function MenuComplete
```

Then surgically remove the offending sentinel block:

```powershell
$profile = $PROFILE.AllUsersAllHosts
$pattern = '(?ms)^\# ScoopBucket:CliCompletion:<CLI>:BEGIN \w+.*?^\# ScoopBucket:CliCompletion:<CLI>:END\r?\n?'
$text = Get-Content $profile -Raw
[System.IO.File]::WriteAllText($profile, ($text -replace $pattern, ''))
psc remove <CLI>
```

To repair completion blocks for CLIs whose owning bundles are already
installed -- for example after restoring a dev machine where the
`AllUsersAllHosts` profile wasn't backed up -- use the
declarative-bundle walker `Update-PackageCompletion`. It scans every
declarative `[Package]` across the bucket, finds CLIs on `PATH` with
no sentinel block in the profile -- or with a block whose completion
file is missing on this machine -- and registers them. Native and
`auto`-with-NativeCommandScript completion modes are repaired; legacy
`pscompletions` declarations (none remain in this bucket as of #241)
resolve to `Skipped` with a clear reason:

```powershell
Import-Module MarkMichaelis.ScoopBucket -Force
Update-PackageCompletion          # gap-fill: register only missing blocks
Update-PackageCompletion -Force   # refresh every eligible block
Update-PackageCompletion -WhatIf  # preview what would change
```

Native repairs reuse the `NativeCommandOutputs` text captured by
`Get-BundlePackages` in its child runspace, so no re-install or live
`<cli> completion powershell` call is needed.

Behavior:

- Each CLI is resolved in order: caller-supplied `-NativeCommand`
  scriptblock (owned by the install script) → skipped with a reason.
  Prior to #241 a `PSCompletions` fallback sat between the two; that
  branch was removed once every bucket entry adopted a
  `NativeCommandScript`.
- All registrations are written as sentinel-delimited blocks
  (`# ScoopBucket:CliCompletion:<cli>:BEGIN v2 … :END`) inside
  `$PROFILE.AllUsersAllHosts`. The v2 block wraps the cached
  completer payload in
  `Register-EngineEvent PowerShell.OnIdle -MaxTriggerCount 1 -Action {...}`
  so shell startup pays no subprocess cost — registration runs on
  the first idle tick after the prompt is drawn (#212). Two runs
  with `-Force` produce a byte-identical profile.
- A block never fails silently (#532). The profile roams (it usually
  lives in OneDrive) but the completion files under
  `%ProgramData%\ScoopBucket\completions` do not, so a block can reach a
  machine that has the CLI but not its completion file. When the CLI is
  installed and its file is missing, or the file throws while loading,
  the shell prints a warning naming the CLI, the path and the repair
  command (`Update-PackageCompletion`, or `-Force` for a load error).
  A block for a CLI that is not installed stays silent.
- A block loads on every machine that shares the profile (#656). When
  ProgramData is not writable, the completion file goes beside the
  profile (`<profile folder>\completions`) and roams with it. OneDrive
  sits at a different absolute path on each machine, so the block never
  names either standard place by its absolute path. It works out
  `<folder of $PROFILE.CurrentUserAllHosts>\completions\<cli>.ps1` and
  then `$env:ProgramData\ScoopBucket\completions\<cli>.ps1` when it runs,
  and loads the first that exists. For blocks written from this change on,
  the text is the same whichever machine wrote it, so registering on one
  machine never breaks another. A registration that writes ProgramData
  also refreshes an existing copy beside the profile, which is loaded
  first, and uninstalling a CLI deletes both copies.
  `Update-PackageCompletion` rewrites, without `-Force`, an older block
  that still names this machine's profile folder by its full path. An
  older block with a literal ProgramData path is left as it is until it
  stops loading somewhere; the missing-file repair then rewrites it.
- Stale machine-profile copies are cleaned up (#540). Blocks written
  before #397 live in `$PROFILE.AllUsersAllHosts` (`$PSHOME\profile.ps1`),
  which loads first. Each run removes every such block whose CLI also has
  a block in your profile, and keeps any that has none. That file needs
  an elevated shell to write; an unelevated run changes nothing and warns
  once with the count and the path, on every run until one elevated run
  cleans it up. A second run finds nothing to do. The file is rewritten
  in place (its ACL is kept), and only if it is UTF-8 text.
- `-Force` is opt-in for ad-hoc invocations (defaults to gap-fill
  only); the bundle installers pass `-Force` explicitly so reinstalls
  always refresh blocks.
- Writing to `$PROFILE.AllUsersAllHosts` requires an elevated session.
  Bundle scripts wrap the call in `try/catch` and emit a warning, so a
  non-elevated reinstall succeeds but the user is told their completion
  blocks were not refreshed.
- `-WhatIf` / `-Confirm` are honored (the helper opts in to
  `SupportsShouldProcess` with `ConfirmImpact='Medium'`).

### Refreshing package configuration (`ConfigScript`)

Completions are declarative and the framework re-applies them across
install and update. **Configuration** -- idempotent machine state a
package owns, such as the AIAgents MCP-server wiring (`mcpServers` JSON /
Codex and Grok TOML entries, the persisted GitHub PAT, the profile self-heal
block) -- gets the same treatment via the `[Package].ConfigScript` hook.

The **Windows Terminal** and **Claude Code CLI** entries use the same hook
to apply the MarkMichaelis terminal setup (#412), merging into the existing
settings files without duplicating entries:

- `Import-WindowsTerminalSettings` -- reopen windows and tabs after a
  reboot or crash, start at sign-in, the `Claude Tabs` theme (the selected
  tab stands out), a Git Bash profile, and per-root tab colors with
  Claude session resume for PowerShell and Git Bash
  (`bucket/os/MarkMichaelisWindowsTerminalSettings.jsonc` plus the
  `MarkMichaelisClaudeTabs.*` shell integration). A tab takes the color of
  the nearest root above its folder: a git repository (worktrees and
  subfolders share it), the home folder, or a folder marked with
  `Set-ClaudeTabRoot [-Path <dir>] [-Color '#RRGGBB']` (undo with
  `Remove-ClaudeTabRoot`; `Get-ClaudeTabRoot` shows where the current
  folder's color comes from). Folders under no root keep the default color.
  Each root gets its own color, and roots are keyed by identity (GitHub
  `owner/repo`, `~`, or the marked path relative to home) in
  `<OneDrive>\Documents\WindowsTerminalTabs\tab-roots.json`, so a repository
  has the same color on every machine.
- `Import-ClaudeCodeSettings` -- the tab-session hook that keeps each tab's
  Claude session record current, the `Prompt Spotlight` theme, the
  `Outcomes, not code` output style, and the IntelliSDLC.ai plugin
  (`bucket/ai/MarkMichaelisClaudeCodeSettings.jsonc`). The plugin's
  `intellisdlc-ai` marketplace follows the IntelliSDLC.ai `deployed` branch
  with auto-update on, so each deploy reaches every PC by itself. Settings
  are merged, not replaced: the PC's own plugins, marketplaces, and other
  keys are kept. Then, through the `claude` CLI: when the CLI does not yet
  have the marketplace at `deployed`, the import adds it there with
  `claude plugin marketplace add`, puts `autoUpdate` back (the add drops
  it), and updates it; and it installs the plugin when it is not installed
  at user scope. The CLI steps run only when `claude` is on PATH (else a
  warning) and the settings folder is the one the CLI uses
  (`CLAUDE_CONFIG_DIR`, else `~\.claude`). If a CLI step other than the
  update fails, `settings.json` is put back as it was (#610).

Refresh either with `Update-Package 'Windows Terminal'` or
`Update-Package 'Claude Code CLI'`.

> **`posh` MCP server -- full, write-capable PowerShell.** The `posh`
> server (PoshMcp) is wired with a generated config
> (`~\.poshmcp\appsettings.full.json`) whose `PowerShellConfiguration`
> sets `IncludePatterns: ["*"]`, exposing the **entire** PowerShell command
> surface -- including destructive cmdlets and `Invoke-Expression` -- so
> agents get a real interactive terminal rather than a read-only `Get-*`
> subset. This grants every wired agent unrestricted PowerShell on the
> machine; it is a deliberate posture for this personal bucket. Narrow it
> by editing `IncludePatterns` / `ExcludePatterns` in that config if you
> want a more conservative surface.

> **`godaddy` MCP server -- GoDaddy domains and DNS.** When the
> `GoDaddy CLI` package (`gddy`, DeveloperBasePackages) is installed,
> `Install-Package 'GoDaddy DNS MCP server'` (also a row in the package list)
> registers a local stdio server that wraps the signed-in `gddy`.
> Reads (list domains, list/inspect records, verify live DNS) run freely.
> Record changes are dry-run plans that need your approval, are bound to the
> records they were planned against, and touch exactly one record. Claude
> Code `ask` rules and Codex `approval_mode = "prompt"` make every write tool
> prompt. Setup, the decision record, and example requests are in
> [`docs/GoDaddyDns.md`](docs/GoDaddyDns.md).

A `ConfigScript` is:

- **Always run.** Invoked on every install (for both freshly `Installed`
  and `AlreadyInstalled` packages) and every update (`Updated` *and* the
  no-op `AlreadyLatest` / `SelfManaged` / `NoAutoUpdateSupport` states) --
  unlike `PostInstallScript` (install only) and `PostUpdateScript` (update
  only, skipped on no-op upgrades).
- **Idempotent.** It receives the `[Package]` as `$args[0]` and re-applies
  state; re-running just overwrites the package's own entries.
- **Harvest-surviving.** The scriptblock is preserved by the
  `Get-BundlePackageObjects` AST harvest, so the module helper paths
  (`Install-Package` / `Update-Package`) run it -- the gap that previously
  let `Install-Package AIAgents` install the apps but skip the MCP wiring.
- **Fail-aware.** A throw marks the package `Failed`, like the other
  `*Script` hooks. Under `-DryRun` / `-WhatIf` it logs only.

Because `Update-Package` re-applies `ConfigScript` even when there is no
newer version to fetch (the `AlreadyLatest` / `SelfManaged` /
`NoAutoUpdateSupport` branch still runs the hook), it doubles as the
on-demand "refresh the configuration" entry point -- no separate command
is needed:

```powershell
Import-Module MarkMichaelis.ScoopBucket -Force
Update-Package 'MCP Server Configuration'   # refresh the MCP servers that are installed
Update-Package AIAgents                      # refresh the whole bundle
Update-Package 'MCP Server Configuration' -WhatIf   # preview only
```

`Update-Package -Name` resolves either a single package name (case a) or a
whole bundle (case b), reconstructs the real `[Package]` objects so
`ConfigScript` is intact, and runs the hook. Targeting the dedicated
`MCP Server Configuration` package keeps the refresh focused -- it has no
engine upgrade path, so the run skips version probing and just re-applies
the config.

Each MCP server is a companion package of `MCP Server Configuration`, so the
package list shows it as a sub-item: Context7, Playwright, file system, GitHub,
PowerShell, and GoDaddy DNS (only where `gddy` is installed). A server counts
as installed when any agent's config file names it. An update refreshes only
those, so a server you turned off or removed stays off. (Installing the whole
AIAgents bundle again, or `Install-Package '*'`, sets them all up.) Add one with
`Install-Package 'GitHub MCP server'`, remove it with
`Uninstall-Package 'GitHub MCP server'` or R in the list.

Context7 and GitHub use the vendor's **remote** server, once per agent (#723):

| Agent | Context7 | GitHub |
|---|---|---|
| Claude Desktop, Claude Code | your Claude account's connector | your Claude account's connector |
| Codex, Grok | remote | remote, with the token from `GITHUB_PERSONAL_ACCESS_TOKEN` |
| Antigravity | remote | local: it cannot read the token from a variable |
| GitHub Copilot CLI | remote | built in |

Nothing is written to Claude for these two, and an update removes the local
copies that earlier versions put there. If a Claude account has no connector for
one of them, add it at <https://claude.ai/customize/connectors>. The other
servers stay local, because they work on the PC itself (Playwright, file system,
PowerShell) or have no remote server that does the same job (GoDaddy DNS).

## Testing

Package install tests use Pester. Most single-package manifests share the
same install-then-verify shape, so they're driven by a **data-driven
harness** rather than one file per manifest:

- `bucket/ManifestInstall.Tests.ps1` — discovers every `<name>.json`
  manifest in `bucket/`, then for each one declared in the hints table
  emits three test cases: *installs from the local manifest*, *is
  idempotent on re-run*, *passes the post-install verification*.
- `bucket/ManifestTestHints.ps1` — declarative table mapping each
  manifest to a verification strategy. Supported verifiers:
  - `Cli` — `Test-Command '<cli>'`
  - `GetProgram` — `Get-Program -Filter '<pattern>'`
  - `Choco` — `Test-ChocolateyPackageInstalled '<id>'`
  - `Custom` — arbitrary scriptblock returning truthy
  - `Scoop` (default) — `Test-ScoopPackageInstalled '<name>'`
  
  Optional per-entry knobs: `Manual` (adds the `Manual` tag),
  `PreserveIfInstalled` (skip the destructive `scoop uninstall` in
  `BeforeAll` and skip the install assertion when the package is already
  present), `Reason` (free-text rationale).

**Adding a new package**

1. Drop `<Name>.json` + `<Name>.ps1` in `bucket/`.
2. Add a `<Name> = @{ Verify = '...'; ... }` line to
   `bucket/ManifestTestHints.ps1`. Manifests with no entry fall through
   to the `Scoop` default, but a hint is preferred so the post-install
   contract is explicit.
3. A `Light`-tag drift test in `ManifestInstall.Tests.ps1` enforces that
   every manifest is accounted for and every hint targets a real
   manifest, so a missing or stale entry fails fast.

**Bespoke per-package tests** still live in their own `*.Tests.ps1`
files when the shape doesn't fit "install + idempotent + verify":

- `McAfeeUninstall.Tests.ps1` — uninstaller flow.
- `AddLocalRepoBucket.Tests.ps1`, `AddMarkMichaelisScoopBucket.Tests.ps1`
  — `scoop bucket add`, not `scoop install`.
- `GitConfigBeyondCompare.Tests.ps1`, `GitConfigVSCode.Tests.ps1`,
  `GitConfigVisualStudio.Tests.ps1` —
  multi-assertion `git config` checks; the VSCode file also carries
  `Light/Unit` coverage for `Resolve-VSCodeCommand` / `Invoke-GitDiffCode`.

**Module-level tests** (`Package.Tests.ps1`, `PackageInstall.Tests.ps1`,
`PackageOrder.Tests.ps1`, `PackageNameCompletion.Tests.ps1`,
`InstallPackageFilter.Tests.ps1`, `Bundles.Tests.ps1`,
`ModuleBootstrap.Tests.ps1`, `PSCompletionsNotAutoInstalled.Tests.ps1`,
`Completion*.Tests.ps1`, `CliAvailabilityPinned.Tests.ps1`,
`Save-Artifact.Tests.ps1`, `ManifestVersionBumps.Tests.ps1`,
`PackageCommands.Tests.ps1`, `CliCompletionOutput.Tests.ps1`) exercise
the `MarkMichaelis.ScoopBucket` module itself rather than individual
package installs.

**Quick local check** for a single manifest:

```powershell
pwsh -NoProfile -File D:\Git\ScoopBucket\bucket\<Name>.ps1   # 1st run
pwsh -NoProfile -File D:\Git\ScoopBucket\bucket\<Name>.ps1   # 2nd run — must succeed
```

Or run only the harness's drift checks (fast; no installs):

```powershell
Invoke-Pester -Path bucket\ManifestInstall.Tests.ps1 -Tag Light
```

### Working-copy installs (`Install-LocalManifest`)

To exercise a manifest *as it would install from a bucket* without
pushing first, use `Install-LocalManifest` (exported from the
`MarkMichaelis.ScoopBucket` module). It reads the working-copy
`<Name>.json`, rewrites the `url[]` entries to `file://` paths anchored
at your repo, drops a temp manifest into `$env:TEMP`, and runs
`scoop install` against it.

```powershell
Install-LocalManifest -ManifestPath bucket\AIAgents.json
# or, with $env:SCOOPBUCKET_LOCAL_REPO set to the repo root:
Install-LocalManifest -ManifestName AIAgents
```

After the install succeeds, `Install-LocalManifest` patches the apps'
Scoop metadata so the install looks (to `scoop update` and friends) as
if it had come from the registered `MarkMichaelis` bucket:

- `~/scoop/apps/<App>/current/install.json` — `bucket` field is stamped
  to `MarkMichaelis` (Scoop leaves it empty for file-path installs).
- `~/scoop/apps/<App>/current/manifest.json` — `url[]` entries are
  restored to canonical
  `https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/<leaf>`
  so future re-installs/updates fetch from the bucket, not your local
  working copy.

The patch is best-effort (`install.json` is Scoop's internal schema, no
public contract): missing files, malformed JSON, and absent app
directories emit a warning but never throw. Light unit coverage lives
in `bucket/LocalManifestInstallJson.Tests.ps1`.

**Version-skew caveat.** If your working copy's manifest carries a
higher version than master (typical mid-PR), `scoop update <App>` will
still say "up to date" until master catches up — Scoop compares the
canonical URL's content, not your working tree. Re-running
`Install-LocalManifest` is the right way to iterate; `scoop update` is
not.

### Heavy validate-installs — how the work is divided

`validate-installs.yml` installs the packages in the Windows container that
[`scripts/runner/`](scripts/runner/README.md) describes. It runs one job per
large bundle and one job, `Others`, for all the rest, so that each has a disk and
a clock of its own.
`.github/scripts/InstallPlan.ps1` holds the rules:

- **A new bundle needs no change.** It goes into `Others`. To give a bundle a job
  of its own, add it to `$OwnJobBundles`.
- **Each package is installed once.** If several bundles list it, the first one by
  name that installs it owns it. A bundle listed inside another bundle is not
  installed there.
- **Some packages are not installed.** The summary of the job gives the reason:
  off by default, a `CISkip`, a Store app, or an installer type that the check
  cannot run (`custom`, `dotnetTool`).
- **A job stops by itself** when its time budget is used up or the disk is nearly
  full. The remaining packages are listed as *not reached* and the job fails.
- **The checks after the installs** look only at the packages of their own job.

To install the packages of one bundle, for example on a test machine:

```powershell
& .github\scripts\Test-Installs.ps1 -Bundle GitTools
```

### Heavy validate-installs — local cleanup (`-Cleanup`)

`Test-Installs.ps1` (the Heavy CI driver) installs every package in the
bucket to prove they work on a clean Windows Server. In CI the container
is deleted at end-of-job so no cleanup is needed; if you
ever run the same script **locally** to debug a CI failure, every
successful install lingers on your dev box.

The opt-in `-Cleanup` switch fixes that:

```powershell
& .github\scripts\Test-Installs.ps1 -Cleanup
```

Behavior:

1. **Pre-install probe.** Before each install, the matching package
   manager is queried for the package at the same scope. If it was
   already there, the install proceeds (it's idempotent) but the
   package is **not** recorded for cleanup. Pre-existing user state is
   never touched.
2. **Install ledger.** Each install that the run *actually added* is
   appended to a JSON ledger
   (default: `$env:TEMP\ScoopBucket-Cleanup-Ledger.json`).
3. **End-of-run uninstall.** Inside the script's `finally` block, every
   ledger entry is uninstalled via the same package manager and scope
   that produced it (`winget uninstall --scope <scope>`,
   `choco uninstall`, `scoop uninstall -g`, `Uninstall-Module`).
4. **Crash recovery.** If a `-Cleanup` run aborts mid-flight (Ctrl+C,
   OOM, runner cancellation), the ledger file survives on disk. The
   next `-Cleanup` invocation replays it *before* discovery, so you
   restart from a known-clean state.

**Already-installed semantics:**

| Case | Behavior |
|---|---|
| Package was on host before the run, same manager + scope | Probe sees it → no ledger entry → cleanup leaves it. |
| Package was on host via a *different* manager (e.g. choco-installed 7zip vs winget bucket) | Each manager only sees its own database. Cleanup uninstalls only what *our* manager installed, against its own database. The other manager's copy is untouched. |
| Package installed at a different scope than what the bundle requested | Probe is scope-scoped; cleanup uninstalls only at the scope we recorded. |

**Why CI does not pass `-Cleanup`.** The workflow's subsequent steps
("Apply post-install hooks", "CLI availability discovery", "CLI
availability — pinned contract") all read from the installs left by
Test-Installs.ps1. Uninstalling between them would break the contract
checks. Runners are ephemeral so no state leaks anyway. `-Cleanup` is
a dev-box convenience, not a CI invariant.

Light unit coverage lives in
`.github/scripts/Test-InstallsCleanup.Tests.ps1`.

