$ErrorActionPreference = 'Stop'
$puroRoot = if ($env:PURO_ROOT) { $env:PURO_ROOT } else { Join-Path $env:USERPROFILE '.puro' }
$flutterRoot = if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { Join-Path $puroRoot 'envs\inventoryos\flutter' }
$pubCache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $puroRoot 'shared\pub_cache' }
$dartExe = Join-Path $flutterRoot 'bin\cache\dart-sdk\bin\dart.exe'
$pkgConfig = Join-Path $flutterRoot 'packages\flutter_tools\.dart_tool\package_config.json'
$snapshotDir = Join-Path $puroRoot 'shared\flutter_tools'
$snapshot = Get-ChildItem -Path $snapshotDir -Filter 'flutter_tools.snapshot' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName

if (-not (Test-Path $dartExe)) {
  throw "Dart SDK binary not found at $dartExe"
}

$env:FLUTTER_ROOT = $flutterRoot
$env:PUB_CACHE = $pubCache

if ($snapshot -and (Test-Path $snapshot)) {
  & $dartExe "--packages=$pkgConfig" $snapshot @args
} else {
  $toolScript = Join-Path $flutterRoot 'packages\flutter_tools\bin\flutter_tools.dart'
  & $dartExe run "--packages=$pkgConfig" $toolScript @args
}
$code = $LASTEXITCODE

# Sync Windows plugin junctions via PowerShell if present (cmd mklink is blocked by CFA in Documents).
if ($code -eq 0 -and $args.Count -gt 0 -and ($args[0] -eq 'pub' -or $args[0] -eq 'build')) {
  $depsFile = Join-Path (Get-Location) '.flutter-plugins-dependencies'
  if (Test-Path $depsFile) {
    $deps = Get-Content $depsFile -Raw | ConvertFrom-Json
    $symDir = Join-Path (Get-Location) 'windows\flutter\ephemeral\.plugin_symlinks'
    if ($deps.plugins.windows -and $deps.plugins.windows.Count -gt 0) {
      New-Item -ItemType Directory -Force -Path $symDir | Out-Null
      foreach ($p in $deps.plugins.windows) {
        $linkPath = Join-Path $symDir $p.name
        if (-not (Test-Path $linkPath)) {
          New-Item -ItemType Junction -Path $linkPath -Target $p.path | Out-Null
        }
      }
    }
  }
}

exit $code