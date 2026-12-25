#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Live checks of the outside services this bucket uses (#734). They read only,
# except that they save modules under TestDrive. An outage elsewhere must not
# block a pull request, so they are not in the Light suite:
#   .\bucket\Invoke-Tests.ps1 -Tag Live
# The Live Services workflow runs them every week. The tests that install real
# apps are the *Real.Tests.ps1 files and the install validation.

BeforeDiscovery {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $relative = { param($Path) [IO.Path]::GetRelativePath($repoRoot, $Path) -replace '\\', '/' }

    $downloads = [Collections.Generic.List[hashtable]]::new()
    $clones = [Collections.Generic.List[hashtable]]::new()
    $galleryModules = [Collections.Generic.List[hashtable]]::new()

    # What the scripts download, clone and install, read from their code, so
    # that a new address is checked without a change here.
    $scripts = 'bucket', 'module' | ForEach-Object { Get-ChildItem (Join-Path $repoRoot $_) -Recurse -File -Filter *.ps1 } |
        Where-Object Name -NotLike '*.Tests.ps1' |
        # The Light suite discovers this file too, so parse only what can match.
        Where-Object { [IO.File]::ReadAllText($_.FullName) -match "https://|Install-Module" }
    foreach ($script in $scripts) {
        $ast = [Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$null, [ref]$null)
        $file = & $relative $script.FullName
        $constants = {
            param($Node)
            $Node.FindAll({ $args[0] -is [Management.Automation.Language.StringConstantExpressionAst] }, $false).Value
        }
        foreach ($command in $ast.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true)) {
            $words = @(& $constants $command)
            switch ($command.GetCommandName()) {
                { $_ -in 'Invoke-WebRequest', 'Invoke-RestMethod' } {
                    $words -match '^https://' | ForEach-Object { $downloads.Add(@{ File = $file; Url = $_ }) }
                }
                'git' {
                    if ($words -contains 'clone') { $words -match '^https://' | ForEach-Object { $clones.Add(@{ File = $file; Url = $_ }) } }
                }
                'Install-Module' {
                    $name = $words | Where-Object { $_ -notin 'Install-Module', 'PSGallery', 'AllUsers', 'CurrentUser', 'Stop' } | Select-Object -First 1
                    if ($name) { $galleryModules.Add(@{ File = $file; Module = $name }) }
                }
            }
        }
        foreach ($assignment in $ast.FindAll({ $args[0] -is [Management.Automation.Language.AssignmentStatementAst] -and "$($args[0].Left)" -match 'url$' }, $true)) {
            if ("$($assignment.Right)" -match "^'(https://[^']+)'$") { $downloads.Add(@{ File = $file; Url = $Matches[1] }) }
        }
    }

    # What the manifests download from elsewhere.
    foreach ($manifest in Get-ChildItem $PSScriptRoot -Recurse -File -Filter *.json) {
        $json = Get-Content -LiteralPath $manifest.FullName -Raw | ConvertFrom-Json -AsHashtable
        @($json.url) + @($json.architecture.Values.url) |
            Where-Object { $_ -match '^https?://' -and $_ -notmatch 'githubusercontent\.com/MarkMichaelis/ScoopBucket/' } |
            ForEach-Object { $downloads.Add(@{ File = & $relative $manifest.FullName; Url = $_ -replace '#/.*$' }) }
    }

    $feeds = (Get-Content (Join-Path $repoRoot 'module/MarkMichaelis.ScoopBucket/FeedPSModules.json') -Raw | ConvertFrom-Json).modules |
        ForEach-Object { @{ Module = $_.name; Feed = $_.feed } }
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Download addresses' -Tag 'Live' {
    BeforeAll {
        $script:http = [Net.Http.HttpClient]::new()
        $script:http.Timeout = [timespan]::FromSeconds(60)
        $script:http.DefaultRequestHeaders.UserAgent.ParseAdd('Mozilla/5.0 (Windows NT 10.0; Win64; x64)')
    }
    AfterAll { $script:http.Dispose() }

    It '<Url> answers with a file (<File>)' -ForEach $downloads {
        $response = $null
        foreach ($attempt in 1..3) {
            try {
                # The headers only: some of these files are hundreds of MB.
                $response = $script:http.GetAsync($Url, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
                if ([int]$response.StatusCode -lt 500) { break }
            } catch { if ($attempt -eq 3) { throw } }
            Start-Sleep -Seconds (5 * $attempt)
        }
        try {
            [int]$response.StatusCode | Should -Be 200
            # A vendor that retires a download often answers with a web page.
            "$($response.Content.Headers.ContentType)" | Should -Not -Match 'text/html'
        } finally { $response.Dispose() }
    }
}

Describe 'Git repositories' -Tag 'Live' {
    It '<Url> can be read without signing in (<File>)' -ForEach $clones {
        $saved = $env:GIT_TERMINAL_PROMPT
        $env:GIT_TERMINAL_PROMPT = '0'
        try { git ls-remote --heads $Url | Should -Not -BeNullOrEmpty } finally { $env:GIT_TERMINAL_PROMPT = $saved }
    }
}

Describe 'PowerShell Gallery' -Tag 'Live' {
    It 'has <Module> (<File>)' -ForEach $galleryModules {
        Find-PSResource -Name $Module -Repository PSGallery -Prerelease -ErrorAction Stop | Should -Not -BeNullOrEmpty
    }
}

Describe 'DbxProvider release on GitHub' -Tag 'Live' {
    It 'installs a module that loads, and a second run changes nothing' {
        $modules = Join-Path $TestDrive 'Modules'
        Install-DbxProviderModule -ModulesRoot $modules -WarningAction SilentlyContinue 6>$null
        $manifest = Get-ChildItem $modules -Recurse -Filter DbxProvider.psd1
        @($manifest).Count | Should -Be 1
        (Test-ModuleManifest $manifest.FullName).Version | Should -Be $manifest.Directory.Name
        $before = $manifest.LastWriteTimeUtc
        Install-DbxProviderModule -ModulesRoot $modules -WarningAction SilentlyContinue 6>$null
        (Get-ChildItem $modules -Recurse -Filter DbxProvider.psd1).LastWriteTimeUtc | Should -Be $before
    }
}

Describe 'Private module feeds' -Tag 'Live' {
    BeforeAll {
        # The same sign-in that Install-FeedPSModule uses.
        $script:token = & (Get-Module MarkMichaelis.ScoopBucket) { Get-FeedPSModuleToken }
        $script:list = Get-Content (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/FeedPSModules.json') -Raw | ConvertFrom-Json
    }

    It '<Feed> has <Module>' -ForEach $feeds {
        if (-not $script:token) { Set-ItResult -Skipped -Because 'there is no GitHub sign-in here'; return }
        $uri = ($script:list.feeds | Where-Object name -EQ $Feed).url -replace '/index\.json$', "/download/$($Module.ToLowerInvariant())/index.json"
        $basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("live:$script:token"))
        $answer = Invoke-RestMethod -Uri $uri -Headers @{ Authorization = "Basic $basic" } -SkipHttpErrorCheck -StatusCodeVariable status
        if ($status -in 401, 403) { Set-ItResult -Skipped -Because "this GitHub sign-in may not read the feed ($status)"; return }
        $answer.versions | Should -Not -BeNullOrEmpty
    }
}
