function Read-ProfileText {
    <#
    .SYNOPSIS
        The text of a PowerShell profile and its encoding, for a caller that
        writes the whole file back. A missing file is an empty text.

    .DESCRIPTION
        Throws when the file holds bytes that are not valid in its encoding,
        such as one that Windows PowerShell saved in the ANSI code page.
        Without a BOM, the encoding is UTF-8. Reading it as UTF-8
        anyway turns each accented letter into a replacement character, and
        writing it back would make that loss permanent.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Path)

    $encoding = [Text.UTF8Encoding]::new($false)
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ Text = ''; Encoding = $encoding } }
    # A BOM in the file selects its encoding.
    $reader = [IO.StreamReader]::new($Path, $encoding, $true)
    try {
        $null = $reader.Peek()
        $encoding = $reader.CurrentEncoding
    } finally { $reader.Dispose() }
    # Decode strictly here, because the reader does not when it finds a BOM.
    $strict = [Text.Encoding]::GetEncoding($encoding.CodePage, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $start = $encoding.GetPreamble().Length
    try {
        $text = $strict.GetString($bytes, $start, $bytes.Length - $start)
    } catch [Text.DecoderFallbackException] {
        throw "$Path is not $($encoding.WebName.ToUpperInvariant()) text, so it was left unchanged. Save it as UTF-8 and run this again."
    }
    [pscustomobject]@{ Text = $text; Encoding = $encoding }
}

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
        the profile alone rather than guessing where the block ends. A profile
        that is not UTF-8 or UTF-16 text is left alone too, with an exception.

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

    # The rewrite keeps the file's encoding.
    $profileText = Read-ProfileText -Path $ProfilePath
    $content = $profileText.Text
    $encoding = $profileText.Encoding

    $nl = if ($content -match "`r`n" -or $content -notmatch "`n") { "`r`n" } else { "`n" }

    $begin = "# ScoopBucket:${Name}:BEGIN"
    $end = "# ScoopBucket:${Name}:END"
    $block = (@("$begin $Version") + $Body + $end) -join $nl
    $block += $nl

    $pattern = "(?ms)^$([regex]::Escape($begin)) \w+.*?^$([regex]::Escape($end))[^\S\r\n]*\r?\n?"
    $match = [regex]::Match($content, $pattern)
    $beginCount = [regex]::Matches($content, "(?m)^$([regex]::Escape($begin))").Count
    $endCount   = [regex]::Matches($content, "(?m)^$([regex]::Escape($end))").Count
    if ($beginCount -ne $endCount) {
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
