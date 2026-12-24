-- Enable Faculty & T&P visibility/answering for student queries, notify staff
-- on new student queries, and automatically delete answered queries 15 days
-- after being answered.

-- 1. Track when a query was answered and keep answered_at synchronized
ALTER TABLE public.student_queries
  ADD COLUMN IF NOT EXISTS answered_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_student_queries_answered_at
  ON public.student_queries (status, answered_at);

UPDATE public.student_queries
SET answered_at = COALESCE(answered_at, last_reply_at, updated_at, created_at)
WHERE status = 'answered'
  AND answered_at IS NULL;

CREATE OR REPLACE FUNCTION public.sync_student_query_answered_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.status = 'answered' THEN
    IF TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'answered' THEN
      NEW.answered_at := COALESCE(NEW.answered_at, now());
    ELSE
      NEW.answered_at := COALESCE(NEW.answered_at, OLD.answered_at, now());
    END IF;
  ELSIF NEW.status = 'open' THEN
    NEW.answered_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_student_query_answered_at ON public.student_queries;
CREATE TRIGGER trg_sync_student_query_answered_at
  BEFORE INSERT OR UPDATE OF status ON public.student_queries
  FOR EACH ROW EXECUTE FUNCTION public.sync_student_query_answered_at();

-- 2. Automatic 15-day purge for answered queries
CREATE OR REPLACE FUNCTION public.cleanup_expired_answered_queries()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_deleted integer := 0;
BEGIN
  DELETE FROM public.student_queries
  WHERE status = 'answered'
    AND COALESCE(answered_at, last_reply_at, updated_at, created_at) <= now() - interval '15 days';

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END;
$$;

REVOKE ALL ON FUNCTION public.cleanup_expired_answered_queries() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cleanup_expired_answered_queries() TO authenticated, service_role;

-- Opportunistic DB cleanup whenever a new query is created
CREATE OR REPLACE FUNCTION public.run_cleanup_expired_queries_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  PERFORM public.cleanup_expired_answered_queries();
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'cleanup_expired_answered_queries trigger failed: %', SQLERRM;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cleanup_expired_queries_on_insert ON public.student_queries;
CREATE TRIGGER trg_cleanup_expired_queries_on_insert
  AFTER INSERT ON public.student_queries
  FOR EACH STATEMENT EXECUTE FUNCTION public.run_cleanup_expired_queries_trigger();

-- 3. Notify Faculty Mentors & T&P/Admin whenever a student submits a new query
CREATE OR REPLACE FUNCTION public.notify_on_student_query_created()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_student_name text;
  v_student_dept text;
  v_recipient record;
  v_recipient_ids uuid[] := ARRAY[]::uuid[];
  v_rid uuid;
  v_title text;
  v_body text;
BEGIN
  BEGIN
    SELECT
      COALESCE(NULLIF(trim(p.full_name), ''), 'A student'),
      COALESCE(NULLIF(trim(NEW.student_branch), ''), NULLIF(trim(p.branch), ''), NULLIF(trim(p.department), ''), '')
    INTO v_student_name, v_student_dept
    FROM public.profiles p
    WHERE p.id = NEW.student_id
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_student_name := 'A student';
    v_student_dept := COALESCE(NEW.student_branch, '');
  END;

  v_student_name := COALESCE(v_student_name, 'A student');
  v_student_dept := public.normalize_branch_text(v_student_dept);

  v_title := 'New Student Query · ' || COALESCE(NULLIF(trim(NEW.category), ''), 'General');
  v_body := v_student_name ||
    CASE WHEN NULLIF(trim(COALESCE(NEW.company_name, '')), '') IS NOT NULL
      THEN ' (' || trim(NEW.company_name) || ')'
      ELSE ''
    END ||
    ': ' || LEFT(COALESCE(NEW.question, ''), 120);

  -- Always notify active T&P Officers & Admins
  FOR v_recipient IN
    SELECT DISTINCT p.id AS uid
    FROM public.profiles p
    WHERE LOWER(COALESCE(p.role::text, '')) IN ('tnp', 'tp_officer', 'admin')
      AND COALESCE(p.is_active, true) = true
      AND p.id <> NEW.student_id
  LOOP
    IF v_recipient.uid IS NOT NULL AND NOT (v_recipient.uid = ANY(v_recipient_ids)) THEN
      v_recipient_ids := array_append(v_recipient_ids, v_recipient.uid);
    END IF;
  END LOOP;

  -- Notify matching branch faculty mentors (or unassigned-branch faculty)
  BEGIN
    FOR v_recipient IN
      SELECT DISTINCT p.id AS uid
      FROM public.profiles p
      LEFT JOIN public.faculty_details fd ON fd.user_id = p.id
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND p.id <> NEW.student_id
        AND (
          v_student_dept = ''
          OR public.normalize_branch_text(COALESCE(NULLIF(trim(fd.department), ''), NULLIF(trim(p.department), ''), p.branch, '')) IN ('', v_student_dept)
        )
    LOOP
      IF v_recipient.uid IS NOT NULL AND NOT (v_recipient.uid = ANY(v_recipient_ids)) THEN
        v_recipient_ids := array_append(v_recipient_ids, v_recipient.uid);
      END IF;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    FOR v_recipient IN
      SELECT DISTINCT p.id AS uid
      FROM public.profiles p
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND p.id <> NEW.student_id
    LOOP
      IF v_recipient.uid IS NOT NULL AND NOT (v_recipient.uid = ANY(v_recipient_ids)) THEN
        v_recipient_ids := array_append(v_recipient_ids, v_recipient.uid);
      END IF;
    END LOOP;
  END;

  -- Ensure at least active faculty are notified if branch filter matched none
  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = ANY(v_recipient_ids)
      AND LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
  ) THEN
    FOR v_recipient IN
      SELECT DISTINCT p.id AS uid
      FROM public.profiles p
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND p.id <> NEW.student_id
    LOOP
      IF v_recipient.uid IS NOT NULL AND NOT (v_recipient.uid = ANY(v_recipient_ids)) THEN
        v_recipient_ids := array_append(v_recipient_ids, v_recipient.uid);
      END IF;
    END LOOP;
  END IF;

  FOREACH v_rid IN ARRAY v_recipient_ids LOOP
    BEGIN
      PERFORM public.create_user_notification(
        v_rid,
        v_title,
        v_body,
        'query',
        NULL,
        NEW.notice_id,
        NEW.id,
        NULL
      );
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'notify_on_student_query_created failed for %: %', v_rid, SQLERRM;
    END;
  END LOOP;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_student_query_created ON public.student_queries;
CREATE TRIGGER on_student_query_created
  AFTER INSERT ON public.student_queries
  FOR EACH ROW EXECUTE FUNCTION public.notify_on_student_query_created();

-- 4. Update reply trigger so Faculty/T&P replies set answered_at and label sender role accurately
CREATE OR REPLACE FUNCTION public.notify_on_student_query_reply()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_query public.student_queries%ROWTYPE;
  v_role text := LOWER(TRIM(COALESCE(NEW.sender_role, '')));
  v_is_staff boolean;
  v_title text;
  v_recipient record;
BEGIN
  SELECT * INTO v_query FROM public.student_queries WHERE id = NEW.query_id;
  IF NOT FOUND THEN
    RETURN NEW;
  END IF;

  v_is_staff := v_role IN ('tnp', 'tp_officer', 'admin', 'faculty', 'faculty_mentor');

  IF v_is_staff THEN
    UPDATE public.student_queries
    SET
      status = CASE WHEN status = 'closed' THEN 'closed' ELSE 'answered' END,
      answered_at = CASE WHEN status = 'closed' THEN answered_at ELSE COALESCE(answered_at, now()) END,
      has_unread_reply = true,
      is_read_by_tp = true,
      last_reply_at = now(),
      updated_at = now()
    WHERE id = NEW.query_id;

    v_title := CASE
      WHEN v_role IN ('faculty', 'faculty_mentor') THEN 'Faculty Mentor replied to your query'
      ELSE 'T&P Cell replied to your query'
    END;

    PERFORM public.create_user_notification(
      v_query.student_id,
      v_title,
      COALESCE(NULLIF(TRIM(v_query.company_name), ''), v_query.category) || ': ' || LEFT(NEW.message, 120),
      'query',
      NULL,
      v_query.notice_id,
      v_query.id,
      NULL
    );
  ELSE
    UPDATE public.student_queries
    SET
      status = CASE WHEN status = 'closed' THEN 'open' ELSE status END,
      answered_at = CASE WHEN status = 'closed' THEN NULL ELSE answered_at END,
      is_read_by_tp = false,
      last_reply_at = now(),
      updated_at = now()
    WHERE id = NEW.query_id;

    -- Notify Faculty & T&P on follow-up message from student
    FOR v_recipient IN
      SELECT DISTINCT p.id AS uid
      FROM public.profiles p
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('tnp', 'tp_officer', 'admin', 'faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND p.id <> v_query.student_id
    LOOP
      BEGIN
        PERFORM public.create_user_notification(
          v_recipient.uid,
          'Student Follow-up · ' || COALESCE(NULLIF(TRIM(v_query.category), ''), 'General'),
          COALESCE(NULLIF(TRIM(v_query.company_name), ''), v_query.category) || ': ' || LEFT(NEW.message, 120),
          'query',
          NULL,
          v_query.notice_id,
          v_query.id,
          NULL
        );
      EXCEPTION WHEN OTHERS THEN
        NULL;
      END;
    END LOOP;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_student_query_reply ON public.student_query_replies;
CREATE TRIGGER on_student_query_reply
  AFTER INSERT ON public.student_query_replies
  FOR EACH ROW EXECUTE FUNCTION public.notify_on_student_query_reply();

-- 5. Update get_tp_dashboard_summary to exclude expired answered queries (> 15d)
CREATE OR REPLACE FUNCTION public.get_tp_dashboard_summary()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
DECLARE
  v_role text := LOWER(TRIM(COALESCE(public.current_role_of_user(), '')));
  v_active_opps integer := 0;
  v_new_notices integer := 0;
  v_upcoming_drives integer := 0;
  v_closing_soon integer := 0;
  v_pending_nocs integer := 0;
  v_pending_doc_nocs integer := 0;
  v_unanswered_queries integer := 0;
  v_active_faqs integer := 0;
BEGIN
  IF v_role NOT IN ('tnp', 'tp_officer', 'admin', 'faculty', 'faculty_mentor') THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  SELECT
    COUNT(*) FILTER (WHERE status IN ('open', 'upcoming'))::int,
    COUNT(*) FILTER (WHERE status IN ('open', 'upcoming') AND created_at >= now() - interval '48 hours')::int,
    COUNT(*) FILTER (WHERE status = 'upcoming' OR (status = 'open' AND recruitment_date IS NOT NULL AND recruitment_date >= now()))::int,
    COUNT(*) FILTER (WHERE status = 'open' AND application_deadline IS NOT NULL AND application_deadline >= now() AND application_deadline <= now() + interval '72 hours')::int
  INTO v_active_opps, v_new_notices, v_upcoming_drives, v_closing_soon
  FROM public.placement_notices;

  SELECT COUNT(*)::int INTO v_pending_nocs
  FROM public.noc_requests
  WHERE status = 'pending';

  SELECT COUNT(*)::int INTO v_pending_doc_nocs
  FROM public.internship_documents
  WHERE LOWER(COALESCE(doc_type, '')) = 'noc'
    AND LOWER(COALESCE(faculty_status, 'pending')) = 'pending';

  SELECT COUNT(*)::int INTO v_unanswered_queries
  FROM public.student_queries
  WHERE (status = 'open' OR (status <> 'closed' AND status <> 'answered' AND is_read_by_tp = false))
    AND NOT (
      status = 'answered'
      AND COALESCE(answered_at, last_reply_at, updated_at, created_at) <= now() - interval '15 days'
    );

  SELECT COUNT(*)::int INTO v_active_faqs
  FROM public.tp_faqs
  WHERE is_active = true;

  RETURN jsonb_build_object(
    'active_opportunities', COALESCE(v_active_opps, 0),
    'new_notices', COALESCE(v_new_notices, 0),
    'upcoming_drives', COALESCE(v_upcoming_drives, 0),
    'closing_soon', COALESCE(v_closing_soon, 0),
    'pending_noc_requests', COALESCE(v_pending_nocs, 0) + COALESCE(v_pending_doc_nocs, 0),
    'unanswered_queries', COALESCE(v_unanswered_queries, 0),
    'active_faqs', COALESCE(v_active_faqs, 0)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_tp_dashboard_summary() TO authenticated;

-- 6. Update RLS policies so Faculty Mentors AND T&P Officers/Admins can read, reply,
--    update status, and run 15-day cleanup on student_queries & student_query_replies.
DROP POLICY IF EXISTS "student_queries_read" ON public.student_queries;
CREATE POLICY "student_queries_read" ON public.student_queries
  FOR SELECT TO authenticated
  USING (
    student_id = auth.uid()
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
  );

DROP POLICY IF EXISTS "student_queries_update" ON public.student_queries;
CREATE POLICY "student_queries_update" ON public.student_queries
  FOR UPDATE TO authenticated
  USING (
    student_id = auth.uid()
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
  )
  WITH CHECK (
    student_id = auth.uid()
    OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
  );

DROP POLICY IF EXISTS "student_queries_delete_staff_or_expired" ON public.student_queries;
CREATE POLICY "student_queries_delete_staff_or_expired" ON public.student_queries
  FOR DELETE TO authenticated
  USING (
    public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
    OR (
      student_id = auth.uid()
      AND status = 'answered'
      AND COALESCE(answered_at, last_reply_at, updated_at, created_at) <= now() - interval '15 days'
    )
  );

DROP POLICY IF EXISTS "student_query_replies_read" ON public.student_query_replies;
CREATE POLICY "student_query_replies_read" ON public.student_query_replies
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.student_queries q
      WHERE q.id = query_id
        AND (
          q.student_id = auth.uid()
          OR public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
        )
    )
  );

DROP POLICY IF EXISTS "student_query_replies_insert" ON public.student_query_replies;
CREATE POLICY "student_query_replies_insert" ON public.student_query_replies
  FOR INSERT TO authenticated
  WITH CHECK (
    sender_id = auth.uid()
    AND (
      public.current_role_of_user() IN ('faculty', 'faculty_mentor', 'tnp', 'tp_officer', 'admin')
      OR EXISTS (
        SELECT 1 FROM public.student_queries q
        WHERE q.id = query_id AND q.student_id = auth.uid()
      )
    )
  );

-- 7. Schedule daily pg_cron job if pg_cron extension is available on Supabase
DO $$
DECLARE
  v_job_id bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    BEGIN
      SELECT jobid INTO v_job_id
      FROM cron.job
      WHERE jobname = 'cleanup-expired-answered-queries-daily'
      LIMIT 1;

      IF v_job_id IS NOT NULL THEN
        PERFORM cron.unschedule(v_job_id);
      END IF;

      PERFORM cron.schedule(
        'cleanup-expired-answered-queries-daily',
        '0 2 * * *',
        'SELECT public.cleanup_expired_answered_queries();'
      );
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE 'Could not schedule pg_cron job for answered query cleanup: %', SQLERRM;
    END;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
