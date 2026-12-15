# Flutter links each Windows plugin into windows/flutter/ephemeral/.plugin_symlinks with symbolic
# links, which need Developer Mode or an elevated shell. Directory junctions do the same job
# for the CMake build without either, so create the missing ones here (after `flutter pub get`).
param([string]$App = (Join-Path $PSScriptRoot '../../app'))
$App = (Resolve-Path $App).Path
$list = Get-Content (Join-Path $App '.flutter-plugins-dependencies') -Raw | ConvertFrom-Json
$dir = Join-Path $App 'windows/flutter/ephemeral/.plugin_symlinks'
New-Item -ItemType Directory -Force $dir | Out-Null
foreach ($plugin in $list.plugins.windows) {
  $link = Join-Path $dir $plugin.name
  if (Test-Path $link) { continue }
  New-Item -ItemType Junction -Path $link -Target ($plugin.path.TrimEnd('\', '/')) | Out-Null
  "linked $($plugin.name)"
}
