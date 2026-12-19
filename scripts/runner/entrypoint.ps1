# Container entrypoint: run exactly one job, then exit (the container is
# started with --rm). The launcher passes the JIT config in
# ACTIONS_RUNNER_INPUT_JITCONFIG, which the runner reads itself and removes
# from its environment, so it is never on a command line or visible to jobs.
$ErrorActionPreference = 'Stop'
if (-not $env:ACTIONS_RUNNER_INPUT_JITCONFIG) {
    throw 'ACTIONS_RUNNER_INPUT_JITCONFIG is not set; start this image from Start-EphemeralRunnerLoop.ps1.'
}
& C:\actions-runner\run.cmd
exit $LASTEXITCODE
