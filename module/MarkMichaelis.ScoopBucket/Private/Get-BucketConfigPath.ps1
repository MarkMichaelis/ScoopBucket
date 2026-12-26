function Get-BucketConfigPath {
    <#
    .SYNOPSIS
        The path of a file in the bucket/ folder, such as a committed
        configuration.

    .DESCRIPTION
        Follows the link that RegisterBucketModule makes at
        <scoopRoot>\modules\MarkMichaelis.ScoopBucket. A plain '..' does not:
        it stays under <scoopRoot>, which has no bucket/ folder (#757).
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$RelativePath)

    $bucket = Resolve-BucketPath -CallerScriptRoot $PSScriptRoot
    # With no bucket, still name a path, so that the caller reports it missing.
    if (-not $bucket) { $bucket = Join-Path $PSScriptRoot '..\..\..\bucket' }
    Join-Path $bucket $RelativePath
}
