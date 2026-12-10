-- Schema, Policy, Trigger, and Permissions Rollback for 20261210000000_itr_validation_rls_and_integrity.sql
--
-- IMPORTANT:
--   1. This file is intentionally stored outside `supabase/migrations/` so it does not auto-run.
--   2. This is a SCHEMA, POLICY, TRIGGER, AND PERMISSIONS rollback ONLY.
--      It does NOT roll back or delete application rows (ITR rows, itr_reviews entries,
--      notifications, or updated timestamps) created or modified after migration deployment.
--   3. Preserves all 8 pre-existing indexes (including `idx_itr_reviews_itr_id`),
--      all pre-existing triggers (`itrs_set_updated_at`, `on_itr_status_changed`), and
--      all pre-existing functions (`current_role_of_user`, `current_user_role`,
--      `notify_on_itr_status_changed`, `create_user_notification`, `resolve_student_profile_id`,
--      `set_updated_at`).
--   4. Restores all 9 pre-existing `public.itrs` policies byte-for-byte from live `pg_policies` capture.

BEGIN;

-- 1. Remove Week 1 atomic RPC and review-history trigger/function
DROP FUNCTION IF EXISTS public.submit_itr_review_atomic(uuid, public.itr_status, text, text);
DROP TRIGGER IF EXISTS trg_enforce_itr_review_integrity ON public.itr_reviews;
DROP FUNCTION IF EXISTS public.enforce_itr_review_integrity();

-- 2. Remove Week 1 ITR lifecycle trigger and function (preserves `itrs_set_updated_at` & `on_itr_status_changed`)
DROP TRIGGER IF EXISTS trg_enforce_itr_lifecycle_and_integrity ON public.itrs;
DROP FUNCTION IF EXISTS public.enforce_itr_lifecycle_and_integrity();

-- 3. Remove Week 1 policies on `public.itr_reviews` and restore original SELECT-only grant
DROP POLICY IF EXISTS "itr_reviews read authorized" ON public.itr_reviews;
DROP POLICY IF EXISTS "itr_reviews insert authorized reviewers" ON public.itr_reviews;
REVOKE INSERT ON TABLE public.itr_reviews FROM authenticated;

-- 4. Remove Week 1 replacement policies on `public.itrs`
DROP POLICY IF EXISTS "Students can view own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can insert own draft ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can update submittable own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Industry supervisors can view assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Industry supervisors can review assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Mentors can view assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Mentors can review assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Management can view all ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Management can update all ITRs" ON public.itrs;

-- 5. Remove Week 1 supervisor helper function
DROP FUNCTION IF EXISTS public.is_internship_authorized_for_supervisor(uuid);

-- 6. Restore exact pre-Week-1 grants (`public.itrs`: SELECT/INSERT/UPDATE; `public.itr_reviews`: SELECT only; anon: no grants)
GRANT SELECT, INSERT, UPDATE ON TABLE public.itrs TO authenticated;
GRANT SELECT ON TABLE public.itr_reviews TO authenticated;

-- 7. Restore all 9 original pre-Week-1 permissive policies on `public.itrs`
CREATE POLICY "Industry users can update assigned ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    internship_id IN (
      SELECT i.id
      FROM public.internships i
      JOIN public.industry_users iu ON iu.industry_id = i.industry_id
      WHERE iu.user_id = (SELECT auth.uid() AS uid)
    )
  )
  WITH CHECK (
    internship_id IN (
      SELECT i.id
      FROM public.internships i
      JOIN public.industry_users iu ON iu.industry_id = i.industry_id
      WHERE iu.user_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "Industry users can view relevant ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    internship_id IN (
      SELECT i.id
      FROM public.internships i
      JOIN public.industry_users iu ON iu.industry_id = i.industry_id
      WHERE iu.user_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "Management can view all ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    (SELECT public.current_user_role() AS current_user_role) = ANY (ARRAY['tp_officer'::public.app_role, 'admin'::public.app_role])
  );

CREATE POLICY "Mentors can view assigned ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    student_id IN (
      SELECT fma.student_id
      FROM public.faculty_mentor_assignments fma
      WHERE fma.mentor_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "Students can insert own ITRs"
  ON public.itrs
  FOR INSERT
  TO authenticated
  WITH CHECK (
    student_id IN (
      SELECT s.id
      FROM public.students s
      WHERE s.user_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "Students can update own ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    student_id IN (
      SELECT s.id
      FROM public.students s
      WHERE s.user_id = (SELECT auth.uid() AS uid)
    )
  )
  WITH CHECK (
    student_id IN (
      SELECT s.id
      FROM public.students s
      WHERE s.user_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "Students can view own ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    student_id IN (
      SELECT students.id
      FROM public.students
      WHERE students.user_id = (SELECT auth.uid() AS uid)
    )
  );

CREATE POLICY "itrs read own or staff"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    (student_id = auth.uid())
    OR (
      EXISTS (
        SELECT 1
        FROM public.students s
        WHERE s.id = public.itrs.student_id
          AND s.user_id = auth.uid()
      )
    )
    OR (
      public.current_role_of_user() = ANY (ARRAY['faculty'::text, 'tnp'::text, 'industry'::text, 'admin'::text])
    )
  );

CREATE POLICY "itrs staff update"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    public.current_role_of_user() = ANY (ARRAY['faculty'::text, 'tnp'::text, 'industry'::text, 'admin'::text])
  )
  WITH CHECK (
    public.current_role_of_user() = ANY (ARRAY['faculty'::text, 'tnp'::text, 'industry'::text, 'admin'::text])
  );

COMMIT;

NOTIFY pgrst, 'reload schema';
