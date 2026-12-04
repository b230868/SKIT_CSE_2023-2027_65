# Checks the project's .env file before a build. Run from the project root:
#   powershell -ExecutionPolicy Bypass -File scripts\check_env.ps1
$root = Split-Path $PSScriptRoot -Parent
$envFile = Join-Path $root '.env'
$script:failed = $false
function Fail($m) { Write-Host "FAIL: $m" -ForegroundColor Red; $script:failed = $true }
function Pass($m) { Write-Host "PASS: $m" -ForegroundColor Green }

if (-not (Test-Path $envFile)) {
    Fail '.env not found. Copy .env.example to .env and fill in the values.'
    exit 1
}

$lines = Get-Content $envFile | Where-Object { $_ -match '^\s*[^#\s][^=]*=' }
foreach ($line in $lines) {
    $parts = $line -split '=', 2
    $name = $parts[0].Trim()
    $value = $parts[1].Trim().Trim('"').Trim("'")

    if ($name -match 'SERVICE_ROLE|SECRET') { Fail "$name looks like a secret key. Never put it in the app." }
    if ($value -match '^sb_secret_') { Fail "$name holds a secret key (sb_secret_...). Use the public key only." }
    if ($value -match '^sb_publishable_') { Pass "$name is a publishable key" }

    if ($value -match '^eyJ[\w-]+\.([\w-]+)\.[\w-]+$') {
        $payload = $Matches[1].Replace('-', '+').Replace('_', '/')
        switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
        try {
            $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
            if ($json.role -eq 'service_role') { Fail "$name contains a service_role key. Use the anon (public) key." }
            else { Pass "$name is a public key (role: $($json.role))" }
        } catch {
            Write-Host "WARN: could not decode $name" -ForegroundColor Yellow
        }
    }
    if ($name -match 'URL' -and $value -match '^http://' -and $value -notmatch 'localhost|127\.0\.0\.1') {
        Fail "$name does not use HTTPS."
    }
    if ($value -match 'YOUR-|your-|<.*>') { Fail "$name still contains a placeholder value." }
}

Push-Location $root
git check-ignore -q .env
if ($LASTEXITCODE -eq 0) { Pass '.env is ignored by Git' } else { Fail '.env is NOT ignored by Git. Add it to .gitignore.' }
Pop-Location

if ($script:failed) { Write-Host 'Environment check FAILED.' -ForegroundColor Red; exit 1 }
Write-Host 'All environment checks passed.' -ForegroundColor Green
