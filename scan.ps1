# Jetpac cloud scan - runs unattended on a GitHub Actions Windows runner.
# Tests every public source, keeps the alive hysteria2 / trojan / vless nodes
# with the right SNI (maps.google.com), rewrites them for Shadowrocket and
# publishes:
#   out/sub.txt        base64 subscription consumed by Shadowrocket
#   out/sub-plain.txt  same nodes as plain URIs (debugging)
#   out/result.txt     human summary of the run
#
# Ranking: speed first. A node needs $MinMbps or better AND $MaxLatency ms
# or better. Score = Mbps - ($LatWeight * latency) with a light latency
# weight, so the winners are genuinely the fastest ones that still feel
# responsive. The better of $FullSamples large transfers decides the speed,
# the best of three tiny round trips decides the latency.
#
# The sweep is wide, the expensive tests are not: every tcp node must answer
# a TLS ClientHello carrying sni=maps.google.com, and only the $ProbeCap
# nodes with the lowest connect time go on to the full 204 test. Latency is
# measured three times through the live tunnel; the fastest sample is kept.

param(
    [string]$OutDir = (Join-Path (Get-Location) 'out')
)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'

# ------------------------------------------------------------------ tuning ---
$MinMbps    = 15     # hard speed floor
$MaxLatency = 300    # hard latency ceiling, in ms
$LatWeight  = 0.15   # how hard latency bites in the score (speed leads)
$TopN       = 3      # how many winners to hand over
$Shortlist  = 14     # quick-scan survivors that get the accurate test
$ProbeCap   = 120    # closest tcp nodes that get the full 204 test
$QuickBytes = 800000
$FullBytes  = 10000000
$FullSamples = 3     # throughput samples per finalist, fastest kept
$QuickMinMbps = 2    # quick pass floor before the shortlist
$HyStartMs  = 2000   # hysteria2 needs a moment to bring the QUIC session up
$TrStartMs  = 900
$VlStartMs  = 900

$base = Join-Path $env:LOCALAPPDATA 'JetpacScan'
$bin  = Join-Path $base 'bin'
$work = Join-Path $base 'work'
$desk = $OutDir
$date = Get-Date -Format 'ddMM'
$txt  = Join-Path $desk ("Jetpac-Result-$date.txt")
$SNI  = 'maps.google.com'
$CheckUrl = 'http://connectivitycheck.gstatic.com/generate_204'
$SpeedUrl = 'http://speed.cloudflare.com/__down?bytes='

New-Item -ItemType Directory -Force -Path $bin, $work, $desk | Out-Null

# keep the folder at exactly one run - drop whatever the previous run left
Get-ChildItem -LiteralPath $desk -File -Filter 'Jetpac-*' -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- tooling ----

function Get-Hysteria {
    $p = Join-Path $bin 'hysteria.exe'
    if (Test-Path $p) { return $p }
    $local = 'C:\Users\MR\Documents\Default Project\jetpac\bin\hysteria.exe'
    if (Test-Path $local) { Copy-Item $local $p -Force; return $p }
    Write-Host '  fetching hysteria2 client (first run only)...' -ForegroundColor DarkGray
    try {
        Invoke-WebRequest -Uri 'https://github.com/apernet/hysteria/releases/latest/download/hysteria-windows-amd64.exe' `
            -OutFile $p -TimeoutSec 300
    } catch { }
    if (Test-Path $p) { return $p }
    return $null
}

function Get-Xray {
    $p = Join-Path $bin 'xray.exe'
    if (Test-Path $p) { return $p }
    $local = 'C:\Users\MR\Documents\Default Project\jetpac\bin\xray.exe'
    if (Test-Path $local) { Copy-Item $local $p -Force; return $p }
    Write-Host '  fetching xray-core 25.3.6 (first run only)...' -ForegroundColor DarkGray
    $zip = Join-Path $work 'xray.zip'
    try {
        Invoke-WebRequest -Uri 'https://github.com/XTLS/Xray-core/releases/download/v25.3.6/Xray-windows-64.zip' `
            -OutFile $zip -TimeoutSec 300
        Expand-Archive -Path $zip -DestinationPath $work -Force
        Copy-Item (Join-Path $work 'xray.exe') -Destination $p -Force
    } catch { }
    if (Test-Path $p) { return $p }
    return $null
}

# ---------------------------------------------------------------- sources ----

$sources = @(
    'https://raw.githubusercontent.com/anaer/Sub/main/clash.yaml'
    'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/clash.yml'
    'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/v2ray.txt'
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.yml'
    'https://raw.githubusercontent.com/mfuu/v2ray/master/sub'
    'https://raw.githubusercontent.com/roosterkid/openproxylist/main/V2RAY_RAW.txt'
    'https://raw.githubusercontent.com/mahdibland/V2RayAggregator/master/sub/sub_merge.txt'
    'https://raw.githubusercontent.com/mahdibland/V2RayAggregator/master/Eternity.txt'
    'https://raw.githubusercontent.com/Surfboardv2ray/TGParse/main/splitted/mixed'
    'https://raw.githubusercontent.com/Surfboardv2ray/TGParse/main/splitted/hysteria2'
    'https://raw.githubusercontent.com/Surfboardv2ray/TGParse/main/splitted/trojan'
    'https://raw.githubusercontent.com/ALIILAPRO/v2rayNG-Config/main/server.txt'
    'https://raw.githubusercontent.com/Kwinshadow/TelegramV2rayCollector/main/sublinks/mix.txt'
    'https://raw.githubusercontent.com/MhdiTaheri/V2rayCollector/main/sub/hysteria'
    'https://raw.githubusercontent.com/MhdiTaheri/V2rayCollector/main/sub/vless'
    'https://raw.githubusercontent.com/MhdiTaheri/V2rayCollector/main/sub/trojan'
    'https://raw.githubusercontent.com/MhdiTaheri/V2rayCollector/main/sub/mix'
    'https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub'
    'https://raw.githubusercontent.com/ripaojiedian/freenode/main/sub'
    'https://raw.githubusercontent.com/Au1rxx/free-vpn-subscriptions/main/output/protocol/hysteria2/v2ray-base64-0001.txt'
    'https://raw.githubusercontent.com/Argh94/Proxy-List/main/Hysteria2.txt'
    'https://raw.githubusercontent.com/0xRadikal/Free-v2ray-Configs/main/protocols/hysteria2.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/Spain.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/Portugal.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/France.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/Italy.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/Belgium.txt'
    'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Countries/Netherlands.txt'
)

function Expand-Payload([string]$raw) {
    if (-not $raw) { return '' }
    if ($raw -match '://') { return $raw }
    $clean = $raw -replace '\s', ''
    if ($clean.Length -lt 40) { return '' }
    try {
        $bytes = [Convert]::FromBase64String($clean)
        $dec = [Text.Encoding]::UTF8.GetString($bytes)
        if ($dec -match '://') { return $dec }
    } catch { }
    return ''
}

# ---------------------------------------------------------------- parsing ----

function Get-Field([string]$block, [string]$key) {
    if ($block -match "(?:^|[\s{,])$key\s*:\s*['`"]?([^,}`"'\r\n]+)") { return $Matches[1].Trim() }
    return $null
}

$Hy = [System.Collections.Generic.List[object]]::new()
$Tr = [System.Collections.Generic.List[object]]::new()
$Vl = [System.Collections.Generic.List[object]]::new()

function Add-Node($list, [string]$server, $port, [string]$pass, [string]$proto, [string]$extra) {
    if (-not $server -or -not $port -or -not $pass) { return }
    if ($server -match '[^0-9a-zA-Z\.\-]') { return }
    $n = [int]$port
    if ($n -lt 1 -or $n -gt 65535) { return }
    if ($pass.Length -gt 300) { return }
    $list.Add([pscustomobject]@{
        Server = $server
        Port   = $n
        Pass   = $pass
        Proto  = $proto
        Extra  = "$extra"
    })
}

function Parse-Clash([string]$txt) {
    $blockList = [System.Collections.Generic.List[string]]::new()
    $cur = $null
    foreach ($ln in ($txt -split "`r?`n")) {
        if ($ln -match '^\s*-\s+(\{|name:|type:)') {
            if ($null -ne $cur) { $blockList.Add($cur) }
            $cur = $ln
        } elseif ($null -ne $cur -and $ln -match '^\s+\S') {
            $cur += "`n" + $ln
        } elseif ($ln -match '^\S') {
            if ($null -ne $cur) { $blockList.Add($cur); $cur = $null }
        }
    }
    if ($null -ne $cur) { $blockList.Add($cur) }

    foreach ($b in $blockList) {
        $type = Get-Field $b 'type'
        if (-not $type) { continue }
        $srv = Get-Field $b 'server'
        $port = Get-Field $b 'port'
        if (-not $srv -or -not $port) { continue }

        switch ($type) {
            'hysteria2' {
                $pass = Get-Field $b 'password'
                if (-not $pass) { $pass = Get-Field $b 'auth' }
                $q = ''
                $obfs = Get-Field $b 'obfs'
                if ($obfs) {
                    $q = "obfs=$obfs"
                    $op = Get-Field $b 'obfs-password'
                    if ($op) { $q = "$q&obfs-password=$([uri]::EscapeDataString($op))" }
                }
                Add-Node $Hy $srv $port $pass 'hy' $q
            }
            'trojan' {
                $net = Get-Field $b 'network'
                if ($net -and $net -ne 'tcp') { continue }
                Add-Node $Tr $srv $port (Get-Field $b 'password') 'tr' ''
            }
            'vless' {
                $net = Get-Field $b 'network'
                if ($net -and $net -ne 'tcp') { continue }
                if ($b -match 'reality-opts|ws-opts|grpc-opts|h2-opts|flow\s*:') { continue }
                if ($b -notmatch 'tls\s*:\s*true') { continue }
                Add-Node $Vl $srv $port (Get-Field $b 'uuid') 'vl' ''
            }
        }
    }
}

function Parse-Uri([string]$txt) {
    foreach ($m in [regex]::Matches($txt, '(?:hysteria2|hy2)://[^\s"''<>]+')) {
        $u = $m.Value
        if ($u -match '^(?:hysteria2|hy2)://([^@]+)@(\[[^\]]+\]|[^:/?#]+):(\d+)(?:/?\?([^#]*))?') {
            # capture before touching $Matches again - the loop below clobbers it
            $userRaw = $Matches[1]; $hostRaw = $Matches[2]; $portRaw = $Matches[3]; $queryRaw = "$($Matches[4])"
            $keep = @()
            foreach ($p in ($queryRaw -split '&')) {
                if (-not $p) { continue }
                if ($p -match '^(sni|insecure|peer|security|type)=') { continue }
                $keep += $p
            }
            Add-Node $Hy ($hostRaw.Trim('[', ']')) $portRaw ([uri]::UnescapeDataString($userRaw)) 'hy' ($keep -join '&')
        }
    }
    foreach ($m in [regex]::Matches($txt, 'trojan://[^\s"''<>]+')) {
        $u = $m.Value
        if ($u -match '^trojan://([^@]+)@(\[[^\]]+\]|[^:/?#]+):(\d+)(?:\?([^#]*))?') {
            $userRaw = $Matches[1]; $hostRaw = $Matches[2]; $portRaw = $Matches[3]; $queryRaw = "$($Matches[4])"
            if ($queryRaw -match '(?:^|&)(type|net)=(ws|grpc|h2|xhttp)') { continue }
            if ($queryRaw -match '(?:^|&)security=none') { continue }
            Add-Node $Tr ($hostRaw.Trim('[', ']')) $portRaw ([uri]::UnescapeDataString($userRaw)) 'tr' ''
        }
    }
    foreach ($m in [regex]::Matches($txt, 'vless://[^\s"''<>]+')) {
        $u = $m.Value
        if ($u -match '^vless://([^@]+)@(\[[^\]]+\]|[^:/?#]+):(\d+)(?:\?([^#]*))?') {
            $userRaw = $Matches[1]; $hostRaw = $Matches[2]; $portRaw = $Matches[3]; $queryRaw = "$($Matches[4])"
            if ($queryRaw -notmatch '(?:^|&)security=tls') { continue }
            if ($queryRaw -match '(?:^|&)type=(ws|grpc|h2|xhttp|kcp|quic)') { continue }
            if ($queryRaw -match '(?:^|&)pbk=') { continue }
            if ($queryRaw -match '(?:^|&)flow=') { continue }
            $id = [uri]::UnescapeDataString($userRaw)
            if ($id -notmatch '^[0-9a-fA-F\-]{32,40}$') { continue }
            Add-Node $Vl ($hostRaw.Trim('[', ']')) $portRaw $id 'vl' ''
        }
    }
}

# ---------------------------------------------------------------- configs ----

function New-NodeRun($node, [int]$localPort) {
    $cfg = Join-Path $work ("n-{0}" -f $localPort)
    switch ($node.Proto) {
        'hy' {
            $cfg = "$cfg.yaml"
            $esc = [uri]::EscapeDataString($node.Pass)
            $q = ''
            if ($node.Extra) { $q = "$($node.Extra)&" }
            @"
server: hysteria2://$esc@$($node.Server):$($node.Port)/?$q`sni=$SNI&insecure=1
socks5:
  listen: 127.0.0.1:$localPort
"@ | Set-Content -Path $cfg -Encoding UTF8
            return [pscustomobject]@{ Exe = $script:HysteriaExe; Args = @('client', '-c', "`"$cfg`""); Wait = $HyStartMs }
        }
        'tr' {
            $cfg = "$cfg.json"
            $conf = @{
                log       = @{ loglevel = 'none' }
                inbounds  = @(@{ port = $localPort; listen = '127.0.0.1'; protocol = 'socks'; settings = @{ udp = $false } })
                outbounds = @(@{
                    protocol       = 'trojan'
                    settings       = @{ servers = @(@{ address = $node.Server; port = [int]$node.Port; password = $node.Pass }) }
                    streamSettings = @{ network = 'tcp'; security = 'tls'; tlsSettings = @{ serverName = $SNI; allowInsecure = $true } }
                })
            }
            $conf | ConvertTo-Json -Depth 8 | Set-Content -Path $cfg -Encoding UTF8
            return [pscustomobject]@{ Exe = $script:XrayExe; Args = @('run', '-c', $cfg); Wait = $TrStartMs }
        }
        'vl' {
            $cfg = "$cfg.json"
            $conf = @{
                log       = @{ loglevel = 'none' }
                inbounds  = @(@{ port = $localPort; listen = '127.0.0.1'; protocol = 'socks'; settings = @{ udp = $false } })
                outbounds = @(@{
                    protocol       = 'vless'
                    settings       = @{ vnext = @(@{ address = $node.Server; port = [int]$node.Port; users = @(@{ id = $node.Pass; encryption = 'none' }) }) }
                    streamSettings = @{ network = 'tcp'; security = 'tls'; tlsSettings = @{ serverName = $SNI; allowInsecure = $true } }
                })
            }
            $conf | ConvertTo-Json -Depth 8 | Set-Content -Path $cfg -Encoding UTF8
            return [pscustomobject]@{ Exe = $script:XrayExe; Args = @('run', '-c', $cfg); Wait = $VlStartMs }
        }
    }
    return $null
}

function Get-Uri($n, [string]$label) {
    $p = [uri]::EscapeDataString($n.Pass)
    switch ($n.Proto) {
        'hy' {
            $q = ''
            if ($n.Extra) { $q = "$($n.Extra)&" }
            return "hysteria2://$p@$($n.Server):$($n.Port)/?$q`sni=$SNI&insecure=1#$label"
        }
        'tr' { return "trojan://$p@$($n.Server):$($n.Port)?sni=$SNI&allowInsecure=1#$label" }
        'vl' { return "vless://$p@$($n.Server):$($n.Port)?encryption=none&security=tls&type=tcp&sni=$SNI&allowInsecure=1#$label" }
    }
    return ''
}

function Get-Rtt([string]$hostName, [int]$port) {
    $best = -1.0
    for ($i = 0; $i -lt 3; $i++) {
        $tcp = [Net.Sockets.TcpClient]::new()
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ar = $tcp.BeginConnect($hostName, $port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(1500) -and $tcp.Connected) {
                $sw.Stop()
                $ms = $sw.Elapsed.TotalMilliseconds
                if ($best -lt 0 -or $ms -lt $best) { $best = $ms }
            }
        } catch { }
        finally { $tcp.Dispose() }
    }
    if ($best -lt 0) { return 0 }
    return [math]::Round($best, 0)
}

function Build-ClientHello([string]$hostName) {
    # Minimal TLS 1.2 ClientHello carrying a single SNI entry. Enough for any
    # normal endpoint to answer with a TLS record, which is all the pre-filter
    # needs; we never finish a handshake with these bytes.
    $nameBytes = [Text.Encoding]::ASCII.GetBytes($hostName)

    $ext = [IO.MemoryStream]::new()
    $ew  = [IO.BinaryWriter]::new($ext)
    $sniLen  = 5 + $nameBytes.Length
    $listLen = 3 + $nameBytes.Length
    foreach ($b in @(0x00, 0x00, (($sniLen -shr 8) -band 0xFF), ($sniLen -band 0xFF),
                     (($listLen -shr 8) -band 0xFF), ($listLen -band 0xFF), 0x00,
                     (($nameBytes.Length -shr 8) -band 0xFF), ($nameBytes.Length -band 0xFF))) {
        $ew.Write([byte]$b)
    }
    $ew.Write($nameBytes)
    # supported_groups: x25519, secp256r1
    foreach ($b in @(0x00, 0x0a, 0x00, 0x06, 0x00, 0x04, 0x00, 0x1d, 0x00, 0x17)) { $ew.Write([byte]$b) }
    # signature_algorithms: ecdsa_sha256, rsa_pss_sha256, rsa_pkcs1_sha256
    foreach ($b in @(0x00, 0x0d, 0x00, 0x08, 0x00, 0x06, 0x04, 0x03, 0x08, 0x04, 0x04, 0x01)) { $ew.Write([byte]$b) }
    $ew.Flush()
    $extBytes = $ext.ToArray()

    $body = [IO.MemoryStream]::new()
    $bw   = [IO.BinaryWriter]::new($body)
    $bw.Write([byte]0x03); $bw.Write([byte]0x03)
    $rnd = [byte[]]::new(32)
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rnd)
    $bw.Write($rnd)
    $bw.Write([byte]0x00)
    # cipher suites (2-byte count first), then one null compression method
    foreach ($b in @(0x00, 0x08, 0x13, 0x01, 0x13, 0x02, 0xc0, 0x2f, 0xc0, 0x30, 0x01, 0x00)) {
        $bw.Write([byte]$b)
    }
    $bw.Write([byte](($extBytes.Length -shr 8) -band 0xFF))
    $bw.Write([byte]($extBytes.Length -band 0xFF))
    $bw.Write($extBytes)
    $bw.Flush()
    $bodyBytes = $body.ToArray()

    $hs = [IO.MemoryStream]::new()
    $hw = [IO.BinaryWriter]::new($hs)
    $hw.Write([byte]0x01)
    $len = $bodyBytes.Length
    $hw.Write([byte](($len -shr 16) -band 0xFF))
    $hw.Write([byte](($len -shr 8) -band 0xFF))
    $hw.Write([byte]($len -band 0xFF))
    $hw.Write($bodyBytes)
    $hw.Flush()
    $hsBytes = $hs.ToArray()

    $rec = [IO.MemoryStream]::new()
    $rw  = [IO.BinaryWriter]::new($rec)
    $rw.Write([byte]0x16); $rw.Write([byte]0x03); $rw.Write([byte]0x01)
    $rw.Write([byte](($hsBytes.Length -shr 8) -band 0xFF))
    $rw.Write([byte]($hsBytes.Length -band 0xFF))
    $rw.Write($hsBytes)
    $rw.Flush()
    return $rec.ToArray()
}

# ------------------------------------------------------------------- main ----

# Clear-Host throws when stdout is a pipe (background run, log capture).
if (-not [Console]::IsOutputRedirected) { try { Clear-Host } catch { } }
Write-Host ''
Write-Host '  JETPAC DAILY NODE SCAN' -ForegroundColor Cyan
Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
Write-Host ''

$script:HysteriaExe = Get-Hysteria
$script:XrayExe     = Get-Xray
if (-not $script:HysteriaExe -and -not $script:XrayExe) {
    Write-Host '  ERROR: could not obtain a client binary.' -ForegroundColor Red
    return
}

$parallel = $PSVersionTable.PSVersion.Major -ge 7
Write-Host ("  [1/7] clients ready ({0})" -f $(if ($parallel) { 'parallel' } else { 'sequential' })) -ForegroundColor Green

# --- pull every pool at once
$chunks = @()
if ($parallel) {
    $chunks = @($sources | ForEach-Object -Parallel {
        try { (Invoke-WebRequest -Uri $_ -UseBasicParsing -TimeoutSec 45).Content } catch { '' }
    } -ThrottleLimit 8)
} else {
    foreach ($u in $sources) {
        try { $chunks += (Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 45).Content } catch { }
    }
}
$payloadParts = @()
foreach ($chunk in $chunks) {
    $expanded = Expand-Payload $chunk
    if ($expanded) { $payloadParts += $expanded }
}
$fetched = $payloadParts.Count
$payload = $payloadParts -join "`n"
Write-Host ("  [2/7] sources: {0} of {1} gave a usable list" -f $fetched, $sources.Count) -ForegroundColor Green

Parse-Clash $payload
Parse-Uri $payload

$Hy = @($Hy | Sort-Object Server, Port, Pass -Unique)
$Tr = @($Tr | Sort-Object Server, Port, Pass -Unique)
$Vl = @($Vl | Sort-Object Server, Port, Pass -Unique)
Write-Host ("        candidates: {0} hysteria2 / {1} trojan / {2} vless" -f $Hy.Count, $Tr.Count, $Vl.Count) -ForegroundColor DarkGray

# --- resolve every hostname, in parallel
$all = @($Hy) + @($Tr) + @($Vl)
if ($all.Count -eq 0) {
    Write-Host '  No node could be parsed from any pool.' -ForegroundColor Yellow
    return
}

if ($parallel) {
    $all = @($all | ForEach-Object -Parallel {
        $n = $_
        if ($n.Server -match '^\d+\.\d+\.\d+\.\d+$') {
            $n | Add-Member -NotePropertyName IP -NotePropertyValue $n.Server -Force
            return $n
        }
        try {
            $ips = [Net.Dns]::GetHostAddresses($n.Server) |
                   Where-Object { $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork }
            if ($ips.Count -gt 0) {
                $n | Add-Member -NotePropertyName IP -NotePropertyValue $ips[0].IPAddressToString -Force
                return $n
            }
        } catch { }
        return $null
    } -ThrottleLimit 24)
} else {
    $res = @()
    foreach ($n in $all) {
        if ($n.Server -match '^\d+\.\d+\.\d+\.\d+$') {
            $n | Add-Member -NotePropertyName IP -NotePropertyValue $n.Server -Force
            $res += $n
        } else {
            try {
                $ips = [Net.Dns]::GetHostAddresses($n.Server) |
                       Where-Object { $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork }
                if ($ips.Count -gt 0) {
                    $n | Add-Member -NotePropertyName IP -NotePropertyValue $ips[0].IPAddressToString -Force
                    $res += $n
                }
            } catch { }
        }
    }
    $all = $res
}
$all = @($all | Where-Object { $_ })
Write-Host ("  [3/7] resolved: {0}" -f $all.Count) -ForegroundColor Green

$hyNodes = @($all | Where-Object { $_.Proto -eq 'hy' })
$tcpCand = @($all | Where-Object { $_.Proto -ne 'hy' })

# --- stage a: tcp reachability + connect time, cheap and wide
Write-Host ("        tcp sweep over {0} tcp nodes..." -f $tcpCand.Count) -ForegroundColor DarkGray
if ($parallel) {
    $tcpReach = @($tcpCand | ForEach-Object -Parallel {
        $n = $_
        $tcp = [Net.Sockets.TcpClient]::new()
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ar = $tcp.BeginConnect($n.IP, [int]$n.Port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(1500) -and $tcp.Connected) {
                $sw.Stop()
                $n | Add-Member -NotePropertyName TcpMs -NotePropertyValue ([math]::Round($sw.Elapsed.TotalMilliseconds, 0)) -Force
                return $n
            }
        } catch { }
        finally { $tcp.Dispose() }
        return $null
    } -ThrottleLimit 64)
} else {
    $tcpReach = @()
    foreach ($n in $tcpCand) {
        $tcp = [Net.Sockets.TcpClient]::new()
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ar = $tcp.BeginConnect($n.IP, [int]$n.Port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(1200) -and $tcp.Connected) {
                $sw.Stop()
                $n | Add-Member -NotePropertyName TcpMs -NotePropertyValue ([math]::Round($sw.Elapsed.TotalMilliseconds, 0)) -Force
                $tcpReach += $n
            }
        } catch { }
        finally { $tcp.Dispose() }
    }
}
$tcpReach = @($tcpReach | Where-Object { $_ })
Write-Host ("        {0} of {1} answer on tcp" -f $tcpReach.Count, $tcpCand.Count) -ForegroundColor DarkGray

# --- stage b: does the endpoint answer a TLS ClientHello carrying our SNI?
# A full SslStream handshake is the wrong test here - trojan/vless endpoints
# only speak their own protocol and .NET reports them as corrupt frames.
# What matters is that the server answers with a TLS record at all; the 204
# test right after is the real proof.
$hello = Build-ClientHello $SNI
Write-Host ("        tls/sni probe over {0}..." -f $tcpReach.Count) -ForegroundColor DarkGray
if ($parallel) {
    $tlsOk = @($tcpReach | ForEach-Object -Parallel {
        $n = $_
        $tcp = [Net.Sockets.TcpClient]::new()
        try {
            $ar = $tcp.BeginConnect($n.IP, [int]$n.Port, $null, $null)
            if (-not ($ar.AsyncWaitHandle.WaitOne(1200) -and $tcp.Connected)) { return $null }
            $tcp.NoDelay = $true
            $s = $tcp.GetStream()
            $s.Write($using:hello, 0, $using:hello.Length)
            $s.ReadTimeout = 3000
            $buf = [byte[]]::new(5)
            $got = 0
            while ($got -lt 5) {
                $r = $s.Read($buf, $got, 5 - $got)
                if ($r -le 0) { break }
                $got += $r
            }
            if ($got -eq 5 -and $buf[0] -eq 0x16 -and $buf[1] -eq 0x03) { return $n }
        } catch { }
        finally { $tcp.Dispose() }
        return $null
    } -ThrottleLimit 48)
} else {
    $tlsOk = @()
    foreach ($n in $tcpReach) {
        $tcp = [Net.Sockets.TcpClient]::new()
        try {
            $ar = $tcp.BeginConnect($n.IP, [int]$n.Port, $null, $null)
            if ($ar.AsyncWaitHandle.WaitOne(1200) -and $tcp.Connected) {
                $tcp.NoDelay = $true
                $s = $tcp.GetStream()
                $s.Write($hello, 0, $hello.Length)
                $s.ReadTimeout = 3000
                $buf = [byte[]]::new(5)
                $got = 0
                while ($got -lt 5) {
                    $r = $s.Read($buf, $got, 5 - $got)
                    if ($r -le 0) { break }
                    $got += $r
                }
                if ($got -eq 5 -and $buf[0] -eq 0x16 -and $buf[1] -eq 0x03) { $tlsOk += $n }
            }
        } catch { }
        finally { $tcp.Dispose() }
    }
}
$tlsAll  = @($tlsOk | Where-Object { $_ })
$tlsPass = $tlsAll.Count
$tlsOk   = @($tlsAll | Sort-Object TcpMs | Select-Object -First $ProbeCap)
Write-Host ("  [4/7] tls + sni: {0} answered  (closest {1} kept for the 204 test)" -f $tlsPass, $tlsOk.Count) -ForegroundColor Green

$probeSet = @($hyNodes) + @($tlsOk)
if ($probeSet.Count -eq 0) {
    Write-Host '  Nothing reached the TLS stage. Pools may be down.' -ForegroundColor Yellow
    return
}

# --- stage c: the real 204 test through the proxy
$jobs = @()
$port = 27000
foreach ($n in $probeSet) {
    $port++
    $run = New-NodeRun $n $port
    if ($run) {
        $jobs += [pscustomobject]@{
            Node = $n; Proto = $n.Proto; LocalPort = $port
            Exe = $run.Exe; Args = $run.Args; Wait = $run.Wait
        }
    }
}
Write-Host ("  [5/7] proving {0} candidates through the tunnel..." -f $jobs.Count) -ForegroundColor Green

if ($parallel) {
    $checkUrl = $CheckUrl
    $alive = @($jobs | ForEach-Object -Parallel {
        $j = $_
        $proc = $null
        try {
            $proc = Start-Process -FilePath $j.Exe -ArgumentList $j.Args -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds $j.Wait
            $code = & curl.exe -s -o NUL -w '%{http_code}' --max-time 8 `
                      -x ("socks5h://127.0.0.1:{0}" -f $j.LocalPort) $using:checkUrl
            if ("$code" -eq '204') { return [pscustomobject]@{ Node = $j.Node; Proto = $j.Proto } }
        } catch { }
        finally { if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } }
        return $null
    } -ThrottleLimit 16)
} else {
    $alive = @()
    foreach ($j in $jobs) {
        $proc = $null
        try {
            $proc = Start-Process -FilePath $j.Exe -ArgumentList $j.Args -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds $j.Wait
            $code = & curl.exe -s -o NUL -w '%{http_code}' --max-time 8 `
                      -x ("socks5h://127.0.0.1:{0}" -f $j.LocalPort) $CheckUrl
            if ("$code" -eq '204') { $alive += [pscustomobject]@{ Node = $j.Node; Proto = $j.Proto } }
        } catch { }
        finally { if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } }
    }
}
$alive = @($alive | Where-Object { $_ })
Write-Host ("        {0} alive" -f $alive.Count) -ForegroundColor Green
if ($alive.Count -eq 0) {
    Write-Host '  No node answered. Nothing to rank.' -ForegroundColor Yellow
    return
}

# --- stage d: quick throughput pass, wide throttle, small sample
$qjobs = @()
$port = 28000
foreach ($a in $alive) {
    $port++
    $run = New-NodeRun $a.Node $port
    if ($run) {
        $qjobs += [pscustomobject]@{
            Node = $a.Node; Proto = $a.Proto; LocalPort = $port
            Exe = $run.Exe; Args = $run.Args; Wait = $run.Wait
        }
    }
}
Write-Host ("  [6/7] quick speed test on {0} nodes..." -f $qjobs.Count) -ForegroundColor Green

if ($parallel) {
    $qbytes = $QuickBytes
    $speedUrl = $SpeedUrl
    $quick = @($qjobs | ForEach-Object -Parallel {
        $j = $_
        $proc = $null
        $mbps = 0.0
        try {
            $proc = Start-Process -FilePath $j.Exe -ArgumentList $j.Args -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds $j.Wait
            $raw = & curl.exe -s -o NUL -w '%{http_code} %{speed_download}' --max-time 12 `
                     -x ("socks5h://127.0.0.1:{0}" -f $j.LocalPort) ("{0}{1}" -f $using:speedUrl, $using:qbytes)
            $parts = "$raw".Trim() -split '\s+'
            if ($parts.Count -ge 2) { $mbps = [double]$parts[1] * 8.0 / 1000000.0 }
        } catch { }
        finally { if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } }
        [pscustomobject]@{ Node = $j.Node; Proto = $j.Proto; Mbps = [math]::Round($mbps, 1) }
    } -ThrottleLimit 8)
} else {
    $quick = @()
    foreach ($j in $qjobs) {
        $proc = $null
        $mbps = 0.0
        try {
            $proc = Start-Process -FilePath $j.Exe -ArgumentList $j.Args -PassThru -WindowStyle Hidden
            Start-Sleep -Milliseconds $j.Wait
            $raw = & curl.exe -s -o NUL -w '%{http_code} %{speed_download}' --max-time 12 `
                     -x ("socks5h://127.0.0.1:{0}" -f $j.LocalPort) ("{0}{1}" -f $SpeedUrl, $QuickBytes)
            $parts = "$raw".Trim() -split '\s+'
            if ($parts.Count -ge 2) { $mbps = [double]$parts[1] * 8.0 / 1000000.0 }
        } catch { }
        finally { if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } }
        $quick += [pscustomobject]@{ Node = $j.Node; Proto = $j.Proto; Mbps = [math]::Round($mbps, 1) }
    }
}

# cheap ranking for the shortlist: throughput minus a light latency penalty,
# using the connect time from the tcp sweep when we have one
foreach ($q in $quick) {
    $t = 150.0
    if ($q.Node.PSObject.Properties['TcpMs'] -and $q.Node.TcpMs -gt 0) { $t = [double]$q.Node.TcpMs }
    $q | Add-Member -NotePropertyName Quality -NotePropertyValue ([math]::Round($q.Mbps - 0.15 * $t, 1)) -Force
}
$shortlist = @($quick | Where-Object { $_.Mbps -ge $QuickMinMbps } | Sort-Object Quality -Descending | Select-Object -First $Shortlist)
Write-Host ("        shortlist: {0}" -f $shortlist.Count) -ForegroundColor DarkGray

# --- stage e: accurate test, several large samples, then score
Write-Host '  [7/7] accurate test + ranking...' -ForegroundColor Green
$final = @()
$port = 29000
foreach ($s in $shortlist) {
    $port++
    $run = New-NodeRun $s.Node $port
    if (-not $run) { continue }

    $proc = $null
    $best = 0.0; $lat = 0.0; $rtt = 0
    try {
        $proc = Start-Process -FilePath $run.Exe -ArgumentList $run.Args -PassThru -WindowStyle Hidden
        Start-Sleep -Milliseconds $run.Wait
        $proxy = "socks5h://127.0.0.1:$port"

        $geo = & curl.exe -s --max-time 10 -x $proxy 'http://ip-api.com/json/?fields=status,country,city,isp'
        $country = ''; $city = ''
        try {
            $j = $geo | ConvertFrom-Json
            if ($j.status -eq 'success') { $country = $j.country; $city = $j.city }
        } catch { }

        # three tiny requests through the tunnel - the min is the honest round trip
        for ($i = 0; $i -lt 3; $i++) {
            $t = & curl.exe -s -o NUL -w '%{time_total}' --max-time 6 -x $proxy $CheckUrl
            if ("$t" -match '^\d+(\.\d+)?$') {
                $ms = [double]$t * 1000.0
                if ($ms -gt 0 -and ($lat -le 0 -or $ms -lt $lat)) { $lat = $ms }
            }
        }
        # full-size throughput samples, keep the fastest one
        $maxT = [int][math]::Ceiling($FullBytes / 250000)   # ~250 KB/s floor
        for ($i = 0; $i -lt $FullSamples; $i++) {
            $raw = & curl.exe -s -o NUL -w '%{http_code} %{speed_download}' --max-time $maxT `
                     -x $proxy ("{0}{1}" -f $SpeedUrl, $FullBytes)
            $parts = "$raw".Trim() -split '\s+'
            if ($parts.Count -ge 2 -and $parts[0] -eq '200') {
                $m = [double]$parts[1] * 8.0 / 1000000.0
                if ($m -gt $best) { $best = $m }
            }
        }
        $rtt = 0
    } catch { }
    finally { if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } }

    if ($lat -le 0) { $rtt = Get-Rtt $s.Node.IP ([int]$s.Node.Port); $lat = $rtt }
    $score = [math]::Round($best - ($LatWeight * $lat), 1)

    $verdict = 'ok'
    if ($best -lt $MinMbps) { $verdict = 'slow' }
    elseif ($lat -gt $MaxLatency) { $verdict = 'laggy' }

    Write-Host ("        {0}:{1}  {2} Mbps  {3} ms  rtt {4} ms  score {5}  [{6}]" -f `
        $s.Node.Server, $s.Node.Port, [math]::Round($best, 1), [math]::Round($lat, 0), $rtt, $score, $verdict) -ForegroundColor DarkGray

    if ($verdict -eq 'ok') {
        $final += [pscustomobject]@{
            Server  = $s.Node.Server
            Port    = [int]$s.Node.Port
            Pass    = $s.Node.Pass
            Extra   = $s.Node.Extra
            Proto   = $s.Proto
            Country = $country
            City    = $city
            Mbps    = [math]::Round($best, 1)
            Latency = [math]::Round($lat, 0)
            Rtt     = $rtt
            Score   = $score
        }
    }
}

$final = @($final | Sort-Object Score -Descending)

# ------------------------------------------------------------ subscription ---
# Order: accurate-tested qualifiers first, then every other alive hysteria2
# node. Shadowrocket pings them all on the phone; the lowest ping wins on the
# capped Jetpac line.
$ipByKey = @{}
foreach ($a in $alive) {
    $n = $a.Node
    $k = "{0}:{1}:{2}" -f $n.Server, $n.Port, $n.Pass
    if ($n.IP) { $ipByKey[$k] = [string]$n.IP }
}

$entry = [System.Collections.Generic.List[object]]::new()
$seen = @{}
foreach ($v in $final) {
    $k = "{0}:{1}:{2}" -f $v.Server, $v.Port, $v.Pass
    if ($seen.ContainsKey($k)) { continue }
    $seen[$k] = 1
    $ip = ''
    if ($ipByKey.ContainsKey($k)) { $ip = $ipByKey[$k] }
    $entry.Add([pscustomobject]@{
        Server = $v.Server; Port = $v.Port; Pass = $v.Pass; Extra = [string]$v.Extra; Proto = $v.Proto
        City = $v.City; Country = $v.Country; Mbps = $v.Mbps; Latency = $v.Latency
        IP = $ip; State = 'tested'
    })
}
foreach ($a in $alive) {
    if ($a.Proto -ne 'hy') { continue }
    $n = $a.Node
    $k = "{0}:{1}:{2}" -f $n.Server, $n.Port, $n.Pass
    if ($seen.ContainsKey($k)) { continue }
    $seen[$k] = 1
    $entry.Add([pscustomobject]@{
        Server = $n.Server; Port = $n.Port; Pass = $n.Pass; Extra = [string]$n.Extra; Proto = 'hy'
        City = ''; Country = ''; Mbps = 0; Latency = 0
        IP = [string]$n.IP; State = 'alive'
    })
}
if ($entry.Count -gt 80) { $entry = $entry.GetRange(0, 80) }

# one free geo batch for the alive nodes so the labels show a city
$geo = @{}
$geoIps = @($entry | Where-Object { $_.IP -match '^\d+\.\d+\.\d+\.\d+$' } | ForEach-Object { $_.IP } | Sort-Object -Unique | Select-Object -First 100)
if ($geoIps.Count -gt 0) {
    try {
        $body = ConvertTo-Json -InputObject @($geoIps) -Compress
        $res = Invoke-RestMethod -Uri 'http://ip-api.com/batch?fields=query,country,city' -Method Post `
                   -ContentType 'application/json' -Body $body -TimeoutSec 30
        foreach ($g in @($res)) {
            if ($g.query) { $geo[$g.query] = [pscustomobject]@{ Country = [string]$g.country; City = [string]$g.city } }
        }
    } catch { }
}

$used = @{}
$subUris = [System.Collections.Generic.List[string]]::new()
$meta = [System.Collections.Generic.List[object]]::new()
foreach ($e in $entry) {
    $city = ($e.City -replace '\s+', '')
    $country = ($e.Country -replace '\s+', '')
    if ((-not $city -or -not $country) -and $e.IP -and $geo.ContainsKey($e.IP)) {
        if (-not $country) { $country = ($geo[$e.IP].Country -replace '\s+', '') }
        if (-not $city) { $city = ($geo[$e.IP].City -replace '\s+', '') }
    }
    if (-not $city) { $city = $country }
    if (-not $city) { $city = 'Node' }

    switch ($e.Proto) {
        'hy' { $prefix = 'Jetpac-Hy' }
        'tr' { $prefix = 'Jetpac-Tr' }
        default { $prefix = 'Jetpac-Vl' }
    }

    $label = "$prefix-$city-$date"
    $n2 = 2
    while ($used.ContainsKey($label)) { $label = "$prefix-$city-$date-$n2"; $n2++ }
    $used[$label] = 1

    $node = [pscustomobject]@{ Server = $e.Server; Port = $e.Port; Pass = $e.Pass; Extra = $e.Extra; Proto = $e.Proto }
    $uri = Get-Uri $node $label
    $subUris.Add($uri)
    $meta.Add([pscustomobject]@{ Label = $label; Uri = $uri; State = $e.State; Country = $country; City = $city; Mbps = $e.Mbps; Latency = $e.Latency })
}

New-Item -ItemType Directory -Force -Path $desk | Out-Null
$plain = ($subUris -join "`n")
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($plain))
Set-Content -LiteralPath (Join-Path $desk 'sub-plain.txt') -Value $plain -Encoding utf8
Set-Content -LiteralPath (Join-Path $desk 'sub.txt') -Value $b64 -Encoding ascii

$lines = @()
$lines += "Jetpac cloud scan - $(Get-Date -Format 'yyyy-MM-dd HH:mm') UTC"
$lines += '=' * 66
$lines += ''
$lines += (("sources    : {0} of {1} usable" -f $fetched, $sources.Count))
$lines += (("candidates : {0} hysteria2 / {1} trojan / {2} vless" -f $Hy.Count, $Tr.Count, $Vl.Count))
$lines += (("resolved   : {0}" -f $all.Count))
$lines += (("tcp reach  : {0} of {1}" -f $tcpReach.Count, $tcpCand.Count))
$lines += (("tls + sni  : {0} answered" -f $tlsPass))
$lines += (("probed     : {0} nodes" -f $probeSet.Count))
$lines += (("passed 204 : {0}" -f $alive.Count))
$lines += (("shortlist  : {0}" -f $shortlist.Count))
$lines += (("qualified  : {0}  (>= {1} Mbps, <= {2} ms)" -f $final.Count, $MinMbps, $MaxLatency))
$lines += (("ranking    : score = Mbps - {0} x latency" -f $LatWeight))
$lines += (("subscribed : {0} nodes (top {1} accurate-tested, then alive)" -f $subUris.Count, $final.Count))
$lines += ''
$lines += '-' * 66
$lines += ''
foreach ($m in $meta) {
    $lines += ("{0}  [{1}]  {2}" -f $m.Label, $m.State, $m.Uri)
    if ($m.State -eq 'tested') { $lines += ("  {0} Mbps  latency {1} ms  {2}/{3}" -f $m.Mbps, $m.Latency, $m.Country, $m.City) }
    $lines += ''
}
$lines += 'The eSIM polices downlink to roughly 460 Kbps regardless of server.'
$lines += 'On the phone, ping-test the subscription nodes and use the lowest ms.'
Set-Content -LiteralPath (Join-Path $desk 'result.txt') -Value $lines -Encoding utf8
Set-Content -LiteralPath (Join-Path $base 'latest.txt') -Value $lines -Encoding utf8

Write-Host ''
foreach ($m in @($meta | Where-Object { $_.State -eq 'tested' } | Select-Object -First $TopN)) {
    Write-Host ("  {0}  {1} Mbps  {2} ms  {3}/{4}" -f $m.Label, $m.Mbps, $m.Latency, $m.Country, $m.City) -ForegroundColor Cyan
}
Write-Host ("  subscription: {0} node(s) -> {1}" -f $subUris.Count, (Join-Path $desk 'sub.txt')) -ForegroundColor Green
Write-Host ''
