# Release build of the web app. Run from the project root:
#   powershell -ExecutionPolicy Bypass -File scripts\build_web.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\build_web.ps1 -BaseHref /prashikshan/
param([string]$BaseHref = '/')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

function Step($n, $text) { Write-Host "[$n/5] $text" -ForegroundColor Cyan }
function Check($what) { if ($LASTEXITCODE -ne 0) { Write-Host "FAILED: $what" -ForegroundColor Red; exit 1 } }

Step 1 'Checking environment file'
& "$PSScriptRoot\check_env.ps1"; Check 'environment check'
Step 2 'flutter pub get'
flutter pub get; Check 'flutter pub get'
Step 3 'flutter analyze'
flutter analyze; Check 'flutter analyze'
Step 4 'flutter test'
flutter test; Check 'flutter test'
Step 5 "flutter build web (base href $BaseHref)"
flutter build web --release --base-href $BaseHref; Check 'flutter build web'

Write-Host 'Build ready in build\web' -ForegroundColor Green
