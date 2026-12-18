<#
.SYNOPSIS
Non-destructive live RLS & privilege-boundary verification for Prashikshan.
Tests read-only role isolation, admin RPC denial for non-admins, T&P RPC denial,
and industry cross-company isolation against the configured Supabase instance.
#>
param(
  [string]$StudentEmail = $env:TEST_STUDENT_EMAIL,
  [string]$StudentPassword = $env:TEST_STUDENT_PASSWORD,
  [string]$FacultyEmail = $env:TEST_FACULTY_EMAIL,
  [string]$FacultyPassword = $env:TEST_FACULTY_PASSWORD,
  [string]$IndustryEmail = $env:TEST_INDUSTRY_EMAIL,
  [string]$IndustryPassword = $env:TEST_INDUSTRY_PASSWORD
)

if (-not (Test-Path '.env')) {
  Write-Error '.env file not found at repository root.'
  exit 1
}

$envMap = @{}
Get-Content '.env' | ForEach-Object {
  if ($_ -match '^([A-Za-z0-9_]+)=(.*)$') {
    $envMap[$matches[1]] = $matches[2].Trim().Trim('"').Trim("'")
  }
}

$url = $envMap['SUPABASE_URL']
$key = if ($envMap['SUPABASE_PUBLISHABLE_KEY']) { $envMap['SUPABASE_PUBLISHABLE_KEY'] } else { $envMap['SUPABASE_ANON_KEY'] }

if (-not $url -or -not $key) {
  Write-Error 'Missing SUPABASE_URL or SUPABASE_PUBLISHABLE_KEY in .env.'
  exit 1
}

function Invoke-Login($email, $password) {
  $body = @{ email = $email; password = $password } | ConvertTo-Json
  return Invoke-RestMethod -Method Post -Uri "$url/auth/v1/token?grant_type=password" `
    -Headers @{ apikey = $key; 'Content-Type' = 'application/json' } -Body $body
}

$failures = 0

if ($StudentEmail -and $StudentPassword) {
  $auth = Invoke-Login $StudentEmail $StudentPassword
  $uid = $auth.user.id
  $hdr = @{ apikey = $key; Authorization = "Bearer $($auth.access_token)"; 'Content-Type' = 'application/json' }

  try {
    Invoke-RestMethod -Method Post -Uri "$url/rest/v1/rpc/admin_assign_user_role" -Headers $hdr `
      -Body (@{ target_user_id = $uid; new_role = 'admin' } | ConvertTo-Json) | Out-Null
    Write-Output '[FAIL] Student was able to invoke admin_assign_user_role!'
    $failures++
  } catch {
    Write-Output '[PASS] Privilege escalation via admin_assign_user_role blocked for Student.'
  }

  try {
    Invoke-RestMethod -Method Post -Uri "$url/rest/v1/rpc/get_tp_dashboard_summary" -Headers $hdr -Body '{}' | Out-Null
    Write-Output '[FAIL] Student was able to invoke get_tp_dashboard_summary!'
    $failures++
  } catch {
    Write-Output '[PASS] T&P summary RPC blocked for Student.'
  }
}

if ($FacultyEmail -and $FacultyPassword) {
  $auth = Invoke-Login $FacultyEmail $FacultyPassword
  $hdr = @{ apikey = $key; Authorization = "Bearer $($auth.access_token)"; 'Content-Type' = 'application/json' }
  try {
    Invoke-RestMethod -Method Post -Uri "$url/rest/v1/rpc/get_tp_dashboard_summary" -Headers $hdr -Body '{}' | Out-Null
    Write-Output '[FAIL] Faculty mentor accessed T&P-only summary RPC!'
    $failures++
  } catch {
    Write-Output '[PASS] T&P summary RPC blocked for Faculty Mentor.'
  }
}

if ($IndustryEmail -and $IndustryPassword) {
  $auth = Invoke-Login $IndustryEmail $IndustryPassword
  $uid = $auth.user.id
  $hdr = @{ apikey = $key; Authorization = "Bearer $($auth.access_token)"; Accept = 'application/json' }
  $mappings = Invoke-RestMethod -Method Get -Uri "$url/rest/v1/industry_users?user_id=eq.$uid&select=industry_id" -Headers $hdr
  $internships = Invoke-RestMethod -Method Get -Uri "$url/rest/v1/internships?select=id,industry_id,company_name" -Headers $hdr
  $allowedIds = @($mappings | ForEach-Object { $_.industry_id })
  $unscoped = @($internships | Where-Object { $allowedIds -notcontains $_.industry_id })
  if ($unscoped.Count -gt 0) {
    Write-Output "[WARN] Industry user sees $($unscoped.Count) out-of-scope internship(s). Run supabase/migrations/20270226000000_live_schema_and_security_sync.sql in Supabase SQL Editor."
    $failures++
  } else {
    Write-Output "[PASS] Industry company isolation enforced ($($internships.Count) scoped record(s))."
  }
}

if ($failures -gt 0) {
  Write-Output "RLS verification finished with $failures warning/failure(s)."
  exit 1
}
Write-Output 'RLS verification passed.'
