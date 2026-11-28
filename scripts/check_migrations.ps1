# Checks the file names in supabase/migrations.
# The Supabase CLI only applies files named  <digits>_<name>.sql  (ideally 14 digits:
# YYYYMMDDHHMMSS). Other files are skipped, so their SQL never reaches production.
param([string]$Dir = 'supabase/migrations')

$bad = $false
$seen = @{}

Get-ChildItem -Path $Dir -File | ForEach-Object {
  $name = $_.Name
  if ($name -match '^(\d+)_[A-Za-z0-9_]+\.sql$') {
    $ver = $Matches[1]
    if ($ver.Length -ne 14) {
      Write-Host "WARNING $name (timestamp has $($ver.Length) digits, expected 14)"
    }
    if ($seen.ContainsKey($ver)) {
      Write-Host "ERROR   duplicate version $ver in $name and $($seen[$ver])"
      $bad = $true
    } else {
      $seen[$ver] = $name
    }
  } else {
    Write-Host "ERROR   $name (no numeric timestamp prefix: the Supabase CLI skips this file)"
    $bad = $true
  }
}

if ($bad) {
  Write-Host 'Migration check FAILED.'
  exit 1
}
Write-Host 'Migration check passed.'
