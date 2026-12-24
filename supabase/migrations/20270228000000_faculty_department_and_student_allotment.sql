-- Enforce faculty department registration, sync faculty_details, prevent
-- cross-department student-to-faculty allotment, and auto-allot internships to
-- matching-department faculty mentors only.

-- 1. Helper: normalize_branch_text + resolve user's department across tables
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
    WHEN 'ai & ds' THEN 'aids'
    WHEN 'ai and ds' THEN 'aids'
    WHEN 'artificial intelligence & data science' THEN 'aids'
    WHEN 'artificial intelligence and data science' THEN 'aids'
    WHEN 'artificial intelligence' THEN 'ai'
    WHEN 'data science' THEN 'ds'
    ELSE v_clean
  END;
END;
$$;

CREATE OR REPLACE FUNCTION public.resolve_department_for_user(p_user_or_student_id uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dept text;
  v_uid uuid;
BEGIN
  IF p_user_or_student_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- Check if ID is a students.id or students.user_id
  BEGIN
    SELECT s.user_id, NULLIF(trim(s.department), '')
    INTO v_uid, v_dept
    FROM public.students s
    WHERE s.id = p_user_or_student_id OR s.user_id = p_user_or_student_id
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_uid := NULL;
    v_dept := NULL;
  END;

  IF v_dept IS NOT NULL THEN
    RETURN v_dept;
  END IF;

  v_uid := COALESCE(v_uid, p_user_or_student_id);

  -- Check faculty_details
  BEGIN
    SELECT NULLIF(trim(fd.department), '')
    INTO v_dept
    FROM public.faculty_details fd
    WHERE fd.user_id = v_uid
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_dept := NULL;
  END;

  IF v_dept IS NOT NULL THEN
    RETURN v_dept;
  END IF;

  -- Check profiles
  BEGIN
    SELECT COALESCE(NULLIF(trim(p.department), ''), NULLIF(trim(p.branch), ''))
    INTO v_dept
    FROM public.profiles p
    WHERE p.id = v_uid
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_dept := NULL;
  END;

  RETURN v_dept;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_department_for_user(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_department_for_user(uuid) TO authenticated, service_role;

-- 2. Update handle_new_user() so Faculty & Student department metadata are saved
--    faithfully into profiles, students, and faculty_details (no blind CSE default for faculty).
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  v_name text;
  v_role_raw text;
  v_role_normalized text;
  v_enrollment text;
  v_dept text;
  v_phone text;
BEGIN
  v_name := COALESCE(
    NULLIF(TRIM(NEW.raw_user_meta_data->>'full_name'), ''),
    NULLIF(TRIM(NEW.raw_user_meta_data->>'name'), ''),
    'User'
  );

  v_role_raw := LOWER(TRIM(COALESCE(
    NEW.raw_app_meta_data->>'role',
    NEW.raw_user_meta_data->>'role',
    'student'
  )));

  IF v_role_raw IN ('faculty', 'faculty_mentor', 'facultymentor') THEN
    v_role_normalized := 'faculty_mentor';
  ELSIF v_role_raw IN ('tnp', 'tp_officer', 'tpofficer') THEN
    v_role_normalized := 'tp_officer';
  ELSIF v_role_raw IN ('industry', 'industry_supervisor') THEN
    v_role_normalized := 'industry_supervisor';
  ELSIF v_role_raw = 'admin' THEN
    v_role_normalized := 'admin';
  ELSE
    v_role_normalized := 'student';
  END IF;

  v_enrollment := NULLIF(TRIM(COALESCE(
    NEW.raw_user_meta_data->>'enrollment_no',
    NEW.raw_user_meta_data->>'roll_number',
    ''
  )), '');

  v_dept := NULLIF(TRIM(COALESCE(
    NEW.raw_user_meta_data->>'department',
    NEW.raw_user_meta_data->>'branch',
    ''
  )), '');

  v_phone := NULLIF(TRIM(COALESCE(
    NEW.raw_user_meta_data->>'phone',
    NEW.raw_user_meta_data->>'phone_number',
    ''
  )), '');

  BEGIN
    INSERT INTO public.profiles (
      id, full_name, email, role, enrollment_no, branch, department, phone, phone_number, is_active, created_at, updated_at
    ) VALUES (
      NEW.id,
      v_name,
      COALESCE(NEW.email, ''),
      v_role_normalized::public.app_role,
      v_enrollment,
      v_dept,
      v_dept,
      v_phone,
      v_phone,
      true,
      now(),
      now()
    )
    ON CONFLICT (id) DO UPDATE SET
      full_name = EXCLUDED.full_name,
      email = COALESCE(NULLIF(EXCLUDED.email, ''), public.profiles.email),
      enrollment_no = COALESCE(EXCLUDED.enrollment_no, public.profiles.enrollment_no),
      branch = COALESCE(EXCLUDED.branch, public.profiles.branch),
      department = COALESCE(EXCLUDED.department, public.profiles.department),
      phone = COALESCE(EXCLUDED.phone, public.profiles.phone),
      phone_number = COALESCE(EXCLUDED.phone_number, public.profiles.phone_number),
      updated_at = now();
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'handle_new_user profiles insert failed: %', SQLERRM;
  END;

  IF v_role_normalized = 'student' AND to_regclass('public.students') IS NOT NULL THEN
    BEGIN
      INSERT INTO public.students (user_id, roll_number, department, created_at, updated_at)
      VALUES (
        NEW.id,
        COALESCE(v_enrollment, 'ENR-' || SUBSTRING(NEW.id::text, 1, 8)),
        COALESCE(v_dept, 'CSE'),
        now(),
        now()
      )
      ON CONFLICT (user_id) DO UPDATE SET
        roll_number = COALESCE(NULLIF(public.students.roll_number, ''), EXCLUDED.roll_number),
        department = COALESCE(NULLIF(trim(public.students.department), ''), EXCLUDED.department),
        updated_at = now();
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'handle_new_user students insert failed: %', SQLERRM;
    END;
  END IF;

  IF v_role_normalized = 'faculty_mentor' AND v_dept IS NOT NULL AND to_regclass('public.faculty_details') IS NOT NULL THEN
    BEGIN
      INSERT INTO public.faculty_details (user_id, department, created_at, updated_at)
      VALUES (NEW.id, v_dept, now(), now())
      ON CONFLICT (user_id) DO UPDATE SET
        department = COALESCE(EXCLUDED.department, public.faculty_details.department),
        updated_at = now();
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'handle_new_user faculty_details insert failed: %', SQLERRM;
    END;
  END IF;

  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- 3. Backfill faculty_details from profiles where faculty profiles already specify branch/department
DO $$
BEGIN
  IF to_regclass('public.faculty_details') IS NOT NULL THEN
    INSERT INTO public.faculty_details (user_id, department, created_at, updated_at)
    SELECT
      p.id,
      COALESCE(NULLIF(trim(p.department), ''), NULLIF(trim(p.branch), '')),
      now(),
      now()
    FROM public.profiles p
    WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
      AND COALESCE(NULLIF(trim(p.department), ''), NULLIF(trim(p.branch), '')) IS NOT NULL
    ON CONFLICT (user_id) DO UPDATE SET
      department = COALESCE(
        NULLIF(trim(public.faculty_details.department), ''),
        EXCLUDED.department
      ),
      updated_at = now();
  END IF;
END $$;

-- 4. Clean up any existing cross-department mentor allotments (e.g. CSE student allotted to ME faculty)
DO $$
BEGIN
  IF to_regclass('public.faculty_mentor_assignments') IS NOT NULL THEN
    DELETE FROM public.faculty_mentor_assignments fma
    WHERE public.normalize_branch_text(public.resolve_department_for_user(fma.student_id)) <> ''
      AND (
        public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id)) = ''
        OR public.normalize_branch_text(public.resolve_department_for_user(fma.student_id))
           <> public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id))
      );
  END IF;
END $$;

-- 5. Enforce department match on faculty_mentor_assignments BEFORE INSERT OR UPDATE
CREATE OR REPLACE FUNCTION public.enforce_department_mentor_match()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_mentor_role text;
  v_student_dept_raw text;
  v_mentor_dept_raw text;
  v_student_dept text;
  v_mentor_dept text;
BEGIN
  SELECT LOWER(COALESCE(p.role::text, ''))
  INTO v_mentor_role
  FROM public.profiles p
  WHERE p.id = NEW.mentor_id
  LIMIT 1;

  IF v_mentor_role NOT IN ('faculty', 'faculty_mentor') THEN
    RAISE EXCEPTION 'Selected mentor must have a Faculty Mentor role' USING ERRCODE = '23514';
  END IF;

  v_student_dept_raw := public.resolve_department_for_user(NEW.student_id);
  v_mentor_dept_raw := public.resolve_department_for_user(NEW.mentor_id);

  v_student_dept := public.normalize_branch_text(v_student_dept_raw);
  v_mentor_dept := public.normalize_branch_text(v_mentor_dept_raw);

  IF v_mentor_dept = '' THEN
    RAISE EXCEPTION 'Faculty mentor must have a department assigned before student allotment'
      USING ERRCODE = '23514';
  END IF;

  IF v_student_dept <> '' AND v_student_dept <> v_mentor_dept THEN
    RAISE EXCEPTION 'Cannot allot student from % department to faculty mentor from % department',
      COALESCE(v_student_dept_raw, 'unknown'),
      COALESCE(v_mentor_dept_raw, 'unknown')
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.faculty_mentor_assignments') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_enforce_department_mentor_match ON public.faculty_mentor_assignments;
    CREATE TRIGGER trg_enforce_department_mentor_match
      BEFORE INSERT OR UPDATE ON public.faculty_mentor_assignments
      FOR EACH ROW EXECUTE FUNCTION public.enforce_department_mentor_match();
  END IF;
END $$;

-- 6. Auto-allot a student to a matching-department faculty mentor (load-balanced)
CREATE OR REPLACE FUNCTION public.allot_student_to_department_faculty(p_student_or_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student_row_id uuid;
  v_user_id uuid;
  v_student_dept_raw text;
  v_student_dept text;
  v_existing_mentor_id uuid;
  v_mentor_id uuid;
  v_enrollment text;
BEGIN
  IF p_student_or_user_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT s.id, s.user_id, NULLIF(trim(s.department), '')
  INTO v_student_row_id, v_user_id, v_student_dept_raw
  FROM public.students s
  WHERE s.id = p_student_or_user_id OR s.user_id = p_student_or_user_id
  LIMIT 1;

  v_user_id := COALESCE(v_user_id, p_student_or_user_id);

  IF v_student_dept_raw IS NULL THEN
    SELECT
      COALESCE(NULLIF(trim(p.department), ''), NULLIF(trim(p.branch), '')),
      NULLIF(trim(p.enrollment_no), '')
    INTO v_student_dept_raw, v_enrollment
    FROM public.profiles p
    WHERE p.id = v_user_id
    LIMIT 1;
  END IF;

  IF v_student_row_id IS NULL THEN
    INSERT INTO public.students (user_id, roll_number, department, created_at, updated_at)
    VALUES (
      v_user_id,
      COALESCE(v_enrollment, 'ENR-' || SUBSTRING(v_user_id::text, 1, 8)),
      COALESCE(v_student_dept_raw, 'CSE'),
      now(),
      now()
    )
    ON CONFLICT (user_id) DO UPDATE SET
      department = COALESCE(NULLIF(trim(public.students.department), ''), EXCLUDED.department),
      updated_at = now()
    RETURNING id, NULLIF(trim(department), '') INTO v_student_row_id, v_student_dept_raw;
  END IF;

  v_student_dept := public.normalize_branch_text(v_student_dept_raw);
  IF v_student_row_id IS NULL OR v_student_dept = '' THEN
    RETURN NULL;
  END IF;

  -- Remove any mismatched-department mentor assignments for this student
  DELETE FROM public.faculty_mentor_assignments fma
  WHERE fma.student_id = v_student_row_id
    AND (
      public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id)) = ''
      OR public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id)) <> v_student_dept
    );

  -- Reuse existing same-department mentor if already allotted
  SELECT fma.mentor_id
  INTO v_existing_mentor_id
  FROM public.faculty_mentor_assignments fma
  JOIN public.profiles p ON p.id = fma.mentor_id
  WHERE fma.student_id = v_student_row_id
    AND COALESCE(p.is_active, true) = true
    AND public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id)) = v_student_dept
  LIMIT 1;

  IF v_existing_mentor_id IS NOT NULL THEN
    RETURN v_existing_mentor_id;
  END IF;

  -- Choose active faculty mentor in the exact same department with the fewest mentees
  SELECT p.id
  INTO v_mentor_id
  FROM public.profiles p
  LEFT JOIN public.faculty_details fd ON fd.user_id = p.id
  LEFT JOIN public.faculty_mentor_assignments fma ON fma.mentor_id = p.id
  WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
    AND COALESCE(p.is_active, true) = true
    AND public.normalize_branch_text(
      COALESCE(NULLIF(trim(fd.department), ''), NULLIF(trim(p.department), ''), p.branch, '')
    ) = v_student_dept
  GROUP BY p.id, p.created_at
  ORDER BY COUNT(fma.id) ASC, p.created_at ASC, p.id ASC
  LIMIT 1;

  IF v_mentor_id IS NOT NULL THEN
    INSERT INTO public.faculty_mentor_assignments (student_id, mentor_id)
    VALUES (v_student_row_id, v_mentor_id)
    ON CONFLICT (student_id, mentor_id) DO NOTHING;
  END IF;

  RETURN v_mentor_id;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'allot_student_to_department_faculty failed: %', SQLERRM;
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.allot_student_to_department_faculty(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.allot_student_to_department_faculty(uuid) TO authenticated, service_role;

-- 7. T&P / Admin RPCs to manually allot or bulk auto-allot students strictly within department
CREATE OR REPLACE FUNCTION public.allot_mentor_to_student(
  p_student_or_user_id uuid,
  p_mentor_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text := LOWER(TRIM(COALESCE(public.current_role_of_user(), '')));
  v_student_row_id uuid;
  v_student_dept text;
  v_mentor_dept text;
BEGIN
  IF v_role NOT IN ('tnp', 'tp_officer', 'admin') THEN
    RAISE EXCEPTION 'Only T&P officers and administrators can allot mentors' USING ERRCODE = '42501';
  END IF;

  SELECT s.id INTO v_student_row_id
  FROM public.students s
  WHERE s.id = p_student_or_user_id OR s.user_id = p_student_or_user_id
  LIMIT 1;

  IF v_student_row_id IS NULL THEN
    PERFORM public.allot_student_to_department_faculty(p_student_or_user_id);
    SELECT s.id INTO v_student_row_id
    FROM public.students s
    WHERE s.id = p_student_or_user_id OR s.user_id = p_student_or_user_id
    LIMIT 1;
  END IF;

  IF v_student_row_id IS NULL THEN
    RAISE EXCEPTION 'Student record not found';
  END IF;

  v_student_dept := public.normalize_branch_text(public.resolve_department_for_user(v_student_row_id));
  v_mentor_dept := public.normalize_branch_text(public.resolve_department_for_user(p_mentor_id));

  IF v_mentor_dept = '' THEN
    RAISE EXCEPTION 'Selected faculty mentor does not have a department assigned';
  END IF;

  IF v_student_dept <> '' AND v_student_dept <> v_mentor_dept THEN
    RAISE EXCEPTION 'Cannot allot student from % to faculty mentor in %',
      public.resolve_department_for_user(v_student_row_id),
      public.resolve_department_for_user(p_mentor_id)
      USING ERRCODE = '23514';
  END IF;

  DELETE FROM public.faculty_mentor_assignments WHERE student_id = v_student_row_id;

  INSERT INTO public.faculty_mentor_assignments (student_id, mentor_id)
  VALUES (v_student_row_id, p_mentor_id)
  ON CONFLICT (student_id, mentor_id) DO NOTHING;

  RETURN p_mentor_id;
END;
$$;

REVOKE ALL ON FUNCTION public.allot_mentor_to_student(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.allot_mentor_to_student(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.auto_allot_unassigned_students()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text := LOWER(TRIM(COALESCE(public.current_role_of_user(), '')));
  v_rec record;
  v_assigned uuid;
  v_count integer := 0;
BEGIN
  IF v_role NOT IN ('tnp', 'tp_officer', 'admin') THEN
    RAISE EXCEPTION 'Only T&P officers and administrators can auto-allot mentors' USING ERRCODE = '42501';
  END IF;

  FOR v_rec IN
    SELECT DISTINCT p.id AS uid
    FROM public.profiles p
    WHERE LOWER(COALESCE(p.role::text, '')) = 'student'
      AND COALESCE(p.is_active, true) = true
  LOOP
    v_assigned := public.allot_student_to_department_faculty(v_rec.uid);
    IF v_assigned IS NOT NULL THEN
      v_count := v_count + 1;
    END IF;
  END LOOP;

  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.auto_allot_unassigned_students() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.auto_allot_unassigned_students() TO authenticated, service_role;

-- 8. Sync when a faculty mentor updates their department
CREATE OR REPLACE FUNCTION public.sync_allotments_on_faculty_dept_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dept text;
  v_rec record;
BEGIN
  v_dept := public.normalize_branch_text(NEW.department);

  -- Remove any existing assignments that no longer match this faculty member's department
  DELETE FROM public.faculty_mentor_assignments fma
  WHERE fma.mentor_id = NEW.user_id
    AND (
      v_dept = ''
      OR public.normalize_branch_text(public.resolve_department_for_user(fma.student_id)) <> v_dept
    );

  -- Automatically allot unassigned students from this faculty mentor's department
  IF v_dept <> '' THEN
    FOR v_rec IN
      SELECT s.id AS sid
      FROM public.students s
      WHERE public.normalize_branch_text(s.department) = v_dept
        AND NOT EXISTS (
          SELECT 1 FROM public.faculty_mentor_assignments fma
          WHERE fma.student_id = s.id
        )
    LOOP
      PERFORM public.allot_student_to_department_faculty(v_rec.sid);
    END LOOP;
  END IF;

  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.faculty_details') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_sync_allotments_on_faculty_dept_change ON public.faculty_details;
    CREATE TRIGGER trg_sync_allotments_on_faculty_dept_change
      AFTER INSERT OR UPDATE OF department ON public.faculty_details
      FOR EACH ROW EXECUTE FUNCTION public.sync_allotments_on_faculty_dept_change();
  END IF;
END $$;

-- 9. Fix notify_faculty_on_new_internship: auto-allot student to same-department mentor
--    and NEVER notify faculty from other departments (e.g. ME faculty for CSE student).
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
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  IF v_student_id IS NOT NULL THEN
    v_student_user_id := public.resolve_student_profile_id(v_student_id);
  ELSE
    v_student_user_id := auth.uid();
  END IF;

  BEGIN
    SELECT s.id, NULLIF(trim(s.department), '')
    INTO v_student_table_id, v_student_dept
    FROM public.students s
    WHERE s.id = v_student_id OR s.user_id = v_student_user_id
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_student_table_id := NULL;
    v_student_dept := NULL;
  END;

  BEGIN
    SELECT
      COALESCE(NULLIF(trim(p.full_name), ''), NULLIF(trim(p.email), '')),
      COALESCE(v_student_dept, NULLIF(trim(p.department), ''), NULLIF(trim(p.branch), ''))
    INTO v_student_name, v_student_dept
    FROM public.profiles p
    WHERE p.id = v_student_user_id
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  v_student_name := COALESCE(v_student_name, 'A student');
  v_student_dept := public.normalize_branch_text(v_student_dept);
  v_title := COALESCE(v_title, 'an internship');
  v_body := v_student_name || ' applied for ' || v_title ||
    CASE WHEN v_company IS NOT NULL THEN ' at ' || v_company ELSE '' END ||
    ' and requires review.';

  -- Auto-allot student to an active same-department faculty mentor if unassigned
  IF v_student_user_id IS NOT NULL THEN
    PERFORM public.allot_student_to_department_faculty(v_student_user_id);
  END IF;

  -- 1. Allotted mentor(s) in matching department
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
        AND (
          v_student_dept = ''
          OR public.normalize_branch_text(public.resolve_department_for_user(fma.mentor_id)) = v_student_dept
        )
    LOOP
      IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
        v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
      END IF;
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  -- 2. Other active faculty mentors whose department strictly matches student department
  IF v_student_dept <> '' THEN
    FOR v_rec IN
      SELECT DISTINCT p.id AS fid
      FROM public.profiles p
      LEFT JOIN public.faculty_details fd ON fd.user_id = p.id
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('faculty', 'faculty_mentor')
        AND COALESCE(p.is_active, true) = true
        AND public.normalize_branch_text(
          COALESCE(NULLIF(trim(fd.department), ''), NULLIF(trim(p.department), ''), p.branch, '')
        ) = v_student_dept
    LOOP
      IF v_rec.fid IS NOT NULL AND v_rec.fid <> v_student_user_id AND NOT (v_rec.fid = ANY(v_faculty_ids)) THEN
        v_faculty_ids := array_append(v_faculty_ids, v_rec.fid);
      END IF;
    END LOOP;
  END IF;

  -- 3. If no faculty mentor exists in that department yet, notify T&P / Admin instead of wrong-department faculty
  IF COALESCE(array_length(v_faculty_ids, 1), 0) = 0 THEN
    FOR v_rec IN
      SELECT DISTINCT p.id AS fid
      FROM public.profiles p
      WHERE LOWER(COALESCE(p.role::text, '')) IN ('tnp', 'tp_officer', 'admin')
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
      EXCEPTION WHEN OTHERS THEN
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

-- 10. RLS policies for faculty_details & faculty_mentor_assignments
DO $$
DECLARE
  v_pol record;
BEGIN
  IF to_regclass('public.faculty_details') IS NOT NULL THEN
    ALTER TABLE public.faculty_details ENABLE ROW LEVEL SECURITY;

    DROP POLICY IF EXISTS "Faculty read own details" ON public.faculty_details;
    DROP POLICY IF EXISTS "faculty_details_select" ON public.faculty_details;
    CREATE POLICY "faculty_details_select" ON public.faculty_details
      FOR SELECT TO authenticated
      USING (
        user_id = auth.uid()
        OR public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin')
      );

    DROP POLICY IF EXISTS "faculty_details_upsert_own" ON public.faculty_details;
    CREATE POLICY "faculty_details_upsert_own" ON public.faculty_details
      FOR INSERT TO authenticated
      WITH CHECK (
        user_id = auth.uid()
        OR public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin')
      );

    DROP POLICY IF EXISTS "faculty_details_update_own" ON public.faculty_details;
    CREATE POLICY "faculty_details_update_own" ON public.faculty_details
      FOR UPDATE TO authenticated
      USING (
        user_id = auth.uid()
        OR public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin')
      )
      WITH CHECK (
        user_id = auth.uid()
        OR public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin')
      );

    GRANT SELECT, INSERT, UPDATE ON TABLE public.faculty_details TO authenticated;
  END IF;

  IF to_regclass('public.faculty_mentor_assignments') IS NOT NULL THEN
    ALTER TABLE public.faculty_mentor_assignments ENABLE ROW LEVEL SECURITY;

    -- SECURITY DEFINER check avoids RLS cycle between `students` and `faculty_mentor_assignments`
    EXECUTE $fn$
      CREATE OR REPLACE FUNCTION public.is_current_user_student_record(p_student_id uuid)
      RETURNS boolean
      LANGUAGE sql
      STABLE
      SECURITY DEFINER
      SET search_path = public
      AS $body$
        SELECT p_student_id = auth.uid()
          OR EXISTS (
            SELECT 1 FROM public.students s
            WHERE s.id = p_student_id AND s.user_id = auth.uid()
          );
      $body$;
    $fn$;
    REVOKE ALL ON FUNCTION public.is_current_user_student_record(uuid) FROM PUBLIC;
    GRANT EXECUTE ON FUNCTION public.is_current_user_student_record(uuid) TO authenticated, service_role;

    -- Drop all pre-existing policies on faculty_mentor_assignments to eliminate hidden recursion
    FOR v_pol IN
      SELECT policyname
      FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename = 'faculty_mentor_assignments'
    LOOP
      EXECUTE format('DROP POLICY IF EXISTS %I ON public.faculty_mentor_assignments', v_pol.policyname);
    END LOOP;

    CREATE POLICY "faculty_mentor_assignments_read" ON public.faculty_mentor_assignments
      FOR SELECT TO authenticated
      USING (
        mentor_id = auth.uid()
        OR public.is_current_user_student_record(student_id)
        OR public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin')
      );

    CREATE POLICY "faculty_mentor_assignments_manage" ON public.faculty_mentor_assignments
      FOR ALL TO authenticated
      USING (public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin'))
      WITH CHECK (public.current_role_of_user() IN ('tnp', 'tp_officer', 'admin'));

    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.faculty_mentor_assignments TO authenticated;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
