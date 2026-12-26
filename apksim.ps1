<#
.SYNOPSIS
  apksim on Windows: runs the Linux image in Docker Desktop (WSL2 backend), headless.

.DESCRIPTION
  .\apksim.ps1 [apksim options] app.apk            run an APK headless (e.g. --exit-after-first-frame --shot out\app.png)
  .\apksim.ps1 serve [-Apps DIR|FILE] [-Port N]    interactive session in your browser (apksim serve)
  .\apksim.ps1 instrument app.apk test.apk [opts]  run an androidTest suite (scripts/instrument.py), JUnit XML via --xml
  .\apksim.ps1 control APK [-Port N]               run an APK with the control channel published on 127.0.0.1
  .\apksim.ps1 pull                                pull the image
  .\apksim.ps1 shell                               shell in the image

  Only -Port and -Apps are read here. Every other argument, including -e, -v and --, goes to apksim unchanged (this
  script has no param block, so PowerShell's own common parameters do not match them).

  Environment: APKSIM_IMAGE (default ghcr.io/aglose/apksim:latest; pin a release for CI),
               APKSIM_CACHE_VOLUME (default apksim-cache: translated classes and app data survive between runs),
               APKSIM_DOCKER (default docker; another client, or a stand-in in scripts/windows-check.ps1).
  Paths: the current folder is mounted read-write at /work, so the app can write there. An existing file or folder
  elsewhere has its folder mounted read-only. The values of --shot and --xml must be under the current folder (their
  parent folder is created).
  No native window on Windows: use `serve` for an interactive view.
#>

$ErrorActionPreference = 'Stop'
$Docker = if ($env:APKSIM_DOCKER) { $env:APKSIM_DOCKER } else { 'docker' }
$Image = if ($env:APKSIM_IMAGE) { $env:APKSIM_IMAGE } else { 'ghcr.io/aglose/apksim:latest' }
$CacheVolume = if ($env:APKSIM_CACHE_VOLUME) { $env:APKSIM_CACHE_VOLUME } else { 'apksim-cache' }
$CacheMount = '/opt/apksim/work/cache'
# Options whose value is a file the app writes: translated whether or not it exists yet, and under the current folder.
$OutputOptions = @('--shot', '--xml')

# -Port and -Apps are the only arguments read here; everything else is kept as it came.
$Port = 0
$Apps = $null
$Rest = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $args.Count; $i++) {
  $a = [string]$args[$i]
  if ($a -ieq '-Port' -and $i + 1 -lt $args.Count) { $Port = [int]$args[++$i] }
  elseif ($a -ieq '-Apps' -and $i + 1 -lt $args.Count) { $Apps = [string]$args[++$i] }
  else { $Rest.Add($a) }
}
$Cmd = if ($Rest.Count -gt 0) { $Rest[0] } else { '' }

if ($Cmd -eq '') {
  Get-Help $PSCommandPath -Full | Out-String | Write-Host
  exit 0
}

if (-not (Get-Command $Docker -ErrorAction SilentlyContinue)) {
  throw 'docker not found. Install Docker Desktop (WSL2 backend) and start it.'
}
# docker writes warnings to stderr, which 'Stop' would turn into an error: check the exit code only.
$ErrorActionPreference = 'Continue'
& $Docker info *> $null
if ($LASTEXITCODE -ne 0) { throw 'The Docker engine is not running. Start Docker Desktop.' }
$ErrorActionPreference = 'Stop'

$Cwd = [IO.Path]::GetFullPath((Get-Location).ProviderPath).TrimEnd('\')
# Mounts for existing paths outside the current folder: folder on the host -> /mnt/N, read-only.
$script:Mounts = [ordered]@{}

function Test-Under([string]$full) {
  return $full -eq $Cwd -or $full.StartsWith($Cwd + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ContainerRelative([string]$full) {
  if ($full -eq $Cwd) { return '/work' }
  return '/work/' + $full.Substring($Cwd.Length + 1).Replace('\', '/')
}

function Get-FullPath([string]$p) {
  return [IO.Path]::GetFullPath([IO.Path]::Combine($Cwd, $p)).TrimEnd('\')
}

function Test-ExistingPath([string]$p) {
  try { return (Test-Path -LiteralPath $p) } catch { return $false }
}

function Convert-Output([string]$value) {
  $full = Get-FullPath $value
  if (-not (Test-Under $full)) {
    throw "Output '$value' is outside the current folder ($Cwd). Run from the folder it should be written to."
  }
  $parent = Split-Path -Parent $full
  if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  return Get-ContainerRelative $full
}

function Convert-Input([string]$value) {
  if (Test-ExistingPath $value) {
    $full = Get-FullPath (Resolve-Path -LiteralPath $value).ProviderPath
    if (Test-Under $full) { return Get-ContainerRelative $full }
    $item = Get-Item -LiteralPath $full
    $dir = if ($item.PSIsContainer) { $full } else { Split-Path -Parent $full }
    if (-not $script:Mounts.Contains($dir)) { $script:Mounts[$dir] = '/mnt/' + ($script:Mounts.Count + 1) }
    $mount = $script:Mounts[$dir]
    if ($item.PSIsContainer) { return $mount }
    return "$mount/$($item.Name)"
  }
  # Not there (yet): a Windows-style path under the current folder still needs its separators.
  if ($value -match '^[A-Za-z]:[\\/]' -or $value.Contains('\')) {
    $full = Get-FullPath $value
    if (Test-Under $full) { return Get-ContainerRelative $full }
  }
  return $value
}

# One argument: an output option's value is created and translated, an existing path is mounted, the rest is untouched.
function Convert-Arguments([string[]]$list) {
  $out = New-Object System.Collections.Generic.List[string]
  for ($i = 0; $i -lt $list.Count; $i++) {
    $a = $list[$i]
    if ($a.StartsWith('-')) {
      $eq = $a.IndexOf('=')
      if ($eq -gt 0 -and ($OutputOptions -contains $a.Substring(0, $eq))) {
        # The launcher takes --shot FILE only, not --shot=FILE: two arguments.
        $out.Add($a.Substring(0, $eq))
        $out.Add((Convert-Output $a.Substring($eq + 1)))
      } else {
        $out.Add($a)
      }
      if ($OutputOptions -contains $a -and $i + 1 -lt $list.Count) { $out.Add((Convert-Output $list[++$i])) }
      continue
    }
    $out.Add((Convert-Input $a))
  }
  return , $out.ToArray()
}

function Invoke-Docker([string[]]$DockerArgs) {
  & $Docker @DockerArgs
  exit $LASTEXITCODE
}

function New-RunArgs([string[]]$Extra, [string[]]$AppArgs, [string]$Entrypoint) {
  $a = @('run', '--rm', '--init', '-v', "${Cwd}:/work", '-v', "${CacheVolume}:${CacheMount}")
  foreach ($m in $script:Mounts.GetEnumerator()) { $a += @('-v', "$($m.Key):$($m.Value):ro") }
  $a += $Extra
  if ($Entrypoint) { $a += @('--entrypoint', $Entrypoint) }
  $a += $Image
  $a += $AppArgs
  return $a
}

$Tail = @($Rest | Select-Object -Skip 1)

switch ($Cmd) {
  'pull' { Invoke-Docker @('pull', $Image) }
  'shell' { Invoke-Docker (New-RunArgs @('-it') @() 'bash') }

  'serve' {
    if ($Port -eq 0) { $Port = 8080 }
    $state = Join-Path $env:LOCALAPPDATA 'apksim'
    New-Item -ItemType Directory -Force -Path $state | Out-Null
    $tokenFile = Join-Path $state 'serve-token'
    if (-not (Test-Path $tokenFile)) {
      $bytes = New-Object byte[] 24
      [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
      [IO.File]::WriteAllText($tokenFile, (($bytes | ForEach-Object { $_.ToString('x2') }) -join ''))
    }
    $token = (Get-Content -LiteralPath $tokenFile -TotalCount 1).Trim()
    $serveArgs = @('serve', '--bind', '0.0.0.0', '--port', "$Port", '--token', '/state/serve-token')
    if ($Apps) { $serveArgs += @('--apps', (Convert-Input $Apps)) }
    $serveArgs += Convert-Arguments $Tail
    $extra = @('-p', "127.0.0.1:${Port}:${Port}", '-v', "${state}:/state:ro")
    Write-Host "apksim serve: http://127.0.0.1:$Port/?token=$token"
    if (-not $env:APKSIM_NO_BROWSER) {
      Start-Job -ScriptBlock { param($u) Start-Sleep 6; Start-Process $u } -ArgumentList "http://127.0.0.1:$Port/?token=$token" | Out-Null
    }
    Invoke-Docker (New-RunArgs $extra $serveArgs $null)
  }

  'instrument' {
    $conv = Convert-Arguments $Tail
    Invoke-Docker (New-RunArgs @() $conv 'instrument.py')
  }

  'control' {
    if ($Port -eq 0) { $Port = 7400 }
    $conv = Convert-Arguments $Tail
    $extra = @('-p', "127.0.0.1:${Port}:${Port}")
    Invoke-Docker (New-RunArgs $extra (@('--control', "$Port", '--control-bind', '0.0.0.0') + $conv) $null)
  }

  default {
    $conv = Convert-Arguments @($Rest)
    Invoke-Docker (New-RunArgs @() $conv $null)
  }
}
