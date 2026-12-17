-- Reconcile live Supabase schema, missing feature tables, analytics RPCs,
-- faculty_details read RLS, and industry company-isolation policies.
-- Safe and idempotent for execution in Supabase SQL Editor.

-- 1. Ensure profile, internship, ITR, and evaluation columns queried by the app exist
ALTER TABLE IF EXISTS public.profiles
  ADD COLUMN IF NOT EXISTS company_name text,
  ADD COLUMN IF NOT EXISTS designation text;

ALTER TABLE IF EXISTS public.internships
  ADD COLUMN IF NOT EXISTS company_id uuid,
  ADD COLUMN IF NOT EXISTS internship_title text;

ALTER TABLE IF EXISTS public.itrs
  ADD COLUMN IF NOT EXISTS certificate_status text DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS certificate_url text,
  ADD COLUMN IF NOT EXISTS evaluation_score double precision,
  ADD COLUMN IF NOT EXISTS evaluation_grade text;

ALTER TABLE IF EXISTS public.evaluations
  ADD COLUMN IF NOT EXISTS itr_id uuid,
  ADD COLUMN IF NOT EXISTS technical_score double precision DEFAULT 0,
  ADD COLUMN IF NOT EXISTS work_quality_score double precision DEFAULT 0,
  ADD COLUMN IF NOT EXISTS punctuality_score double precision DEFAULT 0,
  ADD COLUMN IF NOT EXISTS presentation_score double precision DEFAULT 0,
  ADD COLUMN IF NOT EXISTS total_score double precision DEFAULT 0,
  ADD COLUMN IF NOT EXISTS certificate_status text DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS certificate_verified_at timestamptz;

-- 2. Ensure public.internship_documents exists with student, faculty, and industry verification columns
CREATE TABLE IF NOT EXISTS public.internship_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  internship_id uuid NOT NULL REFERENCES public.internships(id) ON DELETE CASCADE,
  student_id uuid NOT NULL,
  doc_type text NOT NULL DEFAULT 'other',
  file_name text NOT NULL DEFAULT 'document',
  file_path text NOT NULL DEFAULT '',
  file_url text,
  status text NOT NULL DEFAULT 'pending',
  rejection_reason text,
  remarks text,
  verified_by uuid REFERENCES auth.users(id),
  verified_by_name text,
  verified_at timestamptz,
  faculty_status text NOT NULL DEFAULT 'pending',
  faculty_rejection_reason text,
  faculty_remarks text,
  faculty_verified_by uuid REFERENCES auth.users(id),
  faculty_verified_by_name text,
  faculty_verified_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_internship_docs_internship_id ON public.internship_documents(internship_id);
CREATE INDEX IF NOT EXISTS idx_internship_docs_status ON public.internship_documents(status);
CREATE INDEX IF NOT EXISTS idx_internship_docs_faculty_status ON public.internship_documents(faculty_status);

ALTER TABLE public.internship_documents ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Students manage own internship documents" ON public.internship_documents;
CREATE POLICY "Students manage own internship documents"
  ON public.internship_documents FOR ALL TO authenticated
  USING (
    student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = internship_documents.student_id AND s.user_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1 FROM public.internships i
      WHERE i.id = internship_documents.internship_id
        AND (
          i.student_id = auth.uid()
          OR EXISTS (
            SELECT 1 FROM public.students s
            WHERE s.id = i.student_id AND s.user_id = auth.uid()
          )
        )
    )
  )
  WITH CHECK (
    student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = internship_documents.student_id AND s.user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "Staff manage all internship documents" ON public.internship_documents;
CREATE POLICY "Staff manage all internship documents"
  ON public.internship_documents FOR ALL TO authenticated
  USING (
    public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  )
  WITH CHECK (
    public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  );

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.internship_documents TO authenticated;

-- 3. Ensure public.attendance exists
CREATE TABLE IF NOT EXISTS public.attendance (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  internship_id uuid NOT NULL REFERENCES public.internships(id) ON DELETE CASCADE,
  student_id uuid NOT NULL,
  date date NOT NULL,
  status text NOT NULL DEFAULT 'present' CHECK (status IN ('present', 'absent', 'leave')),
  marked_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  remarks text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (internship_id, date)
);

CREATE INDEX IF NOT EXISTS idx_attendance_internship_date ON public.attendance(internship_id, date);
CREATE INDEX IF NOT EXISTS idx_attendance_student_id ON public.attendance(student_id);

ALTER TABLE public.attendance ENABLE ROW LEVEL SECURITY;

-- 4. Ensure Company Affiliation Requests, Evaluation History, and ERP Sync Logs exist
CREATE TABLE IF NOT EXISTS public.company_affiliation_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  company_name text NOT NULL,
  company_address text,
  contact_email text,
  contact_phone text,
  designation text,
  website text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  reviewed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  review_remarks text,
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.company_affiliation_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "affiliation_requests_own_read" ON public.company_affiliation_requests;
CREATE POLICY "affiliation_requests_own_read"
  ON public.company_affiliation_requests FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR public.current_role_of_user() IN ('tnp', 'admin')
  );

DROP POLICY IF EXISTS "affiliation_requests_insert_own" ON public.company_affiliation_requests;
CREATE POLICY "affiliation_requests_insert_own"
  ON public.company_affiliation_requests FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "affiliation_requests_admin_update" ON public.company_affiliation_requests;
CREATE POLICY "affiliation_requests_admin_update"
  ON public.company_affiliation_requests FOR UPDATE TO authenticated
  USING (public.current_role_of_user() IN ('tnp', 'admin'))
  WITH CHECK (public.current_role_of_user() IN ('tnp', 'admin'));

GRANT SELECT, INSERT, UPDATE ON TABLE public.company_affiliation_requests TO authenticated;

CREATE TABLE IF NOT EXISTS public.evaluation_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  evaluation_id uuid REFERENCES public.evaluations(id) ON DELETE CASCADE,
  internship_id uuid NOT NULL,
  student_id uuid,
  evaluator_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  evaluator_name text,
  previous_score double precision,
  new_score double precision,
  previous_grade text,
  new_grade text,
  previous_status text,
  new_status text,
  remarks text,
  changed_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.evaluation_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "evaluation_history_staff_access" ON public.evaluation_history;
CREATE POLICY "evaluation_history_staff_access"
  ON public.evaluation_history FOR ALL TO authenticated
  USING (public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin', 'industry', 'industry_supervisor'))
  WITH CHECK (public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin', 'industry', 'industry_supervisor'));

GRANT SELECT, INSERT ON TABLE public.evaluation_history TO authenticated;

CREATE TABLE IF NOT EXISTS public.erp_sync_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  internship_id uuid NOT NULL UNIQUE,
  student_id uuid,
  evaluation_score double precision,
  evaluation_grade text,
  sync_status text NOT NULL DEFAULT 'eligible' CHECK (sync_status IN ('pending', 'eligible', 'synced', 'failed')),
  academic_credits integer NOT NULL DEFAULT 4,
  synced_at timestamptz,
  sync_attempt integer NOT NULL DEFAULT 1,
  error_message text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.erp_sync_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "erp_sync_logs_admin_access" ON public.erp_sync_logs;
CREATE POLICY "erp_sync_logs_admin_access"
  ON public.erp_sync_logs FOR ALL TO authenticated
  USING (public.current_role_of_user() IN ('tp_officer', 'tnp', 'admin'))
  WITH CHECK (public.current_role_of_user() IN ('tp_officer', 'tnp', 'admin'));

GRANT SELECT, INSERT, UPDATE ON TABLE public.erp_sync_logs TO authenticated;

-- 5. Fix faculty_details RLS so faculty mentors can read their own department metadata
DO $$
BEGIN
  IF to_regclass('public.faculty_details') IS NOT NULL THEN
    ALTER TABLE public.faculty_details ENABLE ROW LEVEL SECURITY;
    EXECUTE 'DROP POLICY IF EXISTS "Faculty read own details" ON public.faculty_details';
    EXECUTE '
      CREATE POLICY "Faculty read own details"
      ON public.faculty_details FOR SELECT TO authenticated
      USING (
        user_id = auth.uid()
        OR public.current_role_of_user() IN (''tnp'', ''admin'')
      )
    ';
    GRANT SELECT ON TABLE public.faculty_details TO authenticated;
  END IF;
END $$;

-- 6. Strict industry company isolation on internships, attendance, and internship_documents
CREATE OR REPLACE FUNCTION public.is_internship_authorized_for_supervisor(target_internship_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.internships i
    WHERE i.id = target_internship_id
      AND (
        i.industry_id IN (
          SELECT iu.industry_id FROM public.industry_users iu WHERE iu.user_id = auth.uid()
        )
        OR EXISTS (
          SELECT 1
          FROM public.industry_users iu
          JOIN public.industries ind ON ind.id = iu.industry_id
          WHERE iu.user_id = auth.uid()
            AND i.company_name = ind.name
        )
      )
  );
$$;

REVOKE ALL ON FUNCTION public.is_internship_authorized_for_supervisor(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_internship_authorized_for_supervisor(uuid) TO authenticated;

DROP POLICY IF EXISTS "Industry supervisors can view only assigned company internships" ON public.internships;
DROP POLICY IF EXISTS "internships read" ON public.internships;
DROP POLICY IF EXISTS "faculty_read_internships" ON public.internships;
CREATE POLICY "Industry supervisors can view only assigned company internships"
  ON public.internships FOR SELECT TO authenticated
  USING (
    public.is_internship_authorized_for_supervisor(id)
    OR student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = internships.student_id AND s.user_id = auth.uid()
    )
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  );

DROP POLICY IF EXISTS "internships staff update" ON public.internships;
CREATE POLICY "internships staff update"
  ON public.internships FOR UPDATE TO authenticated
  USING (
    public.is_internship_authorized_for_supervisor(id)
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  )
  WITH CHECK (
    public.is_internship_authorized_for_supervisor(id)
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  );

DROP POLICY IF EXISTS "Industry supervisors view attendance for company interns only" ON public.attendance;
CREATE POLICY "Industry supervisors view attendance for company interns only"
  ON public.attendance FOR SELECT TO authenticated
  USING (
    public.is_internship_authorized_for_supervisor(internship_id)
    OR student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = attendance.student_id AND s.user_id = auth.uid()
    )
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tp_officer', 'tnp', 'admin')
  );

DROP POLICY IF EXISTS "Industry supervisors manage attendance for company interns only" ON public.attendance;
CREATE POLICY "Industry supervisors manage attendance for company interns only"
  ON public.attendance FOR ALL TO authenticated
  USING (
    public.is_internship_authorized_for_supervisor(internship_id)
    OR public.current_role_of_user() IN ('tp_officer', 'tnp', 'admin')
  )
  WITH CHECK (
    public.is_internship_authorized_for_supervisor(internship_id)
    OR public.current_role_of_user() IN ('tp_officer', 'tnp', 'admin')
  );

GRANT SELECT, INSERT, UPDATE ON TABLE public.attendance TO authenticated;

DROP POLICY IF EXISTS "Industry supervisors view documents for company interns only" ON public.internship_documents;
CREATE POLICY "Industry supervisors view documents for company interns only"
  ON public.internship_documents FOR SELECT TO authenticated
  USING (public.is_internship_authorized_for_supervisor(internship_id));

DROP POLICY IF EXISTS "Industry supervisors update documents for company interns only" ON public.internship_documents;
CREATE POLICY "Industry supervisors update documents for company interns only"
  ON public.internship_documents FOR UPDATE TO authenticated
  USING (public.is_internship_authorized_for_supervisor(internship_id))
  WITH CHECK (public.is_internship_authorized_for_supervisor(internship_id));

-- 7. Student analytics and notification summary RPCs supporting both recipient_id and students.id
CREATE OR REPLACE FUNCTION public.get_student_analytics()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_student_id uuid;
  v_total integer;
  v_approved integer;
  v_pending integer;
  v_rejected integer;
  v_completed integer;
  v_documents integer;
  v_latest_progress integer;
  v_documents_by_type jsonb;
  v_progress jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required to read student analytics.'
      USING errcode = '42501';
  END IF;

  SELECT id INTO v_student_id FROM public.students WHERE user_id = v_user_id LIMIT 1;

  SELECT
    count(*)::integer,
    (count(*) FILTER (WHERE LOWER(status::text) IN ('approved', 'active', 'completed', 'verified')))::integer,
    (count(*) FILTER (WHERE LOWER(status::text) IN ('pending', 'planned', 'under_review')))::integer,
    (count(*) FILTER (WHERE LOWER(status::text) = 'rejected'))::integer,
    (count(*) FILTER (WHERE LOWER(status::text) = 'completed'))::integer
  INTO v_total, v_approved, v_pending, v_rejected, v_completed
  FROM public.internships
  WHERE student_id = v_user_id OR (v_student_id IS NOT NULL AND student_id = v_student_id);

  SELECT count(*)::integer
  INTO v_documents
  FROM public.internship_documents
  WHERE student_id = v_user_id OR (v_student_id IS NOT NULL AND student_id = v_student_id);

  SELECT COALESCE(jsonb_object_agg(doc_type, document_count), '{}'::jsonb)
  INTO v_documents_by_type
  FROM (
    SELECT COALESCE(NULLIF(TRIM(doc_type), ''), 'other') AS doc_type, count(*)::integer AS document_count
    FROM public.internship_documents
    WHERE student_id = v_user_id OR (v_student_id IS NOT NULL AND student_id = v_student_id)
    GROUP BY 1
  ) doc_counts;

  SELECT percent
  INTO v_latest_progress
  FROM public.progress_updates
  WHERE student_id = v_user_id OR (v_student_id IS NOT NULL AND student_id = v_student_id)
  ORDER BY captured_at DESC, created_at DESC
  LIMIT 1;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'week_no', week_no,
        'progress', percent,
        'recorded_at', captured_at
      )
      ORDER BY week_no
    ),
    '[]'::jsonb
  )
  INTO v_progress
  FROM (
    SELECT
      row_number() OVER (ORDER BY captured_at, created_at)::integer AS week_no,
      percent,
      captured_at
    FROM public.progress_updates
    WHERE student_id = v_user_id OR (v_student_id IS NOT NULL AND student_id = v_student_id)
  ) progress_history;

  RETURN jsonb_build_object(
    'total_applications', COALESCE(v_total, 0),
    'approved', COALESCE(v_approved, 0),
    'pending', COALESCE(v_pending, 0),
    'rejected', COALESCE(v_rejected, 0),
    'completed', COALESCE(v_completed, 0),
    'documents_uploaded', COALESCE(v_documents, 0),
    'documents_by_type', COALESCE(v_documents_by_type, '{}'::jsonb),
    'latest_progress', COALESCE(v_latest_progress, 0),
    'progress', COALESCE(v_progress, '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_student_analytics() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_student_analytics() TO authenticated;

CREATE OR REPLACE FUNCTION public.student_report_data()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT public.get_student_analytics();
$$;

REVOKE ALL ON FUNCTION public.student_report_data() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.student_report_data() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_notification_summary()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_has_user_id boolean;
  v_unread integer := 0;
  v_by_type jsonb := '{}'::jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('unread', 0, 'by_type', '{}'::jsonb);
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'user_id'
  ) INTO v_has_user_id;

  IF v_has_user_id THEN
    EXECUTE 'SELECT count(*)::integer FROM public.notifications WHERE COALESCE(user_id, recipient_id) = $1 AND NOT is_read'
      INTO v_unread USING v_uid;
    EXECUTE 'SELECT COALESCE(jsonb_object_agg(t, c), ''{}''::jsonb) FROM (SELECT type::text AS t, count(*)::integer AS c FROM public.notifications WHERE COALESCE(user_id, recipient_id) = $1 GROUP BY 1) x'
      INTO v_by_type USING v_uid;
  ELSE
    SELECT count(*)::integer INTO v_unread
    FROM public.notifications
    WHERE recipient_id = v_uid AND NOT is_read;

    SELECT COALESCE(jsonb_object_agg(t, c), '{}'::jsonb) INTO v_by_type
    FROM (
      SELECT type::text AS t, count(*)::integer AS c
      FROM public.notifications
      WHERE recipient_id = v_uid
      GROUP BY 1
    ) x;
  END IF;

  RETURN jsonb_build_object(
    'unread', COALESCE(v_unread, 0),
    'by_type', COALESCE(v_by_type, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_notification_summary() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_notification_summary() TO authenticated;

NOTIFY pgrst, 'reload schema';
