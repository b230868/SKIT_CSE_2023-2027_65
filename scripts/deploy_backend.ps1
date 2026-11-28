# Deploys the Supabase migrations to a project (dev, staging or production).
#
# Before the first run:
#   1. Install the Supabase CLI and run:  supabase login
#   2. Set these in your terminal (never commit them):
#        $env:SUPABASE_PROJECT_REF = "<project ref>"
#        $env:SUPABASE_DB_PASSWORD = "<database password>"
#
# Usage:
#   ./scripts/deploy_backend.ps1 -DryRun     # show what would be applied
#   ./scripts/deploy_backend.ps1             # asks for confirmation, then applies
param(
  [string]$ProjectRef = $env:SUPABASE_PROJECT_REF,
  [switch]$DryRun,
  [switch]$Yes
)

$ErrorActionPreference = 'Stop'

function Run-Step([string]$Label, [scriptblock]$Command) {
  Write-Host "==> $Label"
  & $Command
  if ($LASTEXITCODE -ne 0) { throw "Step failed: $Label" }
}

if (-not (Get-Command supabase -ErrorAction SilentlyContinue)) {
  throw 'Supabase CLI not found. Install it from https://supabase.com/docs/guides/cli'
}
if (-not $ProjectRef) {
  throw 'Set $env:SUPABASE_PROJECT_REF or pass -ProjectRef <ref>.'
}

Run-Step 'Check migration file names' { & "$PSScriptRoot/check_migrations.ps1" }
Run-Step "Link project $ProjectRef"   { supabase link --project-ref $ProjectRef }
Run-Step 'Dry run'                    { supabase db push --dry-run }

if ($DryRun) {
  Write-Host 'Dry run only: nothing was applied.'
  return
}

if (-not $Yes) {
  $answer = Read-Host "Apply the migrations listed above to project $ProjectRef? (type yes)"
  if ($answer -ne 'yes') {
    Write-Host 'Cancelled.'
    return
  }
}

Run-Step 'Apply migrations' { supabase db push }
Write-Host 'Done. Now run supabase/verification/s5_data_flow_verification.sql in the SQL Editor.'
