# Walks the real desktop app from the inside (app/integration_test/desktop_real.dart) in a throwaway
# profile: tooling/desktop/run-real.ps1 [-Out <folder>] [-Exe <path to a built app>] [-Build]
# Nothing is sent through the operating system: no clicks, no keys, no UI Automation. The profile
# (USERPROFILE, APPDATA, LOCALAPPDATA) is new, the PATH is yours, so installed agents are found and
# signed in nowhere. Gateways listen on 127.0.0.1 only, so the firewall is never asked.
# With -Exe the entry is a release folder (build-desktop.ps1 -Entry integration_test/desktop_real.dart, unzipped);
# -WithoutNodeOnPath takes node off the PATH so that only the one in the folder can start the host.
param(
  [string]$Out = (Join-Path $PSScriptRoot '../../dist/real'),
  [string]$Exe,
  [switch]$Build,
  [switch]$WithoutNodeOnPath,
  [string]$Flutter = $(if ($env:FLUTTER_BIN) { $env:FLUTTER_BIN } else { 'flutter' })
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$app = Join-Path $repo 'app'
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

if (-not $Exe) {
  if ($Build -or -not (Test-Path (Join-Path $app 'build/windows/x64/runner/Debug/dsh_go.exe'))) {
    Push-Location $app
    try {
      & $Flutter pub get
      & (Join-Path $PSScriptRoot 'link-plugins.ps1') -App $app
      & $Flutter build windows --debug --no-pub -t integration_test/desktop_real.dart
      if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }
    } finally { Pop-Location }
  }
  $Exe = Join-Path $app 'build/windows/x64/runner/Debug/dsh_go.exe'
}

$nodeExe = (Get-Command node).Source
if ($WithoutNodeOnPath) {
  # Proves the Node that ships with the app is the one that starts the host.
  $env:PATH = ($env:PATH -split ';' | Where-Object { $_ -and -not (Test-Path (Join-Path $_ 'node.exe')) }) -join ';'
}
$profileDir = (& $nodeExe -e "console.log(require('fs').mkdtempSync(require('path').join(require('os').tmpdir(), 'dsh-real-')))").Trim()
$env:DSH_REAL_OUT = $Out
$env:DSH_REAL_REPO = $repo
$env:DSH_REAL_SPARE = Join-Path $profileDir 'spare'
$env:USERPROFILE = Join-Path $profileDir 'home'
$env:HOME = $env:USERPROFILE
$env:APPDATA = Join-Path $env:USERPROFILE 'AppData/Roaming'
$env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData/Local'
$env:DSH_GO_GATEWAY_HOST = '127.0.0.1'
foreach ($dir in $env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $env:DSH_REAL_SPARE) { New-Item -ItemType Directory -Force $dir | Out-Null }
try {
  $process = Start-Process -FilePath $Exe -WorkingDirectory (Split-Path $Exe) -PassThru -RedirectStandardError (Join-Path $Out 'app-stderr.txt') -RedirectStandardOutput (Join-Path $Out 'app-stdout.txt')
  if (-not $process.WaitForExit(600000)) { $process.Kill(); 'timed out' }
  "exit $($process.ExitCode); report: $(Join-Path $Out 'real.json')"
} finally {
  # What the host and the DSH it started said, for the report; then the DSH it started goes (a host leaves it running).
  $agents = Join-Path $env:USERPROFILE '.dsh-go/agents'
  foreach ($log in 'logs/agent-host.log', 'dsh/web.log') {
    $from = Join-Path $agents $log
    if (Test-Path $from) { Copy-Item $from (Join-Path $Out ('host-' + ($log -replace '/', '-'))) -Force }
  }
  $pidFile = Join-Path $agents 'dsh/web.pid'
  if (Test-Path $pidFile) { Stop-Process -Id ([int](Get-Content $pidFile -Raw)) -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 3
  # Junctions inside would make Remove-Item walk out of the folder; Node's rmSync does not.
  & $nodeExe -e "require('fs').rmSync(process.argv[1], { recursive: true, force: true, maxRetries: 10, retryDelay: 300 })" $profileDir
}
