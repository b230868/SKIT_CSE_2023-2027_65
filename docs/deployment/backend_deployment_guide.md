# Backend deployment guide (S6, week 1)

The backend is Supabase (Auth, PostgreSQL, Realtime). Deploying it means applying the
SQL files in `supabase/migrations/` to a Supabase project and setting a few options in
the dashboard. The Flutter app only needs the project URL and the **anon** key.

## 1. Environments

| Environment | Used for | Config file (not committed) |
|-------------|----------|-----------------------------|
| dev | daily development | `config/dev.json` |
| staging (optional) | final testing before the demo | `config/staging.json` |
| prod | the live project | `config/prod.json` |

Create each file by copying `config/dev.example.json` / `config/prod.example.json` and
filling in the values from Supabase > Project Settings > API.

Run / build the app with:
```
flutter run --dart-define-from-file=config/dev.json
flutter build web --dart-define-from-file=config/prod.json
```
In `main.dart`, before `Supabase.initialize(...)`:
```dart
AppConfig.assertValid();
await Supabase.initialize(
  url: AppConfig.supabaseUrl,
  anonKey: AppConfig.supabaseAnonKey,
);
```

**Secret rules**
- The `service_role` / secret key must never be in the app, in `config/*.example.json`, or on GitHub.
- `AppConfig.assertValid()` stops the app if a secret key is used by mistake.
- Check the code for hard-coded keys: `git grep -nE "supabase\.co|service_role|eyJ" -- lib`

## 2. One-time setup
1. Install the Supabase CLI (https://supabase.com/docs/guides/cli) and run `supabase login`.
2. Create the production project in the Supabase dashboard and note its **project ref**.
3. Add these to `.gitignore`:
   ```
   config/*.json
   !config/*.example.json
   supabase/.temp/
   supabase/.branches/
   .env
   .env.*
   ```

## 3. Before every deployment
1. `./scripts/check_migrations.ps1` (Windows) or `bash scripts/check_migrations.sh` must pass.
2. Run `supabase/verification/s6_predeploy_audit.sql` in the SQL Editor and review each row.
3. Run `flutter analyze` and `flutter test`.

### Known issues in the repository today (fix as a team)
- **Files without a timestamp** in `supabase/migrations/` (for example `s5_*.sql`,
  `s6_fix_*.sql`) are **skipped** by the CLI, so their SQL is never deployed. Either rename them
  (`<YYYYMMDDHHMMSS>_name.sql`) after checking that they are still needed, or move the old ones
  to `supabase/legacy/`. Some are outdated (they use tables that no longer exist).
- **Base schema:** `supabase/schema.sql` lives outside `migrations/`, but the first migration
  expects it to exist. A brand-new project would fail. Fix: copy it to
  `supabase/migrations/20260801000000_baseline_schema.sql` (a timestamp earlier than every other file).
  Agree on this with the team first, and do not run it against a project that already has the schema.

## 4. Deploy
Option A, from your computer:
```
$env:SUPABASE_PROJECT_REF = "<project ref>"
$env:SUPABASE_DB_PASSWORD = "<database password>"
./scripts/deploy_backend.ps1 -DryRun     # look at the list
./scripts/deploy_backend.ps1             # type yes to apply
```
Option B, from GitHub: Actions > "Backend deploy (manual)" > Run workflow (leave
"dry run" ticked first, then run again with it unticked). Needs the three repository
secrets named in `.github/workflows/backend-deploy.yml`.

## 5. Dashboard settings (cannot be done with SQL)
- **Authentication > URL Configuration:** set the Site URL and add the redirect URLs of the deployed web app.
- **Authentication > Providers:** keep email sign-up rules the same as in development; turn on email confirmation for production.
- **Database > Replication / Realtime:** `notifications` must be enabled (the migrations do this; confirm it).
- **Database > Extensions:** enable `pg_cron` if you want the daily stalled-progress alerts and weekly cleanup.
- **Storage:** confirm bucket names and policies match the app (see the audit for public buckets).

## 6. After deploying
1. Run `supabase/verification/s5_data_flow_verification.sql` (Run 1) and check that every row says PASS.
2. Smoke test with a test student account: sign in, submit an application, log progress, open Alerts and Progress Analytics.
3. Save the PASS table and the smoke-test result as evidence.

## 7. Rolling back
- Each recent migration has a matching file in `supabase/rollback/`. Run the rollback files **newest first** in the SQL Editor.
- Before deploying to production, take a backup (dashboard: Database > Backups) so data can be restored.
- Never edit a migration that was already applied; add a new migration instead.
