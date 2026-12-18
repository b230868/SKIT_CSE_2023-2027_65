<#
.SYNOPSIS
Runs all reproducible IEEE paper benchmarks across Flutter/Hive and Backend APIs.
#>
$ErrorActionPreference = 'Stop'

Write-Host '=== 1. Flutter Offline Sync, Cache Isolation & Delta Merge Benchmarks ==='
flutter test test/benchmarks/ieee_benchmarks_test.dart --reporter expanded

Write-Host ''
Write-Host '=== 2. Node.js/Express Backend Security & Lifecycle Tests ==='
cmd /c npm --prefix backend test

Write-Host ''
Write-Host '=== 3. Backend TypeScript Typecheck & Migration Hygiene Check ==='
cmd /c npm --prefix backend run typecheck
powershell -ExecutionPolicy Bypass -File scripts\check_migrations.ps1
