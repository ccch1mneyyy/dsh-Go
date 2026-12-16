# Builds the Windows desktop app and zips it: tooling/build-desktop.ps1 [-Out dist] [-Entry <dart file>]
# -Entry builds another entry point (app/integration_test/desktop_real.dart, for tooling/desktop/run-real.ps1 -Exe) and
# names the zip with -entry; the shipped zip is the build without it.
# The zip holds the release folder plus data/node/node.exe (Node 22 LTS, win-x64, the host's runtime).
# An installer comes later.
param(
  [string]$Out = (Join-Path $PSScriptRoot '../dist'),
  [string]$Entry = '',
  [string]$Flutter = $(if ($env:FLUTTER_BIN) { $env:FLUTTER_BIN } else { 'flutter' })
)
$ErrorActionPreference = 'Stop'

# nodejs.org/dist/v22.24.0/SHASUMS256.txt
$NodeVersion = '22.24.0'
$NodeZipSha256 = '4263b6f719b291ceec663d4416100e745429f3981e76eb97d362409e635e3366'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$app = Join-Path $repo 'app'
$release = Join-Path $app 'build/windows/x64/runner/Release'

Push-Location $app
try {
  # pub get ends non-zero when it cannot create symlinks; the junctions below stand in for them.
  & $Flutter pub get
  & (Join-Path $PSScriptRoot 'desktop/link-plugins.ps1') -App $app
  $entryArgs = if ($Entry) { @('-t', $Entry) } else { @() }
  & $Flutter build windows --release --no-pub @entryArgs
  if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }
} finally { Pop-Location }

$cache = Join-Path $repo 'tooling/.node-cache'
$zip = Join-Path $cache "node-v$NodeVersion-win-x64.zip"
New-Item -ItemType Directory -Force $cache | Out-Null
if (-not (Test-Path $zip)) {
  Invoke-WebRequest "https://nodejs.org/dist/v$NodeVersion/node-v$NodeVersion-win-x64.zip" -OutFile $zip
}
$actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
if ($actual -ne $NodeZipSha256) {
  Remove-Item $zip
  throw "Node zip hash $actual is not the pinned $NodeZipSha256"
}
$nodeDir = Join-Path $release 'data/node'
New-Item -ItemType Directory -Force $nodeDir | Out-Null
$tmp = Join-Path $cache 'extract'
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Expand-Archive $zip $tmp
Copy-Item (Join-Path $tmp "node-v$NodeVersion-win-x64/node.exe") (Join-Path $nodeDir 'node.exe') -Force
Remove-Item $tmp -Recurse -Force

$version = (Select-String -Path (Join-Path $app 'pubspec.yaml') -Pattern '^version:\s*([\d.]+)').Matches[0].Groups[1].Value
New-Item -ItemType Directory -Force $Out | Out-Null
$target = Join-Path (Resolve-Path $Out) "dsh-go-windows-x64-$version$(if ($Entry) { '-entry' }).zip"
Remove-Item $target -ErrorAction SilentlyContinue
Compress-Archive -Path (Join-Path $release '*') -DestinationPath $target
"built $target"
