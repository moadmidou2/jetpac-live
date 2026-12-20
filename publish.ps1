param(
    [string]$OutDir = 'out'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

$token  = $env:GH_TOKEN
$repo   = 'moadmidou2/jetpac-live'
$branch = 'main'
if (-not $token) { throw 'GH_TOKEN is not set in the build environment' }

$api = "https://api.github.com/repos/$repo"
$headers = @{
    Authorization          = "Bearer $token"
    Accept                 = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
    'User-Agent'           = 'jetpac-appveyor'
}

function Invoke-Gh([string]$Method, [string]$Uri, $Body = $null) {
    $req = @{ Method = $Method; Uri = $Uri; Headers = $headers }
    if ($null -ne $Body) {
        $req.ContentType = 'application/json'
        $req.Body = ($Body | ConvertTo-Json -Depth 8 -Compress)
    }
    return Invoke-RestMethod @req
}

# keep the previous subscription if this scan did not produce usable nodes
$subPath = Join-Path $OutDir 'sub.txt'
if (-not (Test-Path -LiteralPath $subPath)) { throw "missing $subPath" }
$subRaw = (Get-Content -LiteralPath $subPath -Raw).Trim()
if (-not $subRaw) { throw 'refusing to publish an empty subscription' }
try {
    $decoded = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($subRaw))
} catch {
    throw 'sub.txt is not valid base64'
}
$nodeLines = @($decoded -split "`r?`n" | Where-Object { $_ -match '^(hysteria2|hy2)://' })
if ($nodeLines.Count -eq 0) { throw 'subscription contains no nodes; previous one kept' }

$ref = Invoke-Gh 'GET' "$api/git/ref/heads/$branch"
$parentSha = $ref.object.sha
$parent = Invoke-Gh 'GET' "$api/git/commits/$parentSha"

$treeEntries = [System.Collections.Generic.List[object]]::new()
foreach ($name in @('sub.txt', 'sub-plain.txt', 'result.txt')) {
    $p = Join-Path $OutDir $name
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $p))
    $content = [Convert]::ToBase64String($bytes)
    $blob = Invoke-Gh 'POST' "$api/git/blobs" @{ content = $content; encoding = 'base64' }
    $treeEntries.Add(@{
        path = "out/$name"
        mode = '100644'
        type = 'blob'
        sha  = $blob.sha
    })
}

$newTree = Invoke-Gh 'POST' "$api/git/trees" @{
    base_tree = $parent.tree.sha
    tree      = @($treeEntries)
}
$stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')
$newCommit = Invoke-Gh 'POST' "$api/git/commits" @{
    message = "scan $stamp UTC [skip ci]"
    tree    = $newTree.sha
    parents = @($parentSha)
}
$null = Invoke-Gh 'PATCH' "$api/git/refs/heads/$branch" @{
    sha   = $newCommit.sha
    force = $false
}

Write-Host ("published {0} node(s) to {1}@{2} ({3})" -f $nodeLines.Count, $repo, $branch, $newCommit.sha.Substring(0, 7))
