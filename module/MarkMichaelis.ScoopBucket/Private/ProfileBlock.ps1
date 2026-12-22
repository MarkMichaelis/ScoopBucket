function Set-ProfileBlock {
    <#
    .SYNOPSIS
        Write a marker-delimited block into a PowerShell profile, replacing any
        earlier copy in place.

    .DESCRIPTION
        The block is delimited by `# ScoopBucket:<Name>:BEGIN <Version>` and
        `# ScoopBucket:<Name>:END`. An earlier block (any version) is replaced
        where it stands; otherwise the block is appended after one blank line.
        The file is rewritten only when its content changes, so a rerun leaves
        it byte-identical. The profile keeps its encoding (including a BOM)
        and its line endings; a new file gets UTF-8 without a BOM and CRLF.

        If the BEGIN and END markers do not pair up (a hand edit), it leaves
        the profile alone rather than guessing where the block ends.

        Returns 'Written', 'Unchanged' or 'Unbalanced'. The caller writes any
        warning, so the caller's -WarningVariable captures it.

    .PARAMETER ProfilePath
        The profile file. Created, with its folder, when missing.

    .PARAMETER Name
        The block's marker name, e.g. 'DbxDrive'.

    .PARAMETER Version
        The version written after BEGIN. Bump it when the body changes shape.

    .PARAMETER Body
        The lines between the markers.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ProfilePath,
        [Parameter(Mandatory)][ValidatePattern('^\w+$')][string]$Name,
        [ValidatePattern('^\w+$')][string]$Version = 'v1',
        [Parameter(Mandatory)][string[]]$Body
    )

    # Read with BOM detection so the rewrite keeps the file's encoding.
    $content = ''
    $encoding = [Text.UTF8Encoding]::new($false)
    if (Test-Path -LiteralPath $ProfilePath) {
        $reader = [IO.StreamReader]::new($ProfilePath, $encoding, $true)
        try {
            $content = $reader.ReadToEnd()
            $encoding = $reader.CurrentEncoding
        } finally { $reader.Dispose() }
    }

    $nl = if ($content -match "`r`n" -or $content -notmatch "`n") { "`r`n" } else { "`n" }

    $begin = "# ScoopBucket:${Name}:BEGIN"
    $end = "# ScoopBucket:${Name}:END"
    $block = (@("$begin $Version") + $Body + $end) -join $nl
    $block += $nl

    $pattern = "(?ms)^$([regex]::Escape($begin)) \w+.*?^$([regex]::Escape($end))[^\S\r\n]*\r?\n?"
    $match = [regex]::Match($content, $pattern)
    $beginCount = [regex]::Matches($content, "(?m)^$([regex]::Escape($begin))").Count
    $endCount   = [regex]::Matches($content, "(?m)^$([regex]::Escape($end))").Count
    if ($beginCount -ne $endCount -or $beginCount -gt 1 -or ($beginCount -eq 1 -and -not $match.Success)) {
        return 'Unbalanced'
    }

    $updated = if ($match.Success) {
        $content.Substring(0, $match.Index) + $block + $content.Substring($match.Index + $match.Length)
    } else {
        $trimmed = $content.TrimEnd("`r", "`n")
        if ($trimmed) { "$trimmed$nl$nl$block" } else { $block }
    }

    if ($updated -ceq $content) { return 'Unchanged' }

    $dir = Split-Path -Parent $ProfilePath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($ProfilePath, $updated, $encoding)
    Write-Verbose "Wrote the $Name block to $ProfilePath."
    return 'Written'
}

function Write-UnbalancedProfileBlockWarning {
    <#
    .SYNOPSIS
        The warning for Set-ProfileBlock's 'Unbalanced' result.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProfilePath, [Parameter(Mandatory)][string]$Name)
    Write-Warning "$ProfilePath has a '# ScoopBucket:${Name}:BEGIN' line without a matching END (or the reverse); leaving it unchanged. Fix or remove the markers and rerun."
}
