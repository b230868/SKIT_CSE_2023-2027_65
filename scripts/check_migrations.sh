#!/usr/bin/env bash
# Checks the file names in supabase/migrations.
# The Supabase CLI only applies files named  <digits>_<name>.sql  (ideally 14 digits:
# YYYYMMDDHHMMSS). Other files are skipped, so their SQL never reaches production.
set -uo pipefail

dir="${1:-supabase/migrations}"
bad=0
declare -A seen

for f in "$dir"/*; do
  [ -f "$f" ] || continue
  name=$(basename "$f")

  if [[ "$name" =~ ^([0-9]+)_[A-Za-z0-9_]+\.sql$ ]]; then
    ver="${BASH_REMATCH[1]}"
    if [ "${#ver}" -ne 14 ]; then
      echo "WARNING $name (timestamp has ${#ver} digits, expected 14)"
    fi
    if [ -n "${seen[$ver]:-}" ]; then
      echo "ERROR   duplicate version $ver in $name and ${seen[$ver]}"
      bad=1
    else
      seen[$ver]="$name"
    fi
  else
    echo "ERROR   $name (no numeric timestamp prefix: the Supabase CLI skips this file)"
    bad=1
  fi
done

if [ "$bad" -ne 0 ]; then
  echo "Migration check FAILED."
  exit 1
fi
echo "Migration check passed."
