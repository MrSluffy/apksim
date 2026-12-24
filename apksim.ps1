<#
.SYNOPSIS
  apksim on Windows: runs the Linux image in Docker Desktop (WSL2 backend), headless.

.DESCRIPTION
  .\apksim.ps1 app.apk [apksim options]            run an APK headless (e.g. --exit-after-first-frame --shot out.png)
  .\apksim.ps1 serve [-Apps DIR|FILE] [-Port N]    interactive session in your browser (apksim serve)
  .\apksim.ps1 instrument app.apk test.apk [opts]  run an androidTest suite (scripts/instrument.py), JUnit XML via --xml
  .\apksim.ps1 control APK [-Port N]               run an APK with the control channel published on 127.0.0.1
  .\apksim.ps1 pull                                pull the image
  .\apksim.ps1 shell                               shell in the image

  Environment: APKSIM_IMAGE (default ghcr.io/aglose/apksim:latest; pin a release for CI),
               APKSIM_CACHE_VOLUME (default apksim-cache: translated classes and app data survive between runs).
  Paths: files under the current folder are used in place; others have their folder mounted read-write.
  No native window on Windows: use `serve` for an interactive view.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
  [int]$Port = 0,
  [string]$Apps,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$Rest
)

$ErrorActionPreference = 'Stop'
$Image = if ($env:APKSIM_IMAGE) { $env:APKSIM_IMAGE } else { 'ghcr.io/aglose/apksim:latest' }
$CacheVolume = if ($env:APKSIM_CACHE_VOLUME) { $env:APKSIM_CACHE_VOLUME } else { 'apksim-cache' }
$CacheMount = '/opt/apksim/work/cache'

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  throw 'docker not found. Install Docker Desktop (WSL2 backend) and start it.'
}
# docker writes warnings to stderr, which 'Stop' would turn into an error: check the exit code only.
$ErrorActionPreference = 'Continue'
& docker info *> $null
if ($LASTEXITCODE -ne 0) { throw 'The Docker engine is not running. Start Docker Desktop.' }

$Rest = @($Rest)
$Cmd = if ($Rest.Count -gt 0) { $Rest[0] } else { '' }

# Mounts added for arguments that name existing paths outside the current folder.
$script:Mounts = New-Object System.Collections.Generic.List[string]
$script:MountIndex = 0
$Cwd = (Get-Location).ProviderPath.TrimEnd('\')

function Convert-ToContainerPath([string]$arg) {
  # Only existing paths are translated; options, numbers and not-yet-created outputs pass through unchanged.
  if ($arg -match '^-' -or -not (Test-Path -LiteralPath $arg)) { return $arg }
  $full = (Resolve-Path -LiteralPath $arg).ProviderPath.TrimEnd('\')
  if ($full -eq $Cwd) { return '/work' }
  if ($full.StartsWith($Cwd + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
    return '/work/' + $full.Substring($Cwd.Length + 1).Replace('\', '/')
  }
  $item = Get-Item -LiteralPath $full
  $dir = if ($item.PSIsContainer) { $full } else { Split-Path -Parent $full }
  $script:MountIndex++
  $mount = "/mnt/$($script:MountIndex)"
  $script:Mounts.Add("${dir}:${mount}")
  if ($item.PSIsContainer) { return $mount }
  return "$mount/$($item.Name)"
}

function Invoke-Docker([string[]]$DockerArgs) {
  & docker @DockerArgs
  exit $LASTEXITCODE
}

function New-RunArgs([string[]]$Extra, [string[]]$AppArgs, [string]$Entrypoint) {
  $a = @('run', '--rm', '--init', '-v', "${Cwd}:/work", '-v', "${CacheVolume}:${CacheMount}")
  foreach ($m in $script:Mounts) { $a += @('-v', $m) }
  $a += $Extra
  if ($Entrypoint) { $a += @('--entrypoint', $Entrypoint) }
  $a += $Image
  $a += $AppArgs
  return $a
}

switch ($Cmd) {
  '' {
    Get-Help $PSCommandPath -Full | Out-String | Write-Host
    exit 0
  }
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
    $extra = @('-p', "127.0.0.1:${Port}:${Port}", '-v', "${state}:/state:ro")
    $serveArgs = @('serve', '--bind', '0.0.0.0', '--port', "$Port", '--token', '/state/serve-token')
    if ($Apps) { $serveArgs += @('--apps', (Convert-ToContainerPath $Apps)) }
    $serveArgs += @($Rest | Select-Object -Skip 1 | ForEach-Object { Convert-ToContainerPath $_ })
    Write-Host "apksim serve: http://127.0.0.1:$Port/?token=$token"
    Start-Job -ScriptBlock { param($u) Start-Sleep 6; Start-Process $u } -ArgumentList "http://127.0.0.1:$Port/?token=$token" | Out-Null
    Invoke-Docker (New-RunArgs $extra $serveArgs $null)
  }

  'instrument' {
    $conv = @($Rest | Select-Object -Skip 1 | ForEach-Object { Convert-ToContainerPath $_ })
    Invoke-Docker (New-RunArgs @() $conv 'instrument.py')
  }

  'control' {
    if ($Port -eq 0) { $Port = 7400 }
    $conv = @($Rest | Select-Object -Skip 1 | ForEach-Object { Convert-ToContainerPath $_ })
    $extra = @('-p', "127.0.0.1:${Port}:${Port}")
    Invoke-Docker (New-RunArgs $extra (@('--control', "$Port", '--control-bind', '0.0.0.0') + $conv) $null)
  }

  default {
    $conv = @($Rest | ForEach-Object { Convert-ToContainerPath $_ })
    Invoke-Docker (New-RunArgs @() $conv $null)
  }
}
