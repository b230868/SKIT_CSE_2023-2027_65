# Prashikshan - Deployment guide

Covers preparing, building and hosting the web application. Written during
Sprint S6 (Deployment Preparation). Items marked TO CONFIRM depend on the
College ERP team (see ERP_INTEGRATION_QUESTIONS.md).

## 1. What is deployed
| Part | Where it runs | Notes |
|---|---|---|
| Web app | Static files from `build/web` on the college / ERP web server | Flutter web build |
| Backend and database | Managed Supabase project (Auth, REST API, Realtime, Storage, PostgreSQL) | No server to install |
| ERP link | College ERP APIs over HTTPS | TO CONFIRM |

## 2. Prerequisites
- Flutter (stable) with Dart 3, Git, and Google Chrome for testing.
- Access to the Supabase project (project owner or admin).
- The web server path where the app will be hosted (TO CONFIRM).

## 3. Configuration
1. Copy `.env.example` to `.env` and fill in the values (see ENVIRONMENT.md).
2. Run `scripts\check_env.ps1`. It fails if the file holds a secret key, a
   placeholder, a non-HTTPS URL, or if `.env` is not ignored by Git.

## 4. Database
Apply the SQL files in the order given in DATABASE_SETUP.md, then run
`supabase/verification/s5_verify_report_workflows.sql`. Every row must say PASS.

## 5. Supabase settings
- Authentication > URL Configuration: set the Site URL to the production
  address and add it (and any test address) to the Redirect URLs.
- Authentication > Providers > Email: decide whether "Confirm email" is on
  (recommended for production).
- Database > Replication: the `notifications` table must be in the
  `supabase_realtime` publication (done by `s5_notification_triggers.sql`).
- Storage: the private `documents` bucket exists with its policies.
- Create the first T&P account by registering it, then run in the SQL Editor:
  `update public.profiles set role = 'tnp' where email = 'tnp@example.com';`

## 6. Build
    powershell -ExecutionPolicy Bypass -File scripts\build_web.ps1
    # hosted under a sub-path, for example /prashikshan/ :
    powershell -ExecutionPolicy Bypass -File scripts\build_web.ps1 -BaseHref /prashikshan/

The script runs the environment check, `flutter analyze`, `flutter test` and
`flutter build web --release`. The result is in `build/web`. The base href must
start and end with `/`.

## 7. Hosting
**Option A - static folder on the ERP / college web server (TO CONFIRM):**
copy the contents of `build/web` into the folder served by the web server. Make
sure unknown paths fall back to `index.html` and that `index.html`,
`flutter_service_worker.js` and `flutter_bootstrap.js` are not cached
(see `deploy/nginx.conf` for the exact rules).

**Option B - Docker with nginx:**

    flutter build web --release
    docker build -f deploy/Dockerfile -t prashikshan-web .
    docker run -p 8080:80 prashikshan-web

## 8. Smoke test after deployment
1. Open the site over HTTPS; the login page appears.
2. Register or sign in as a student; the student dashboard opens.
3. Apply to an internship; "Application received" appears in the bell.
4. Upload a small document; open My report and export the PDF.
5. Allow location when asked and save a progress update on an approved application.
6. Sign in as T&P or faculty and confirm the approval screens load.

## 9. Rollback
- Keep the previous `build/web` folder (for example as `web_previous`) until the
  new release has been checked. To roll back, put it back in place.
- Take a database backup or SQL export before applying any schema change. The
  SQL files are written to be re-run safely where possible, but a backup is the
  only real undo.
- Never delete a table column that the previous release still reads.

## 10. Security checklist
- [ ] `.env` is not in Git and holds no secret (service role) key.
- [ ] Only the public anon / publishable key is in the app.
- [ ] RLS is enabled on every table (the verification script checks this).
- [ ] The site is served over HTTPS only.
- [ ] Supabase redirect URLs list only real addresses.
- [ ] Test accounts and demo data are removed or disabled.

## 11. Known constraints
- ERP compatibility may restrict hosting path, headers and API access.
- Geo-tagging needs HTTPS and the user's location permission.
- Offline entries are synchronised only after the app is opened again online.
