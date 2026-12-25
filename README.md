# Prashikshan

Prashikshan is a Flutter application for managing internships, approvals,
documents, and progress tracking.

## Live Deployment (Firebase Hosting)

- **Live Web App:** https://prashikshan-98663.web.app
- **Firebase Console:** https://console.firebase.google.com/project/prashikshan-98663/overview
- **Hosting Config:** [`firebase.json`](./firebase.json) & [`.firebaserc`](./.firebaserc)

### Prerequisites & Supabase Setup

1. Install Flutter and the Firebase CLI (`npm install -g firebase-tools`).
2. Configure your public Supabase client values in `.env.json` (never put a
   `service_role` key in the app):

   ```json
   {
     "SUPABASE_URL": "https://<your-project-ref>.supabase.co",
     "SUPABASE_PUBLISHABLE_KEY": "<your-supabase-publishable-or-anon-key>"
   }
   ```

   Keep `.env` and `.env.json` local; both are excluded from Git.
3. Fetch dependencies with `flutter pub get`.
4. Apply `supabase/schema.sql` and the applicable migrations in
   `supabase/migrations/` to your Supabase project.
5. In **Supabase Dashboard → Authentication → URL Configuration**, set:
   - **Site URL:** `https://prashikshan-98663.web.app`
   - **Redirect URLs:** `https://prashikshan-98663.web.app/**`
   and ensure the confirmation email template links to `{{ .ConfirmationURL }}`.

### Build & Deploy to Firebase Hosting

1. Sign in to Firebase CLI (one-time):

   ```powershell
   firebase.cmd login
   ```

2. Build the release web bundle (passing public Supabase config via
   `--dart-define-from-file=.env.json`; `firebase.json` ignores dotfiles so
   `.env` is not uploaded):

   ```powershell
   flutter build web --release --dart-define-from-file=.env.json
   ```

3. Deploy to Firebase Hosting:

   ```powershell
   firebase.cmd deploy --only hosting
   ```

### Runtime Error Checking

Open https://prashikshan-98663.web.app in Chrome and press **`F12` → Console &
Network** to inspect failed Supabase queries or uncaught Flutter errors
(`[Prashikshan FlutterError]` / `[Prashikshan UncaughtError]`). Global error
handlers and a fallback error UI are configured in [`lib/main.dart`](./lib/main.dart).

For mobile/desktop targets, run `flutter run` and choose an available device.

## Geo-tagged progress and offline queue

Apply
[`supabase/migrations/20261011000000_geo_progress_offline_cache.sql`](./supabase/migrations/20261011000000_geo_progress_offline_cache.sql)
after the base schema. approved internships can submit progress from their detail screen with a GPS
fix. Submissions are stored in Hive before upload; if offline, the detail
screen shows the queued entry and a **Sync** action retries pending uploads.
Retries also start automatically when connectivity returns, after sign-in, and
when the app resumes. Queue entries are scoped to the signed-in user.

Internship lists, details, progress history, and document metadata are cached
per signed-in user and can be read while offline. Document files still require
a network connection to upload or open.

## S5 notifications and analytics APIs

Apply
[`supabase/migrations/20261026000000_s5_notification_analytics_apis.sql`](./supabase/migrations/20261026000000_s5_notification_analytics_apis.sql)
after `schema.sql` and the internship/progress migrations. It adds
owner-scoped notification access, notifications for internship submission,
status changes, progress updates, and document uploads, plus the authenticated
`get_student_analytics` RPC used by the student report. Notification realtime
updates require the `notifications` table to be enabled in the Supabase
`supabase_realtime` publication; the migration enables it when available.

## Checks

Run static analysis with:

```sh
flutter analyze
```
