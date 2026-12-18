# Supabase Migrations Ordering & Compatibility Guide

The migrations directory contains two historical layers plus the canonical timestamped chain compatible with the Supabase CLI (`YYYYMMDDHHMMSS_<name>.sql`):

1. **Base & S1–S5 Integration Scripts** (`docs/DATABASE_SETUP.md` order):
   - Legacy `s5_*.sql`, `s6_*.sql`, and 8-digit files (`20260928_*`, `20261105_*`, `20270216_*`, `20270220_*`, `20270221_*`, `20270222_*`) are preserved so manual SQL Editor runbooks remain unbroken.
2. **Canonical 14-Digit Timestamped Reconciliation Chain** (executed automatically by Supabase CLI / `db push` or safe idempotent SQL Editor execution):
   - `20261006010000_create_approval_reviews.sql` — Multi-stage approval state machine (`faculty`, `tp_admin`)
   - `20261011000000_geo_progress_offline_cache.sql` — Idempotent `client_ref` geo-tagged `progress_updates`
   - `20261015154500_prevent_self_signup_role_escalation.sql` — Server-enforced signup role lock & `admin_assign_user_role` RPC
   - `20261020000000_student_documents_and_industry_attendance.sql` & `20261021000000_industry_company_isolation_rls.sql` — Industry isolation policies
   - `20261026000000`..`20261210000000` — Notification triggers, ITR lifecycle RPCs, and status enums
   - `20270223000000_fix_itr_and_cross_schema_notifications.sql` — Cross-schema notifications (`user_id` / `recipient_id`)
   - `20270224000000_fix_progress_updates_rls_and_schema.sql` — Progress updates RLS & auto-sync trigger to `internships.progress`
   - `20270225000000_notify_faculty_on_internship_apply.sql` — Faculty notifications on new student internship applications
   - `20270226000000_live_schema_and_security_sync.sql` — Reconciles live schema tables (`internship_documents`, `attendance`, `company_affiliation_requests`, `evaluation_history`, `erp_sync_logs`), restores strict `is_internship_authorized_for_supervisor` isolation, and ensures analytics RPCs support both `students.id` and `auth.users.id`.

> Note: Running `20270226000000_live_schema_and_security_sync.sql` after base setup is idempotent and supersedes any unprefixed `s5_*` / `s6_*` files skipped by the Supabase CLI.
