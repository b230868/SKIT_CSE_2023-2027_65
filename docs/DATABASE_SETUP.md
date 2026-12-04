# Database setup

Run in the Supabase SQL Editor (New query > paste > Run). Apply the files in
this order. If a file fails with "relation ... does not exist", run the file
that creates that table first. If it fails with "already exists", that part is
already set up and the file can be skipped.

| # | File | Purpose |
|---|---|---|
| 1 | supabase/schema.sql | Profiles, roles, sign-up trigger, role lock |
| 2 | migrations/20260925000000_create_internship_and_geo_tracking.sql | Internships, applications, geo tracking |
| 3 | migrations/s3_documents_progress.sql | Documents, progress logs, private storage bucket |
| 4 | migrations/s4_reports_notifications.sql | Notifications table and policies |
| 5 | migrations/s5_notification_triggers.sql | Automatic notifications, realtime |
| 6 | migrations/s5_notification_integration.sql | Links notifications to applications, extra triggers |
| 7 | migrations/20261006010000_create_approval_reviews.sql | Faculty and T&P approval reviews |
| 8 | migrations/20261011000000_geo_progress_offline_cache.sql | Geo progress and offline cache support |
| 9 | migrations/s5_report_analytics.sql | Report function (first version) |
| 10 | migrations/s5_report_refinements.sql | Report function (final version, replaces 9) |
| 11 | migrations/s5_report_indexes.sql | Performance indexes |
| 12 | migrations/s5_fixes.sql | Storage delete policy |
| 13 | verification/s5_verify_report_workflows.sql | Read-only check; every row must say PASS |

If your project already holds tables with the same names created by a
teammate's file, do not run a second file that creates them again. Compare
the column names first.

## After the tables exist
- Create a T&P account: register it, then
  `update public.profiles set role = 'tnp' where email = '<email>';`
- Do not insert fake users directly into `profiles`; each row must match a
  real `auth.users` account.

## Backup
Before changing a live database, export it (Supabase dashboard backup feature
for your plan, or `pg_dump` with the connection string from Project Settings >
Database) and store the file outside the repository.
