# Container entrypoint: run exactly one job with the JIT config the launcher
# passed in, then exit (the container is started with --rm).
$ErrorActionPreference = 'Stop'
if (-not $env:RUNNER_JITCONFIG) { throw 'RUNNER_JITCONFIG is not set; start this image from Start-EphemeralRunnerLoop.ps1.' }
$jit = $env:RUNNER_JITCONFIG
Remove-Item Env:RUNNER_JITCONFIG   # keep it out of the job's environment
& C:\actions-runner\run.cmd --jitconfig $jit
exit $LASTEXITCODE
