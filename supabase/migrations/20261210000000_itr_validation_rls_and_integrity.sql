-- Week 1 ITR Backend Reliability, Lifecycle Integrity, Field-Level Permissions, and Strict RLS
-- Aligned against verified live Supabase schema, Flutter repository/validators, and Express/Prisma backend:
--   - Preserves existing constraints (`itrs_internship_id_key`, `itrs_content_or_document`, FKs)
--   - Preserves all 8 pre-existing indexes (no redundant index creation)
--   - Preserves existing triggers (`itrs_set_updated_at`, `on_itr_status_changed`)
--   - Preserves existing functions (`current_role_of_user`, `current_user_role`,
--     `notify_on_itr_status_changed`, `create_user_notification`, `resolve_student_profile_id`, `set_updated_at`)
--   - Preserves all 7 existing ITR rows (2 draft, 5 submitted) without retroactive invalidation

BEGIN;

-- 1. Defense-in-depth: block unauthenticated `anon` access to ITR tables
REVOKE ALL ON TABLE public.itrs FROM anon;
REVOKE ALL ON TABLE public.itr_reviews FROM anon;

-- 2. Authorized industry supervisor check strictly via verified company ID mapping
--    (`industry_users.industry_id = internships.industry_id`) and explicit role.
--    Does NOT match by company name text and does NOT auto-map unmapped accounts.
CREATE OR REPLACE FUNCTION public.is_internship_authorized_for_supervisor(
  target_internship_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT auth.uid() IS NOT NULL
    AND LOWER(COALESCE(public.current_user_role()::text, '')) IN (
      'industry',
      'industry_supervisor'
    )
    AND EXISTS (
      SELECT 1
      FROM public.internships i
      JOIN public.industry_users iu
        ON iu.industry_id = i.industry_id
       AND iu.user_id = auth.uid()
      WHERE i.id = target_internship_id
    );
$$;

REVOKE ALL ON FUNCTION public.is_internship_authorized_for_supervisor(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_internship_authorized_for_supervisor(uuid) TO authenticated;

-- 3. Lifecycle integrity, duplicate-submission prevention, and field-level permissions trigger on public.itrs
CREATE OR REPLACE FUNCTION public.enforce_itr_lifecycle_and_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_internship_student_id uuid;
  v_caller_id uuid := auth.uid();
  -- Inside SECURITY DEFINER, current_user is the function owner (`postgres`), not the HTTP caller.
  -- Inspect JWT claim role + session_user + GUC role to separate PostgREST anon/authenticated
  -- callers from trusted service_role / direct backend (`postgres`/Prisma) database sessions.
  v_jwt_role text := LOWER(COALESCE(
    NULLIF(BTRIM(auth.role()), ''),
    NULLIF(BTRIM(current_setting('request.jwt.claim.role', true)), ''),
    ''
  ));
  v_guc_role text := LOWER(COALESCE(NULLIF(BTRIM(current_setting('role', true)), ''), ''));
  v_session_user text := LOWER(COALESCE(session_user, ''));
  v_is_trusted_backend boolean := (
    v_caller_id IS NULL AND (
      v_jwt_role = 'service_role'
      OR (
        v_session_user NOT IN ('authenticator', 'anon', 'authenticated')
        AND v_jwt_role = ''
        AND v_guc_role IN ('', 'none', 'postgres', 'service_role', 'supabase_admin')
      )
    )
  );
  v_role_raw text := LOWER(COALESCE(public.current_user_role()::text, ''));
  v_is_management boolean := (v_role_raw IN ('tp_officer', 'tnp', 'admin'));
  v_is_assigned_mentor boolean := false;
  v_is_authorized_supervisor boolean := false;
  v_is_authorized_reviewer boolean := false;
  v_is_student_owner boolean := false;
  v_effective_work text;
  v_zip_clean text;
  v_ppt_raw text;
  v_ppt_clean text;
  v_doc_raw text;
  v_doc_clean text;
BEGIN
  IF v_caller_id IS NULL AND NOT v_is_trusted_backend THEN
    RAISE EXCEPTION 'Authentication required to insert or modify ITR records.'
      USING ERRCODE = '42501';
  END IF;

  -- Validate associated internship existence & student ownership parity (all callers)
  IF TG_OP = 'INSERT'
     OR NEW.internship_id IS DISTINCT FROM OLD.internship_id
     OR NEW.student_id IS DISTINCT FROM OLD.student_id THEN
    SELECT i.student_id
      INTO v_internship_student_id
      FROM public.internships i
     WHERE i.id = NEW.internship_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Associated internship (%) does not exist.', NEW.internship_id
        USING ERRCODE = '23503';
    END IF;

    IF v_internship_student_id IS DISTINCT FROM NEW.student_id THEN
      RAISE EXCEPTION 'ITR student (%) does not match internship owner (%).',
        NEW.student_id, v_internship_student_id
        USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Explicit role + relationship checks for authenticated PostgREST sessions
  IF v_caller_id IS NOT NULL THEN
    IF NOT v_is_management THEN
      v_is_assigned_mentor := (
        v_role_raw IN ('faculty_mentor', 'faculty')
        AND EXISTS (
          SELECT 1
          FROM public.faculty_mentor_assignments fma
          WHERE fma.mentor_id = v_caller_id
            AND fma.student_id = NEW.student_id
        )
      );

      v_is_authorized_supervisor := public.is_internship_authorized_for_supervisor(NEW.internship_id);
    END IF;

    v_is_authorized_reviewer := v_is_management OR v_is_assigned_mentor OR v_is_authorized_supervisor;

    -- Explicit student role check (`current_user_role()::text = 'student'`);
    -- prevents arbitrary roles from inheriting student access via current_role_of_user() fallback.
    v_is_student_owner := (
      v_role_raw = 'student'
      AND EXISTS (
        SELECT 1
        FROM public.students s
        WHERE s.id = NEW.student_id
          AND s.user_id = v_caller_id
      )
    );

    IF NOT v_is_authorized_reviewer AND NOT v_is_student_owner THEN
      RAISE EXCEPTION 'Unauthorized: user lacks an authorized student, mentor, supervisor, or management relationship for this ITR.'
        USING ERRCODE = '42501';
    END IF;

    IF TG_OP = 'INSERT' AND NOT v_is_student_owner THEN
      RAISE EXCEPTION 'Only the owning student may create a draft ITR record.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Protect finalized ITR records ('approved' and 'verified') across all callers
  IF TG_OP = 'UPDATE' THEN
    IF OLD.status = 'verified' THEN
      IF NEW.status IS DISTINCT FROM 'verified' THEN
        RAISE EXCEPTION 'Verified ITR submissions are finalized and cannot transition to %.', NEW.status
          USING ERRCODE = '23514';
      END IF;

      IF (NOT v_is_trusted_backend) AND (NOT v_is_management) AND (
        NEW.work_done IS DISTINCT FROM OLD.work_done
        OR NEW.content IS DISTINCT FROM OLD.content
        OR NEW.project_title IS DISTINCT FROM OLD.project_title
        OR NEW.project_description IS DISTINCT FROM OLD.project_description
        OR NEW.technologies_used IS DISTINCT FROM OLD.technologies_used
        OR NEW.key_learnings IS DISTINCT FROM OLD.key_learnings
        OR NEW.challenges_faced IS DISTINCT FROM OLD.challenges_faced
        OR NEW.document_path IS DISTINCT FROM OLD.document_path
        OR NEW.project_zip_path IS DISTINCT FROM OLD.project_zip_path
        OR NEW.presentation_path IS DISTINCT FROM OLD.presentation_path
        OR NEW.project_presentation_path IS DISTINCT FROM OLD.project_presentation_path
        OR NEW.project_ppt_path IS DISTINCT FROM OLD.project_ppt_path
        OR NEW.certificate_url IS DISTINCT FROM OLD.certificate_url
        OR NEW.verified_at IS DISTINCT FROM OLD.verified_at
        OR NEW.reviewer_id IS DISTINCT FROM OLD.reviewer_id
        OR NEW.reviewer_name IS DISTINCT FROM OLD.reviewer_name
        OR NEW.reviewed_at IS DISTINCT FROM OLD.reviewed_at
        OR NEW.remarks IS DISTINCT FROM OLD.remarks
      ) THEN
        RAISE EXCEPTION 'Verified ITR submissions are finalized and cannot be modified.'
          USING ERRCODE = '42501';
      END IF;
    ELSIF OLD.status = 'approved' THEN
      IF NEW.status NOT IN ('approved', 'verified') THEN
        RAISE EXCEPTION 'Approved ITR submissions cannot transition back to %.', NEW.status
          USING ERRCODE = '23514';
      END IF;
    END IF;
  END IF;

  -- Field-level isolation for students vs reviewers on authenticated calls
  IF v_caller_id IS NOT NULL AND NOT v_is_authorized_reviewer THEN
    IF TG_OP = 'INSERT' THEN
      IF NEW.status <> 'draft' THEN
        RAISE EXCEPTION 'Students may only create ITR records in draft status.'
          USING ERRCODE = '42501';
      END IF;

      IF NEW.certificate_url IS NOT NULL
         OR NEW.verified_at IS NOT NULL
         OR NEW.reviewer_id IS NOT NULL
         OR NEW.reviewer_name IS NOT NULL
         OR NEW.reviewed_at IS NOT NULL
         OR NEW.remarks IS NOT NULL
         OR NEW.submitted_at IS NOT NULL THEN
        RAISE EXCEPTION 'Students cannot set certificate verification, reviewer, or submission timestamps on insert.'
          USING ERRCODE = '42501';
      END IF;

      NEW.created_at := NOW();
    ELSIF TG_OP = 'UPDATE' THEN
      IF NEW.id IS DISTINCT FROM OLD.id
         OR NEW.internship_id IS DISTINCT FROM OLD.internship_id
         OR NEW.student_id IS DISTINCT FROM OLD.student_id
         OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Students cannot reassign ITR ownership or immutable system metadata.'
          USING ERRCODE = '42501';
      END IF;

      IF NEW.certificate_url IS DISTINCT FROM OLD.certificate_url
         OR NEW.verified_at IS DISTINCT FROM OLD.verified_at
         OR NEW.reviewer_id IS DISTINCT FROM OLD.reviewer_id
         OR NEW.reviewer_name IS DISTINCT FROM OLD.reviewer_name
         OR NEW.reviewed_at IS DISTINCT FROM OLD.reviewed_at
         OR NEW.remarks IS DISTINCT FROM OLD.remarks THEN
        RAISE EXCEPTION 'Students cannot modify protected certificate, reviewer, remarks, or verification fields.'
          USING ERRCODE = '42501';
      END IF;

      IF OLD.status NOT IN ('draft', 'changes_requested', 'rejected') THEN
        RAISE EXCEPTION 'ITR cannot be edited or resubmitted by student while in % status.', OLD.status
          USING ERRCODE = '23514';
      END IF;

      IF NEW.status NOT IN ('draft', 'submitted') THEN
        RAISE EXCEPTION 'Students may only save draft or submit an ITR, not transition to %.', NEW.status
          USING ERRCODE = '42501';
      END IF;

      IF NEW.status = 'draft' AND NEW.submitted_at IS DISTINCT FROM OLD.submitted_at THEN
        RAISE EXCEPTION 'Students cannot manually modify submitted_at while saving a draft.'
          USING ERRCODE = '42501';
      END IF;
    END IF;
  ELSIF v_caller_id IS NOT NULL AND v_is_authorized_reviewer AND TG_OP = 'UPDATE' THEN
    -- Reviewers can only modify review, evaluation, remarks, status, and verification fields.
    -- Student-authored content, deliverables, and system ownership/timestamps remain immutable.
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.internship_id IS DISTINCT FROM OLD.internship_id
       OR NEW.student_id IS DISTINCT FROM OLD.student_id
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.submitted_at IS DISTINCT FROM OLD.submitted_at THEN
      RAISE EXCEPTION 'Reviewers cannot modify ITR ownership, internship linkage, or system timestamps.'
        USING ERRCODE = '42501';
    END IF;

    IF NEW.content IS DISTINCT FROM OLD.content
       OR NEW.work_done IS DISTINCT FROM OLD.work_done
       OR NEW.project_title IS DISTINCT FROM OLD.project_title
       OR NEW.project_description IS DISTINCT FROM OLD.project_description
       OR NEW.technologies_used IS DISTINCT FROM OLD.technologies_used
       OR NEW.key_learnings IS DISTINCT FROM OLD.key_learnings
       OR NEW.challenges_faced IS DISTINCT FROM OLD.challenges_faced
       OR NEW.document_path IS DISTINCT FROM OLD.document_path
       OR NEW.project_zip_path IS DISTINCT FROM OLD.project_zip_path
       OR NEW.presentation_path IS DISTINCT FROM OLD.presentation_path
       OR NEW.project_presentation_path IS DISTINCT FROM OLD.project_presentation_path
       OR NEW.project_ppt_path IS DISTINCT FROM OLD.project_ppt_path THEN
      RAISE EXCEPTION 'Reviewers cannot modify student-authored ITR report content or submitted project files.'
        USING ERRCODE = '42501';
    END IF;

    IF NOT v_is_management
       AND NEW.reviewer_id IS NOT NULL
       AND NEW.reviewer_id IS DISTINCT FROM OLD.reviewer_id
       AND NEW.reviewer_id IS DISTINCT FROM v_caller_id THEN
      RAISE EXCEPTION 'Reviewers cannot impersonate another reviewer_id.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Strict lifecycle state machine (blocks approving unsubmitted drafts & direct submitted->verified skip)
  IF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status = 'draft' AND NEW.status <> 'submitted' THEN
      RAISE EXCEPTION 'Unsubmitted draft ITRs cannot transition directly to %. Student must submit first.', NEW.status
        USING ERRCODE = '23514';
    ELSIF OLD.status = 'submitted' AND NEW.status NOT IN ('under_review', 'changes_requested', 'approved', 'rejected') THEN
      RAISE EXCEPTION 'Invalid ITR status transition from submitted to %.', NEW.status
        USING ERRCODE = '23514';
    ELSIF OLD.status = 'under_review' AND NEW.status NOT IN ('changes_requested', 'approved', 'rejected') THEN
      RAISE EXCEPTION 'Invalid ITR status transition from under_review to %.', NEW.status
        USING ERRCODE = '23514';
    ELSIF OLD.status = 'changes_requested' AND NEW.status NOT IN ('submitted', 'under_review', 'approved', 'rejected') THEN
      RAISE EXCEPTION 'Invalid ITR status transition from changes_requested to %.', NEW.status
        USING ERRCODE = '23514';
    ELSIF OLD.status = 'rejected' AND NEW.status NOT IN ('submitted', 'under_review', 'changes_requested', 'approved') THEN
      RAISE EXCEPTION 'Invalid ITR status transition from rejected to %.', NEW.status
        USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Enforce mandatory submission rules ONLY on new transitions into 'submitted'
  -- so the 5 existing submitted rows and 2 existing draft rows remain valid and unaffected.
  IF NEW.status = 'submitted' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'submitted') THEN
    v_effective_work := BTRIM(
      COALESCE(
        NULLIF(BTRIM(NEW.work_done), ''),
        NULLIF(BTRIM(NEW.content), ''),
        ''
      )
    );

    IF LENGTH(v_effective_work) < 20 THEN
      RAISE EXCEPTION 'Work done description is required and must be at least 20 characters before submission.'
        USING ERRCODE = '23514';
    END IF;

    IF LENGTH(v_effective_work) > 10000
       OR LENGTH(COALESCE(NEW.content, '')) > 10000
       OR LENGTH(COALESCE(NEW.key_learnings, '')) > 10000
       OR LENGTH(COALESCE(NEW.challenges_faced, '')) > 10000 THEN
      RAISE EXCEPTION 'Submitted ITR text exceeds maximum allowed length (10000 characters).'
        USING ERRCODE = '23514';
    END IF;

    -- Satisfy `itrs_content_or_document` check constraint when work_done is supplied
    IF NULLIF(BTRIM(NEW.content), '') IS NULL THEN
      NEW.content := v_effective_work;
    END IF;

    -- Mandatory Project ZIP validation (.zip) matching Flutter & Express validators
    v_zip_clean := SPLIT_PART(LOWER(BTRIM(COALESCE(NEW.project_zip_path, ''))), '?', 1);
    IF v_zip_clean = '' THEN
      RAISE EXCEPTION 'Project ZIP archive (.zip) is required for ITR submission.'
        USING ERRCODE = '23514';
    END IF;
    IF POSITION('..' IN NEW.project_zip_path) > 0 OR POSITION(CHR(0) IN NEW.project_zip_path) > 0 THEN
      RAISE EXCEPTION 'Invalid project ZIP file path.'
        USING ERRCODE = '23514';
    END IF;
    IF RIGHT(v_zip_clean, 4) <> '.zip' THEN
      RAISE EXCEPTION 'Project archive must be a .zip file.'
        USING ERRCODE = '23514';
    END IF;

    -- Mandatory Presentation validation (.ppt or .pptx) preserving all 3 schema aliases
    v_ppt_raw := COALESCE(
      NULLIF(BTRIM(NEW.presentation_path), ''),
      NULLIF(BTRIM(NEW.project_presentation_path), ''),
      NULLIF(BTRIM(NEW.project_ppt_path), ''),
      ''
    );
    v_ppt_clean := SPLIT_PART(LOWER(v_ppt_raw), '?', 1);
    IF v_ppt_clean = '' THEN
      RAISE EXCEPTION 'Project presentation (.ppt or .pptx) is required for ITR submission.'
        USING ERRCODE = '23514';
    END IF;
    IF POSITION('..' IN v_ppt_raw) > 0 OR POSITION(CHR(0) IN v_ppt_raw) > 0 THEN
      RAISE EXCEPTION 'Invalid project presentation file path.'
        USING ERRCODE = '23514';
    END IF;
    IF RIGHT(v_ppt_clean, 4) <> '.ppt' AND RIGHT(v_ppt_clean, 5) <> '.pptx' THEN
      RAISE EXCEPTION 'Project presentation must be a .ppt or .pptx file.'
        USING ERRCODE = '23514';
    END IF;

    -- Optional document_path / certificate attachment safety validation
    v_doc_raw := NULLIF(BTRIM(COALESCE(NEW.document_path, '')), '');
    IF v_doc_raw IS NOT NULL THEN
      IF POSITION('..' IN v_doc_raw) > 0 OR POSITION(CHR(0) IN v_doc_raw) > 0 THEN
        RAISE EXCEPTION 'Invalid attached document file path.'
          USING ERRCODE = '23514';
      END IF;
      v_doc_clean := SPLIT_PART(LOWER(v_doc_raw), '?', 1);
      IF RIGHT(v_doc_clean, 4) NOT IN ('.pdf', '.png', '.jpg', '.doc')
         AND RIGHT(v_doc_clean, 5) NOT IN ('.jpeg', '.docx') THEN
        RAISE EXCEPTION 'Attached document/certificate must be a PDF, Word document, or image (.pdf, .png, .jpg, .jpeg, .doc, .docx).'
          USING ERRCODE = '23514';
      END IF;
    END IF;

    -- Server-authoritative submission timestamp prevents client timestamp spoofing
    NEW.submitted_at := NOW();
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_itr_lifecycle_and_integrity() FROM PUBLIC, anon;

DROP TRIGGER IF EXISTS trg_enforce_itr_lifecycle_and_integrity ON public.itrs;
CREATE TRIGGER trg_enforce_itr_lifecycle_and_integrity
  BEFORE INSERT OR UPDATE ON public.itrs
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_itr_lifecycle_and_integrity();

-- 4. Review history integrity trigger on public.itr_reviews
CREATE OR REPLACE FUNCTION public.enforce_itr_review_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_caller_id uuid := auth.uid();
  v_jwt_role text := LOWER(COALESCE(
    NULLIF(BTRIM(auth.role()), ''),
    NULLIF(BTRIM(current_setting('request.jwt.claim.role', true)), ''),
    ''
  ));
  v_guc_role text := LOWER(COALESCE(NULLIF(BTRIM(current_setting('role', true)), ''), ''));
  v_session_user text := LOWER(COALESCE(session_user, ''));
  v_is_trusted_backend boolean := (
    v_caller_id IS NULL AND (
      v_jwt_role = 'service_role'
      OR (
        v_session_user NOT IN ('authenticator', 'anon', 'authenticated')
        AND v_jwt_role = ''
        AND v_guc_role IN ('', 'none', 'postgres', 'service_role', 'supabase_admin')
      )
    )
  );
  v_role_raw text := LOWER(COALESCE(public.current_user_role()::text, ''));
  v_itr_status public.itr_status;
  v_itr_internship_id uuid;
  v_itr_student_id uuid;
  v_is_authorized_reviewer boolean := false;
BEGIN
  IF v_caller_id IS NULL AND NOT v_is_trusted_backend THEN
    RAISE EXCEPTION 'Authentication required to access review history.'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    IF NOT v_is_trusted_backend THEN
      RAISE EXCEPTION 'ITR review history records are immutable and cannot be modified or deleted.'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;

  IF v_caller_id IS NOT NULL AND NEW.reviewer_id IS DISTINCT FROM v_caller_id THEN
    RAISE EXCEPTION 'Reviewer impersonation blocked: reviewer_id must match authenticated user.'
      USING ERRCODE = '42501';
  END IF;

  SELECT i.status, i.internship_id, i.student_id
    INTO v_itr_status, v_itr_internship_id, v_itr_student_id
    FROM public.itrs i
   WHERE i.id = NEW.itr_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Parent ITR (%) does not exist.', NEW.itr_id
      USING ERRCODE = '23503';
  END IF;

  IF v_caller_id IS NOT NULL THEN
    v_is_authorized_reviewer := (
      v_role_raw IN ('tp_officer', 'tnp', 'admin')
      OR public.is_internship_authorized_for_supervisor(v_itr_internship_id)
      OR (
        v_role_raw IN ('faculty_mentor', 'faculty')
        AND EXISTS (
          SELECT 1
          FROM public.faculty_mentor_assignments fma
          WHERE fma.mentor_id = v_caller_id
            AND fma.student_id = v_itr_student_id
        )
      )
    );

    IF NOT v_is_authorized_reviewer THEN
      RAISE EXCEPTION 'Unauthorized: user cannot record review history for this ITR.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_itr_status = 'draft' THEN
    RAISE EXCEPTION 'Cannot record review history against an unsubmitted draft ITR.'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.action::text IN ('rejected', 'changes_requested')
     AND LENGTH(BTRIM(COALESCE(NEW.remarks, ''))) < 3 THEN
    RAISE EXCEPTION 'Reviewer remarks (minimum 3 characters) are required when rejecting or requesting changes.'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.action::text = 'approved'
     AND v_itr_status::text NOT IN ('submitted', 'under_review', 'approved', 'verified') THEN
    RAISE EXCEPTION 'Cannot record an approved review entry while ITR status is %.', v_itr_status
      USING ERRCODE = '23514';
  ELSIF NEW.action::text = 'rejected'
     AND v_itr_status::text NOT IN ('submitted', 'under_review', 'rejected') THEN
    RAISE EXCEPTION 'Cannot record a rejected review entry while ITR status is %.', v_itr_status
      USING ERRCODE = '23514';
  ELSIF NEW.action::text = 'changes_requested'
     AND v_itr_status::text NOT IN ('submitted', 'under_review', 'changes_requested') THEN
    RAISE EXCEPTION 'Cannot record a changes_requested review entry while ITR status is %.', v_itr_status
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_itr_review_integrity() FROM PUBLIC, anon;

DROP TRIGGER IF EXISTS trg_enforce_itr_review_integrity ON public.itr_reviews;
CREATE TRIGGER trg_enforce_itr_review_integrity
  BEFORE INSERT OR UPDATE OR DELETE ON public.itr_reviews
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_itr_review_integrity();

-- 5. Atomic review + review-history RPC (SECURITY INVOKER so caller RLS and auth.uid() remain fully enforced)
CREATE OR REPLACE FUNCTION public.submit_itr_review_atomic(
  p_itr_id uuid,
  p_status public.itr_status,
  p_remarks text,
  p_reviewer_name text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_caller_id uuid := auth.uid();
  v_role_raw text := LOWER(COALESCE(public.current_user_role()::text, ''));
  v_target_id uuid;
  v_current_status public.itr_status;
  v_trimmed_remarks text := NULLIF(BTRIM(COALESCE(p_remarks, '')), '');
  v_trimmed_name text := NULLIF(BTRIM(COALESCE(p_reviewer_name, '')), '');
  v_review_action public.itr_review_action;
BEGIN
  IF v_caller_id IS NULL
     OR v_role_raw NOT IN ('tp_officer', 'tnp', 'admin', 'faculty_mentor', 'faculty', 'industry', 'industry_supervisor') THEN
    RAISE EXCEPTION 'Unauthorized: only authorized reviewers or management may invoke ITR review.'

      USING ERRCODE = '42501';
  END IF;

  IF p_status::text NOT IN ('under_review', 'changes_requested', 'approved', 'rejected', 'verified') THEN
    RAISE EXCEPTION 'Invalid review target status: %.', p_status
      USING ERRCODE = '23514';
  END IF;

  IF p_status::text IN ('rejected', 'changes_requested')
     AND LENGTH(COALESCE(v_trimmed_remarks, '')) < 3 THEN
    RAISE EXCEPTION 'Reviewer remarks (minimum 3 characters) are required when rejecting or requesting changes.'
      USING ERRCODE = '23514';
  END IF;

  SELECT id, status
    INTO v_target_id, v_current_status
    FROM public.itrs
   WHERE id = p_itr_id OR internship_id = p_itr_id
   LIMIT 1
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ITR record not found or access denied.'
      USING ERRCODE = '42501';
  END IF;

  IF v_current_status = 'draft' THEN
    RAISE EXCEPTION 'Unsubmitted draft ITRs cannot be reviewed.'
      USING ERRCODE = '23514';
  END IF;

  IF v_current_status = 'verified' THEN
    RAISE EXCEPTION 'Verified ITR submissions are finalized and cannot be modified.'
      USING ERRCODE = '23514';
  END IF;

  UPDATE public.itrs
     SET status = p_status,
         remarks = COALESCE(v_trimmed_remarks, remarks),
         reviewer_id = v_caller_id,
         reviewer_name = COALESCE(v_trimmed_name, reviewer_name),
         reviewed_at = NOW(),
         verified_at = CASE
           WHEN p_status IN ('approved', 'verified') THEN NOW()
           ELSE verified_at
         END,
         updated_at = NOW()
   WHERE id = v_target_id
     AND status = v_current_status;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ITR was modified concurrently before review completed.'
      USING ERRCODE = '40001';
  END IF;

  IF p_status::text IN ('approved', 'verified', 'rejected', 'changes_requested') THEN
    v_review_action := CASE
      WHEN p_status IN ('approved', 'verified') THEN 'approved'::public.itr_review_action
      ELSE p_status::text::public.itr_review_action
    END;

    INSERT INTO public.itr_reviews (
      itr_id,
      reviewer_id,
      action,
      remarks
    )
    VALUES (
      v_target_id,
      v_caller_id,
      v_review_action,
      v_trimmed_remarks
    );
  END IF;

  RETURN v_target_id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_itr_review_atomic(uuid, public.itr_status, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_itr_review_atomic(uuid, public.itr_status, text, text) TO authenticated;

-- 6. Grant minimal required INSERT permission on itr_reviews for authorized reviewers
--    (authenticated already has SELECT/INSERT/UPDATE on itrs and SELECT on itr_reviews).
GRANT INSERT ON TABLE public.itr_reviews TO authenticated;

-- 7. Ensure RLS is enabled on both ITR tables
ALTER TABLE public.itrs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.itr_reviews ENABLE ROW LEVEL SECURITY;

-- 8. Drop ALL 9 pre-existing permissive policies on public.itrs (including overly broad staff policies)
DROP POLICY IF EXISTS "Industry users can update assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Industry users can view relevant ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Management can view all ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Mentors can view assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can insert own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can update own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can view own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "itrs read own or staff" ON public.itrs;
DROP POLICY IF EXISTS "itrs staff update" ON public.itrs;

-- Drop any replacement policy names idempotently
DROP POLICY IF EXISTS "Students can insert own draft ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Students can update submittable own ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Industry supervisors can view assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Industry supervisors can review assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Mentors can review assigned ITRs" ON public.itrs;
DROP POLICY IF EXISTS "Management can update all ITRs" ON public.itrs;

-- 9. Scoped replacement RLS policies on public.itrs
--    Uses explicit `current_user_role()::text` checks instead of `current_role_of_user()` fallback.
CREATE POLICY "Students can view own ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    LOWER(COALESCE(public.current_user_role()::text, '')) = 'student'
    AND EXISTS (
      SELECT 1
      FROM public.students s
      JOIN public.internships i
        ON i.id = public.itrs.internship_id
      WHERE s.id = public.itrs.student_id
        AND i.student_id = s.id
        AND s.user_id = auth.uid()
    )
  );

CREATE POLICY "Students can insert own draft ITRs"
  ON public.itrs
  FOR INSERT
  TO authenticated
  WITH CHECK (
    LOWER(COALESCE(public.current_user_role()::text, '')) = 'student'
    AND status = 'draft'
    AND certificate_url IS NULL
    AND verified_at IS NULL
    AND reviewer_id IS NULL
    AND reviewer_name IS NULL
    AND reviewed_at IS NULL
    AND remarks IS NULL
    AND submitted_at IS NULL
    AND EXISTS (
      SELECT 1
      FROM public.students s
      JOIN public.internships i
        ON i.id = public.itrs.internship_id
      WHERE s.id = public.itrs.student_id
        AND i.student_id = s.id
        AND s.user_id = auth.uid()
    )
  );

CREATE POLICY "Students can update submittable own ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    LOWER(COALESCE(public.current_user_role()::text, '')) = 'student'
    AND status IN ('draft', 'changes_requested', 'rejected')
    AND EXISTS (
      SELECT 1
      FROM public.students s
      JOIN public.internships i
        ON i.id = public.itrs.internship_id
      WHERE s.id = public.itrs.student_id
        AND i.student_id = s.id
        AND s.user_id = auth.uid()
    )
  )
  WITH CHECK (
    LOWER(COALESCE(public.current_user_role()::text, '')) = 'student'
    AND status IN ('draft', 'submitted')
    AND EXISTS (
      SELECT 1
      FROM public.students s
      JOIN public.internships i
        ON i.id = public.itrs.internship_id
      WHERE s.id = public.itrs.student_id
        AND i.student_id = s.id
        AND s.user_id = auth.uid()
    )
  );

CREATE POLICY "Industry supervisors can view assigned ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    public.is_internship_authorized_for_supervisor(public.itrs.internship_id)
  );

CREATE POLICY "Industry supervisors can review assigned ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    status IN ('submitted', 'under_review', 'changes_requested', 'rejected', 'approved')
    AND public.is_internship_authorized_for_supervisor(public.itrs.internship_id)
  )
  WITH CHECK (
    status IN ('under_review', 'changes_requested', 'approved', 'rejected', 'verified')
    AND public.is_internship_authorized_for_supervisor(public.itrs.internship_id)
  );

CREATE POLICY "Mentors can view assigned ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    LOWER(COALESCE(public.current_user_role()::text, '')) IN ('faculty_mentor', 'faculty')
    AND EXISTS (
      SELECT 1
      FROM public.faculty_mentor_assignments fma
      WHERE fma.mentor_id = auth.uid()
        AND fma.student_id = public.itrs.student_id
    )
  );

CREATE POLICY "Mentors can review assigned ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    status IN ('submitted', 'under_review', 'changes_requested', 'rejected', 'approved')
    AND LOWER(COALESCE(public.current_user_role()::text, '')) IN ('faculty_mentor', 'faculty')
    AND EXISTS (
      SELECT 1
      FROM public.faculty_mentor_assignments fma
      WHERE fma.mentor_id = auth.uid()
        AND fma.student_id = public.itrs.student_id
    )
  )
  WITH CHECK (
    status IN ('under_review', 'changes_requested', 'approved', 'rejected', 'verified')
    AND LOWER(COALESCE(public.current_user_role()::text, '')) IN ('faculty_mentor', 'faculty')
    AND EXISTS (
      SELECT 1
      FROM public.faculty_mentor_assignments fma
      WHERE fma.mentor_id = auth.uid()
        AND fma.student_id = public.itrs.student_id
    )
  );

CREATE POLICY "Management can view all ITRs"
  ON public.itrs
  FOR SELECT
  TO authenticated
  USING (
    LOWER(COALESCE(public.current_user_role()::text, '')) IN ('tp_officer', 'tnp', 'admin')
  );

CREATE POLICY "Management can update all ITRs"
  ON public.itrs
  FOR UPDATE
  TO authenticated
  USING (
    LOWER(COALESCE(public.current_user_role()::text, '')) IN ('tp_officer', 'tnp', 'admin')
  )
  WITH CHECK (
    LOWER(COALESCE(public.current_user_role()::text, '')) IN ('tp_officer', 'tnp', 'admin')
  );

-- 10. RLS policies on public.itr_reviews (previously had zero policies despite RLS enabled)
DROP POLICY IF EXISTS "itr_reviews read authorized" ON public.itr_reviews;
DROP POLICY IF EXISTS "itr_reviews insert authorized reviewers" ON public.itr_reviews;

CREATE POLICY "itr_reviews read authorized"
  ON public.itr_reviews
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.itrs itr
      WHERE itr.id = public.itr_reviews.itr_id
        AND (
          LOWER(COALESCE(public.current_user_role()::text, '')) IN ('tp_officer', 'tnp', 'admin')
          OR public.is_internship_authorized_for_supervisor(itr.internship_id)
          OR (
            LOWER(COALESCE(public.current_user_role()::text, '')) = 'student'
            AND EXISTS (
              SELECT 1
              FROM public.students s
              WHERE s.id = itr.student_id
                AND s.user_id = auth.uid()
            )
          )
          OR (
            LOWER(COALESCE(public.current_user_role()::text, '')) IN ('faculty_mentor', 'faculty')
            AND EXISTS (
              SELECT 1
              FROM public.faculty_mentor_assignments fma
              WHERE fma.mentor_id = auth.uid()
                AND fma.student_id = itr.student_id
            )
          )
        )
    )
  );

CREATE POLICY "itr_reviews insert authorized reviewers"
  ON public.itr_reviews
  FOR INSERT
  TO authenticated
  WITH CHECK (
    reviewer_id = auth.uid()
    AND action::text IN ('approved', 'rejected', 'changes_requested')
    AND (
      action::text NOT IN ('rejected', 'changes_requested')
      OR LENGTH(BTRIM(COALESCE(remarks, ''))) >= 3
    )
    AND EXISTS (
      SELECT 1
      FROM public.itrs itr
      WHERE itr.id = public.itr_reviews.itr_id
        AND itr.status <> 'draft'
        AND (
          LOWER(COALESCE(public.current_user_role()::text, '')) IN ('tp_officer', 'tnp', 'admin')
          OR public.is_internship_authorized_for_supervisor(itr.internship_id)
          OR (
            LOWER(COALESCE(public.current_user_role()::text, '')) IN ('faculty_mentor', 'faculty')
            AND EXISTS (
              SELECT 1
              FROM public.faculty_mentor_assignments fma
              WHERE fma.mentor_id = auth.uid()
                AND fma.student_id = itr.student_id
            )
          )
        )
    )
  );

COMMIT;

NOTIFY pgrst, 'reload schema';
