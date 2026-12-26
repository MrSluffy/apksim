<#
.SYNOPSIS
  Checks apksim.ps1's argument handling against a stand-in for docker (no Docker needed).

.DESCRIPTION
  The stand-in answers `info` and writes every other call's arguments, one per line, to a log. Each case runs
  apksim.ps1 in a temporary folder and compares the arguments it would have given docker: -e, -v and -- reach apksim
  unchanged, outputs that do not exist yet are translated with their parent folder created, folders outside the current
  one are mounted read-only. Each case can fail: a wrong expectation makes the script exit 1.
  Run: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows-check.ps1   (or pwsh -File ...)
#>
$ErrorActionPreference = 'Stop'
$Script = (Resolve-Path (Join-Path $PSScriptRoot '..\apksim.ps1')).ProviderPath
$Work = Join-Path ([IO.Path]::GetTempPath()) ("apksim-windows-check-" + [guid]::NewGuid().ToString('N'))
$Outside = Join-Path $Work 'outside'
$Cwd = Join-Path $Work 'cwd'
New-Item -ItemType Directory -Force -Path $Outside, $Cwd | Out-Null
$Cwd = (Resolve-Path $Cwd).ProviderPath
$Outside = (Resolve-Path $Outside).ProviderPath

$Stub = Join-Path $Work 'docker-stub.ps1'
$Log = Join-Path $Work 'docker.log'
Set-Content -LiteralPath $Stub -Value @'
if ($args.Count -gt 0 -and $args[0] -eq 'info') { exit 0 }
[IO.File]::WriteAllLines($env:APKSIM_STUB_LOG, [string[]]$args)
exit 0
'@
$env:APKSIM_DOCKER = $Stub
$env:APKSIM_STUB_LOG = $Log
$env:APKSIM_NO_BROWSER = '1'
$env:APKSIM_IMAGE = 'img:test'
$env:APKSIM_CACHE_VOLUME = 'vol'
$env:LOCALAPPDATA = Join-Path $Work 'localappdata'
$HostExe = (Get-Process -Id $PID).Path
# Each case runs in a child process: a call from this script with an array would not be parsed as a command line, and
# that is where PowerShell takes -e, -v and -- for its own parameters.
function Invoke-Script([string[]]$a) {
  $ErrorActionPreference = 'Continue'   # a child's stderr is output here, not an error
  $out = & $HostExe -NoProfile -ExecutionPolicy Bypass -File $Script @a 2>&1 | Out-String
  return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out }
}

Set-Content -LiteralPath (Join-Path $Cwd 'app.apk') -Value 'x'
Set-Content -LiteralPath (Join-Path $Cwd 'test.apk') -Value 'x'
Set-Content -LiteralPath (Join-Path $Outside 'other.apk') -Value 'x'

$fails = 0
function Invoke-Case([string]$name, [string[]]$scriptArgs, [string[]]$expectTail, [scriptblock]$extra = $null) {
  if (Test-Path $Log) { Remove-Item $Log }
  Push-Location $Cwd
  $r = Invoke-Script $scriptArgs
  Pop-Location
  if ($r.Code -ne 0) { Write-Host "FAIL $name : exit $($r.Code)
  $($r.Output.Trim())"; $script:fails++; return }
  if (-not (Test-Path $Log)) { Write-Host "FAIL $name : docker was not called"; $script:fails++; return }
  $got = @(Get-Content -LiteralPath $Log)
  $tail = @($got | Select-Object -Last $expectTail.Count)
  if (($tail -join "`n") -ne ($expectTail -join "`n")) {
    Write-Host "FAIL $name`n  expected tail: $($expectTail -join ' | ')`n  got:           $($got -join ' | ')"
    $script:fails++
    return
  }
  if ($extra -and -not (& $extra $got)) { Write-Host "FAIL $name : extra check`n  got: $($got -join ' | ')"; $script:fails++; return }
  Write-Host "ok   $name"
}

# 1. -e, -v and -- are not taken by PowerShell
Invoke-Case 'instrument keeps -e' @('instrument', 'app.apk', 'test.apk', '-e', 'class', 'a.B#m') `
  @('img:test', 'app.apk'.Insert(0, '/work/'), '/work/test.apk', '-e', 'class', 'a.B#m')
Invoke-Case 'keeps -v and -d' @('app.apk', '-v', '-d') @('img:test', '/work/app.apk', '-v', '-d')
Invoke-Case 'keeps --' @('instrument', 'app.apk', 'test.apk', '--', '--device', 'tablet') `
  @('img:test', '/work/app.apk', '/work/test.apk', '--', '--device', 'tablet')

# 2. outputs that do not exist yet
Invoke-Case '--shot out\app.png' @('--headless', '--shot', 'out\app.png', 'app.apk') `
  @('img:test', '--headless', '--shot', '/work/out/app.png', '/work/app.apk') { param($g) Test-Path (Join-Path $Cwd 'out') }
Invoke-Case '--xml deep\dir\junit.xml' @('instrument', 'app.apk', 'test.apk', '--xml', 'deep\dir\junit.xml') `
  @('img:test', '/work/app.apk', '/work/test.apk', '--xml', '/work/deep/dir/junit.xml') { param($g) Test-Path (Join-Path $Cwd 'deep\dir') }
Invoke-Case '--shot=out2\a.png is split in two' @('--shot=out2\a.png', 'app.apk') `
  @('img:test', '--shot', '/work/out2/a.png', '/work/app.apk') { param($g) Test-Path (Join-Path $Cwd 'out2') }
Invoke-Case 'absolute output under cwd' @('--shot', (Join-Path $Cwd 'abs\a.png'), 'app.apk') `
  @('img:test', '--shot', '/work/abs/a.png', '/work/app.apk')

# 3. a folder outside the current one is mounted read-only, and an output outside is refused
$mount = "${Outside}:/mnt/1:ro"
Invoke-Case 'outside APK mounted :ro' @((Join-Path $Outside 'other.apk')) @('img:test', '/mnt/1/other.apk') `
  { param($g) ($g -contains $mount) -and -not ($g -contains "${Outside}:/mnt/1") }
if (Test-Path $Log) { Remove-Item $Log }
Push-Location $Cwd
$r = Invoke-Script @('--shot', (Join-Path $Outside 'x.png'), 'app.apk')
Pop-Location
$refused = ($r.Code -ne 0) -and ($r.Output -like '*outside the current folder*')
if ($refused -and -not (Test-Path $Log)) { Write-Host 'ok   output outside the current folder is refused' } else { Write-Host 'FAIL output outside the current folder is refused'; $fails++ }

# the current folder is the only read-write mount
Invoke-Case 'cwd is the only rw mount' @('app.apk') @('img:test', '/work/app.apk') {
  param($g) $v = for ($i = 0; $i -lt $g.Count; $i++) { if ($g[$i] -eq '-v') { $g[$i + 1] } }
  @($v | Where-Object { $_ -notmatch ':ro$' }).Count -eq 2 }

# -Port and -Apps are read here, and only here
Invoke-Case 'control -Port' @('control', 'app.apk', '-Port', '7411') `
  @('img:test', '--control', '7411', '--control-bind', '0.0.0.0', '/work/app.apk') { param($g) $g -contains '127.0.0.1:7411:7411' }
Invoke-Case 'serve -Apps -Port, token read-only' @('serve', '-Apps', (Join-Path $Outside 'other.apk'), '-Port', '8099') `
  @('img:test', 'serve', '--bind', '0.0.0.0', '--port', '8099', '--token', '/state/serve-token', '--apps', '/mnt/1/other.apk') `
  { param($g) ($g -contains '127.0.0.1:8099:8099') -and ($g | Where-Object { $_ -match ':/state:ro$' }) }

Remove-Item -Recurse -Force $Work
if ($fails) { Write-Host "$fails failed"; exit 1 }
Write-Host 'all passed'
