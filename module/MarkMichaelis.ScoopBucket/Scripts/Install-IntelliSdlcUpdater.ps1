#requires -Version 7.5
# The supported unattended install of the IntelliSDLC.ai machine updater
# (#715), copied from the last section of
# https://github.com/IntelliTect-Samples/IntelliSDLC.ai/blob/deployed/docs/updater-status.md
# Install-IntelliSdlcUpdater runs it as the signed-in user, not elevated. It
# never prompts, and running it again is safe.
$ErrorActionPreference = 'Stop'
$env:GIT_TERMINAL_PROMPT = '0'
$clone = Join-Path ([IO.Path]::GetTempPath()) "intellisdlc-$([guid]::NewGuid().ToString('N'))"
try {
    git clone --quiet --depth 1 --branch deployed https://github.com/IntelliTect-Samples/IntelliSDLC.ai.git $clone
    if ($LASTEXITCODE -ne 0) { throw "git clone exited $LASTEXITCODE" }
    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $clone 'Update-IntelliSDLC.ps1')
    if ($LASTEXITCODE -ne 0) { throw "Update-IntelliSDLC.ps1 exited $LASTEXITCODE; see intellisdlc-update.log in ~/.claude" }
}
finally { Remove-Item -LiteralPath $clone -Recurse -Force -ErrorAction SilentlyContinue }
