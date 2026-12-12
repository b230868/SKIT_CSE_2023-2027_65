-- Notify faculty mentors on every newly applied internship (trigger + RPC)
-- while keeping the student confirmation notification intact and avoiding duplicates.

CREATE OR REPLACE FUNCTION public.normalize_branch_text(p_raw text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  v_clean text;
BEGIN
  v_clean := lower(trim(COALESCE(p_raw, '')));
  v_clean := regexp_replace(v_clean, '\s+', ' ', 'g');
  v_clean := trim(regexp_replace(v_clean, '^(b\.?\s*tech|b\.?\s*e\.?|m\.?\s*tech)\s+', '', 'i'));

  RETURN CASE v_clean
    WHEN 'cs' THEN 'cse'
    WHEN 'computer science' THEN 'cse'
    WHEN 'computer science & engineering' THEN 'cse'
    WHEN 'computer science and engineering' THEN 'cse'
    WHEN 'information technology' THEN 'it'
    WHEN 'internet of things' THEN 'iot'
    WHEN 'ce' THEN 'civil'
    WHEN 'civil engineering' THEN 'civil'
    WHEN 'me' THEN 'mechanical'
    WHEN 'mech' THEN 'mechanical'
    WHEN 'mechanical engineering' THEN 'mechanical'
    WHEN 'ee' THEN 'electrical'
    WHEN 'electrical engineering' THEN 'electrical'
    WHEN 'ec' THEN 'ece'
    WHEN 'electronics' THEN 'ece'
    WHEN 'electronics & communication' THEN 'ece'
    WHEN 'electronics and communication engineering' THEN 'ece'
    WHEN 'artificial intelligence' THEN 'ai'
    WHEN 'ai & ds' THEN 'aids'
    WHEN 'data science' THEN 'ds'
    ELSE v_clean
  END;
END;
$$;

CREATE OR REPLACE FUNCTION public.notify_faculty_on_new_internship(
  p_internship_id uuid DEFAULT NULL,
  p_student_id uuid DEFAULT NULL,
  p_title text DEFAULT NULL,
  p_company_name text DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student_id uuid := p_student_id;
  v_student_user_id uuid;
  v_student_table_id uuid;
  v_student_name text;
  v_student_dept text;
  v_title text := NULLIF(trim(COALESCE(p_title, '')), '');
  v_company text := NULLIF(trim(COALESCE(p_company_name, '')), '');
  v_body text;
  v_rec record;
  v_faculty_ids uuid[] := ARRAY[]::uuid[];
  v_fid uuid;
  v_notified_count integer := 0;
  v_already_exists boolean;
BEGIN
  IF p_internship_id IS NOT NULL AND (v_student_id IS NULL OR v_title IS NULL OR v_company IS NULL) THEN
    BEGIN
      SELECT
        i.student_id,
        COALESCE(v_title, NULLIF(trim(COALESCE(to_jsonb(i)->>'title', to_jsonb(i)->>'internship_title', '')), '')),
        COALESCE(v_company, NULLIF(trim(COALESCE(to_jsonb(i)->>'company_name', '')), ''))
      INTO v_student_id, v_title, v_company
      FROM public.internships i
      WHERE i.id = p_internship_id
      LIMIT 1;
    EXCEPTION
      WHEN OTHERS THEN
        NULL;
    END;
  END IF;

  IF v_student_id IS NOT NULL THEN
    v_student_user_id := public.resolve_student_profile_id(v_student_id);
  ELSE
    v_student_user_id := auth.uid();
  END IF;

  BEGIN
    SELECT s.id, NULLIF(trim(COALESCE(s.department, '')), '')
    INTO v_student_table_id, v_student_dept
    FROM public.students s
    WHERE s.id = v_student_id OR s.user_id = v_student_user_id
    LIMIT 1;
  EXCEPTION
    WHEN OTHERS THEN
      v_student_table_id := NULL;
      v_student_dept := NULL;
  END;

  BEGIN
    SELECT
      NULLIF(trim(COALESCE(p.full_name, '')), ''),
      COALESCE(v_student_dept, NULLIF(trim(COALESCE(p.department, '')), ''), NULLIF(trim(COALESCE(p.branch, '')), ''))
    INTO v_student_name, v_student_dept
    FROM public.profiles p
    WHERE p.id = v_student_user_id
    LIMIT 1;
  EXCEPTION
    WHEN OTHERS THEN
      NULL;
  END;

  v_student_name := COALESCE(v_student_name, 'A student');
  v_student_dept := public.normalize_branch_text(v_student_dept);
  v_title := COALESCE(v_title, 'an internship');
  v_body := v_student_name || ' applied for ' || v_title ||
    CASE WHEN v_company IS NOT NULL THEN ' at ' || v_company ELSE '' END ||
    ' and requires review.';

  -- 1. Mentors explicitly assigned to this student
  BEGIN
    FOR v_rec IN
      SELECT DISTINCT fma.mentor_id AS fid
      FROM public.faculty_mentor_assignments fma
      WHERE fma.mentor_id IS NOT NULL
        AND (
          fma.student_id = v_student_id
          OR fma.student_id = v_student_user_id
          OR (v_student_table_id IS NOT NULL AND fma.student_id = v_student_table_id)
        )
    LOOP
      IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
        v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
      END IF;
    END LOOP;
  EXCEPTION
    WHEN OTHERS THEN
      NULL;
  END;

  -- 2. Faculty mentors whose department/branch matches the student's department
  --    (plus faculty whose department is unset/open, or all faculty if student dept is empty)
  BEGIN
    FOR v_rec IN
      SELECT DISTINCT p.id AS fid
      FROM public.profiles p
      LEFT JOIN public.faculty_details fd ON fd.user_id = p.id
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND (
          v_student_dept = ''
          OR public.normalize_branch_text(COALESCE(NULLIF(trim(fd.department), ''), NULLIF(trim(p.department), ''), p.branch, '')) IN ('', v_student_dept)
        )
    LOOP
      IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
        v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
      END IF;
    END LOOP;
  EXCEPTION
    WHEN OTHERS THEN
      -- Fallback when faculty_details does not exist
      FOR v_rec IN
        SELECT DISTINCT p.id AS fid
        FROM public.profiles p
        WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
          AND COALESCE(p.is_active, true) = true
          AND (
            v_student_dept = ''
            OR public.normalize_branch_text(COALESCE(NULLIF(trim(p.department), ''), p.branch, '')) IN ('', v_student_dept)
          )
      LOOP
        IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
          v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
        END IF;
      END LOOP;
  END;

  -- 3. Fallback: if no faculty matched above, notify all active faculty mentors
  IF COALESCE(array_length(v_faculty_ids, 1), 0) = 0 THEN
    FOR v_rec IN
      SELECT DISTINCT p.id AS fid
      FROM public.profiles p
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
    LOOP
      IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
        v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
      END IF;
    END LOOP;
  END IF;

  IF COALESCE(array_length(v_faculty_ids, 1), 0) = 0 THEN
    RETURN 0;
  END IF;

  FOREACH v_fid IN ARRAY v_faculty_ids
  LOOP
    v_already_exists := false;
    IF p_internship_id IS NOT NULL THEN
      BEGIN
        EXECUTE format(
          'SELECT EXISTS (SELECT 1 FROM public.notifications n WHERE (%s) AND (%s) AND n.title = $2)',
          CASE
            WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='user_id')
             AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='recipient_id')
              THEN 'n.user_id = $1 OR n.recipient_id = $1'
            WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='recipient_id')
              THEN 'n.recipient_id = $1'
            ELSE 'n.user_id = $1'
          END,
          CASE
            WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='internship_id')
             AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='reference_id')
              THEN 'n.internship_id = $3 OR n.reference_id = $3'
            WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='notifications' AND column_name='reference_id')
              THEN 'n.reference_id = $3'
            ELSE 'n.internship_id = $3'
          END
        )
        INTO v_already_exists
        USING v_fid, 'New Internship Application', p_internship_id;
      EXCEPTION
        WHEN OTHERS THEN
          v_already_exists := false;
      END;
    END IF;

    IF NOT v_already_exists THEN
      PERFORM public.create_user_notification(
        v_fid,
        'New Internship Application',
        v_body,
        'application',
        p_internship_id,
        NULL,
        NULL,
        NULL
      );
      v_notified_count := v_notified_count + 1;
    END IF;
  END LOOP;

  RETURN v_notified_count;
END;
$$;

REVOKE ALL ON FUNCTION public.notify_faculty_on_new_internship(uuid, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.notify_faculty_on_new_internship(uuid, uuid, text, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.notify_on_internship_submitted()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row jsonb;
  v_title text;
  v_company text;
BEGIN
  v_row := to_jsonb(NEW);
  v_title := COALESCE(
    NULLIF(trim(v_row->>'title'), ''),
    NULLIF(trim(v_row->>'internship_title'), ''),
    'the internship'
  );
  v_company := NULLIF(trim(v_row->>'company_name'), '');

  BEGIN
    PERFORM public.create_user_notification(
      NEW.student_id,
      'Application received',
      'Your application for ' || v_title ||
        CASE WHEN v_company IS NOT NULL THEN ' at ' || v_company ELSE '' END ||
        ' was submitted.',
      'application',
      NEW.id,
      NULL,
      NULL,
      NULL
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'notify_on_internship_submitted student notice failed: %', SQLERRM;
  END;

  BEGIN
    PERFORM public.notify_faculty_on_new_internship(
      NEW.id,
      NEW.student_id,
      v_title,
      v_company
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'notify_on_internship_submitted faculty notice failed: %', SQLERRM;
  END;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.internships') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_internship_submitted ON public.internships;
    CREATE TRIGGER on_internship_submitted
      AFTER INSERT ON public.internships
      FOR EACH ROW
      EXECUTE FUNCTION public.notify_on_internship_submitted();
  END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
