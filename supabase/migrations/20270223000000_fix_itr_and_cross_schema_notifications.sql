-- Fix ITR approval/rejection/change-request student notifications across both
-- notification schemas (`user_id`/`body` and `recipient_id`/`message` + enum).

CREATE OR REPLACE FUNCTION public.resolve_student_profile_id(p_student_or_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
BEGIN
  IF p_student_or_user_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT s.user_id
  INTO v_user_id
  FROM public.students s
  WHERE s.id = p_student_or_user_id
  LIMIT 1;

  RETURN COALESCE(v_user_id, p_student_or_user_id);
EXCEPTION
  WHEN undefined_table OR undefined_column THEN
    RETURN p_student_or_user_id;
END;
$$;

-- Replace the 8-arg function defined in 20270222_tp_placement_communication.sql
-- so all existing triggers and PostgREST RPC callers work seamlessly across
-- both schemas.
DROP FUNCTION IF EXISTS public.create_user_notification(uuid, text, text, text, text, uuid);
DROP FUNCTION IF EXISTS public.create_user_notification(uuid, text, text, text, uuid, uuid, uuid, uuid);

CREATE OR REPLACE FUNCTION public.create_user_notification(
  p_user_id uuid,
  p_title text,
  p_body text,
  p_type text DEFAULT 'document',
  p_internship_id uuid DEFAULT NULL,
  p_notice_id uuid DEFAULT NULL,
  p_query_id uuid DEFAULT NULL,
  p_noc_request_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_target_user_id uuid;
  v_has_user_id boolean;
  v_has_recipient_id boolean;
  v_has_title boolean;
  v_has_body boolean;
  v_has_message boolean;
  v_has_type boolean;
  v_has_internship_id boolean;
  v_has_notice_id boolean;
  v_has_query_id boolean;
  v_has_noc_request_id boolean;
  v_has_ref_type boolean;
  v_has_ref_id boolean;
  v_type_data_type text;
  v_type_udt_name text;
  v_resolved_type text;
  v_ref_type text;
  v_ref_id uuid;
  v_cols text[] := ARRAY[]::text[];
  v_vals text[] := ARRAY[]::text[];
  v_sql text;
  v_new_id uuid;
BEGIN
  IF auth.uid() IS NULL AND current_setting('role', true) NOT IN ('service_role', 'postgres') THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  v_target_user_id := public.resolve_student_profile_id(p_user_id);
  IF v_target_user_id IS NULL THEN
    RAISE EXCEPTION 'Target user id is required';
  END IF;

  SELECT
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'user_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'recipient_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'title'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'body'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'message'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'type'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'internship_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'notice_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'query_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'noc_request_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'reference_type'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'reference_id'
    )
  INTO
    v_has_user_id,
    v_has_recipient_id,
    v_has_title,
    v_has_body,
    v_has_message,
    v_has_type,
    v_has_internship_id,
    v_has_notice_id,
    v_has_query_id,
    v_has_noc_request_id,
    v_has_ref_type,
    v_has_ref_id;

  IF v_has_user_id THEN
    v_cols := array_append(v_cols, 'user_id');
    v_vals := array_append(v_vals, '$1');
  END IF;

  IF v_has_recipient_id THEN
    v_cols := array_append(v_cols, 'recipient_id');
    v_vals := array_append(v_vals, '$1');
  END IF;

  IF v_has_title THEN
    v_cols := array_append(v_cols, 'title');
    v_vals := array_append(v_vals, '$2');
  END IF;

  IF v_has_body THEN
    v_cols := array_append(v_cols, 'body');
    v_vals := array_append(v_vals, '$3');
  END IF;

  IF v_has_message THEN
    v_cols := array_append(v_cols, 'message');
    v_vals := array_append(v_vals, '$3');
  END IF;

  v_resolved_type := lower(COALESCE(NULLIF(trim(p_type), ''), 'document'));
  IF v_has_type THEN
    SELECT c.data_type, c.udt_name
    INTO v_type_data_type, v_type_udt_name
    FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND c.table_name = 'notifications'
      AND c.column_name = 'type';

    IF v_type_data_type = 'USER-DEFINED' THEN
      IF v_resolved_type NOT IN (
        'itr_submitted',
        'itr_changes_requested',
        'itr_approved',
        'itr_rejected',
        'evaluation_pending',
        'evaluation_submitted',
        'verification_pending',
        'verification_completed',
        'system'
      ) THEN
        IF lower(COALESCE(p_title, '')) LIKE '%approved%' THEN
          v_resolved_type := 'itr_approved';
        ELSIF lower(COALESCE(p_title, '')) LIKE '%rejected%' THEN
          v_resolved_type := 'itr_rejected';
        ELSIF lower(COALESCE(p_title, '')) LIKE '%change%' THEN
          v_resolved_type := 'itr_changes_requested';
        ELSE
          v_resolved_type := 'system';
        END IF;
      END IF;

      IF NOT EXISTS (
        SELECT 1
        FROM pg_enum e
        JOIN pg_type t ON t.oid = e.enumtypid
        JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'public'
          AND t.typname = v_type_udt_name
          AND e.enumlabel = v_resolved_type
      ) THEN
        SELECT e.enumlabel
        INTO v_resolved_type
        FROM pg_enum e
        JOIN pg_type t ON t.oid = e.enumtypid
        JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'public'
          AND t.typname = v_type_udt_name
        ORDER BY CASE WHEN e.enumlabel = 'system' THEN 0 ELSE 1 END, e.enumsortorder
        LIMIT 1;
      END IF;

      v_cols := array_append(v_cols, 'type');
      v_vals := array_append(v_vals, format('$4::public.%I', v_type_udt_name));
    ELSE
      IF v_resolved_type IN ('itr_approved', 'itr_rejected', 'itr_changes_requested', 'itr_submitted') THEN
        v_resolved_type := 'document';
      ELSIF v_resolved_type NOT IN ('application', 'document', 'progress', 'alert', 'placement', 'query', 'noc') THEN
        v_resolved_type := 'document';
      END IF;
      v_cols := array_append(v_cols, 'type');
      v_vals := array_append(v_vals, '$4');
    END IF;
  END IF;

  IF v_has_internship_id THEN
    v_cols := array_append(v_cols, 'internship_id');
    v_vals := array_append(v_vals, '$5');
  END IF;

  IF v_has_notice_id THEN
    v_cols := array_append(v_cols, 'notice_id');
    v_vals := array_append(v_vals, '$6');
  END IF;

  IF v_has_query_id THEN
    v_cols := array_append(v_cols, 'query_id');
    v_vals := array_append(v_vals, '$7');
  END IF;

  IF v_has_noc_request_id THEN
    v_cols := array_append(v_cols, 'noc_request_id');
    v_vals := array_append(v_vals, '$8');
  END IF;

  IF p_internship_id IS NOT NULL THEN
    v_ref_type := 'internship';
    v_ref_id := p_internship_id;
  ELSIF p_notice_id IS NOT NULL THEN
    v_ref_type := 'notice';
    v_ref_id := p_notice_id;
  ELSIF p_query_id IS NOT NULL THEN
    v_ref_type := 'query';
    v_ref_id := p_query_id;
  ELSIF p_noc_request_id IS NOT NULL THEN
    v_ref_type := 'noc';
    v_ref_id := p_noc_request_id;
  ELSE
    v_ref_type := NULL;
    v_ref_id := NULL;
  END IF;

  IF v_has_ref_type THEN
    v_cols := array_append(v_cols, 'reference_type');
    v_vals := array_append(v_vals, '$9');
  END IF;

  IF v_has_ref_id THEN
    v_cols := array_append(v_cols, 'reference_id');
    v_vals := array_append(v_vals, '$10');
  END IF;

  v_sql := format(
    'INSERT INTO public.notifications (%s) VALUES (%s) RETURNING id',
    array_to_string(v_cols, ', '),
    array_to_string(v_vals, ', ')
  );

  EXECUTE v_sql
  INTO v_new_id
  USING
    v_target_user_id,
    COALESCE(NULLIF(trim(p_title), ''), 'Notification'),
    COALESCE(p_body, ''),
    v_resolved_type,
    p_internship_id,
    p_notice_id,
    p_query_id,
    p_noc_request_id,
    v_ref_type,
    v_ref_id;

  RETURN v_new_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_user_notification(uuid, text, text, text, uuid, uuid, uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_user_notification(uuid, text, text, text, uuid, uuid, uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.notify_on_itr_status_changed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row jsonb;
  v_status text;
  v_report_title text;
  v_remarks text;
  v_notif_title text;
  v_notif_body text;
  v_notif_type text;
  v_internship_id uuid;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;

  v_row := to_jsonb(NEW);
  v_status := lower(COALESCE(v_row->>'status', ''));

  IF v_status IN ('approved', 'verified') THEN
    v_notif_title := 'ITR Approved';
    v_notif_type := 'itr_approved';
  ELSIF v_status = 'rejected' THEN
    v_notif_title := 'ITR Rejected';
    v_notif_type := 'itr_rejected';
  ELSIF v_status = 'changes_requested' THEN
    v_notif_title := 'ITR Changes Requested';
    v_notif_type := 'itr_changes_requested';
  ELSE
    RETURN NEW;
  END IF;

  IF (v_row->>'internship_id') IS NOT NULL THEN
    BEGIN
      v_internship_id := (v_row->>'internship_id')::uuid;
    EXCEPTION
      WHEN OTHERS THEN
        v_internship_id := NULL;
    END;
  END IF;

  v_report_title := COALESCE(
    NULLIF(trim(v_row->>'project_title'), ''),
    NULLIF(trim(v_row->>'internship_title'), '')
  );

  IF v_report_title IS NULL AND v_internship_id IS NOT NULL THEN
    BEGIN
      SELECT i.title
      INTO v_report_title
      FROM public.internships i
      WHERE i.id = v_internship_id
      LIMIT 1;
    EXCEPTION
      WHEN OTHERS THEN
        v_report_title := NULL;
    END;
  END IF;

  v_report_title := COALESCE(NULLIF(trim(v_report_title), ''), 'Industrial Training Report');
  v_remarks := COALESCE(
    NULLIF(trim(v_row->>'remarks'), ''),
    NULLIF(trim(v_row->>'faculty_feedback'), '')
  );

  IF v_notif_type = 'itr_approved' THEN
    v_notif_body := format(
      'Your Industrial Training Report (ITR) for %s has been approved by your Faculty Mentor.',
      v_report_title
    );
  ELSIF v_notif_type = 'itr_rejected' THEN
    v_notif_body := format(
      'Your Industrial Training Report (ITR) for %s was rejected by your Faculty Mentor.',
      v_report_title
    );
    IF v_remarks IS NOT NULL THEN
      v_notif_body := v_notif_body || ' Remarks: ' || v_remarks;
    END IF;
  ELSE
    v_notif_body := format(
      'Your Faculty Mentor requested changes to your Industrial Training Report (ITR) for %s.',
      v_report_title
    );
    IF v_remarks IS NOT NULL THEN
      v_notif_body := v_notif_body || ' Remarks: ' || v_remarks;
    END IF;
  END IF;

  BEGIN
    PERFORM public.create_user_notification(
      NEW.student_id,
      v_notif_title,
      v_notif_body,
      v_notif_type,
      v_internship_id,
      NULL,
      NULL,
      NULL
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'notify_on_itr_status_changed failed: %', SQLERRM;
  END;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.itrs') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_itr_status_changed ON public.itrs;
    CREATE TRIGGER on_itr_status_changed
      AFTER UPDATE ON public.itrs
      FOR EACH ROW
      WHEN (OLD.status IS DISTINCT FROM NEW.status)
      EXECUTE FUNCTION public.notify_on_itr_status_changed();
  END IF;
END;
$$;

DO $$
DECLARE
  v_has_user_id boolean;
  v_has_recipient_id boolean;
  v_owner_expr text;
BEGIN
  IF to_regclass('public.notifications') IS NULL THEN
    RETURN;
  END IF;

  SELECT
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'user_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'recipient_id'
    )
  INTO v_has_user_id, v_has_recipient_id;

  IF v_has_user_id AND v_has_recipient_id THEN
    v_owner_expr := '(auth.uid() = user_id OR auth.uid() = recipient_id)';
  ELSIF v_has_recipient_id THEN
    v_owner_expr := 'auth.uid() = recipient_id';
  ELSIF v_has_user_id THEN
    v_owner_expr := 'auth.uid() = user_id';
  ELSE
    RETURN;
  END IF;

  DROP POLICY IF EXISTS notifications_read_own ON public.notifications;
  DROP POLICY IF EXISTS notifications_update_own ON public.notifications;
  DROP POLICY IF EXISTS notifications_delete_own ON public.notifications;

  EXECUTE format(
    'CREATE POLICY notifications_read_own ON public.notifications FOR SELECT TO authenticated USING (%s)',
    v_owner_expr
  );
  EXECUTE format(
    'CREATE POLICY notifications_update_own ON public.notifications FOR UPDATE TO authenticated USING (%s) WITH CHECK (%s)',
    v_owner_expr,
    v_owner_expr
  );
  EXECUTE format(
    'CREATE POLICY notifications_delete_own ON public.notifications FOR DELETE TO authenticated USING (%s)',
    v_owner_expr
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_all_notifications_read()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_has_user_id boolean;
  v_has_recipient_id boolean;
  v_owner_expr text;
BEGIN
  IF v_uid IS NULL OR to_regclass('public.notifications') IS NULL THEN
    RETURN;
  END IF;

  SELECT
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'user_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'recipient_id'
    )
  INTO v_has_user_id, v_has_recipient_id;

  IF v_has_user_id AND v_has_recipient_id THEN
    v_owner_expr := '(user_id = $1 OR recipient_id = $1)';
  ELSIF v_has_recipient_id THEN
    v_owner_expr := 'recipient_id = $1';
  ELSIF v_has_user_id THEN
    v_owner_expr := 'user_id = $1';
  ELSE
    RETURN;
  END IF;

  EXECUTE format(
    'UPDATE public.notifications SET is_read = true WHERE %s AND is_read = false',
    v_owner_expr
  ) USING v_uid;
END;
$$;

-- ---------------------------------------------------------------------------
-- Restore normalized current_role_of_user() + fix internships/itrs/reviews/
-- notifications RLS and internship status notification triggers.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.current_role_of_user()
RETURNS text
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN LOWER(TRIM(role::text)) IN ('faculty', 'faculty_mentor') THEN 'faculty'
    WHEN LOWER(TRIM(role::text)) IN ('tnp', 'tp_officer') THEN 'tnp'
    WHEN LOWER(TRIM(role::text)) IN ('industry', 'industry_supervisor') THEN 'industry'
    WHEN LOWER(TRIM(role::text)) = 'admin' THEN 'admin'
    ELSE 'student'
  END
  FROM public.profiles
  WHERE id = auth.uid()
  LIMIT 1;
$$;

DO $$
BEGIN
  IF to_regclass('public.internships') IS NOT NULL THEN
    ALTER TABLE public.internships ENABLE ROW LEVEL SECURITY;

    DROP POLICY IF EXISTS "internships read" ON public.internships;
    DROP POLICY IF EXISTS "faculty_read_internships" ON public.internships;
    CREATE POLICY "internships read" ON public.internships
      FOR SELECT TO authenticated
      USING (
        student_id = auth.uid()
        OR EXISTS (
          SELECT 1 FROM public.students s
          WHERE s.id = internships.student_id AND s.user_id = auth.uid()
        )
        OR public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      );

    DROP POLICY IF EXISTS "internships staff update" ON public.internships;
    CREATE POLICY "internships staff update" ON public.internships
      FOR UPDATE TO authenticated
      USING (
        public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      )
      WITH CHECK (
        public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      );
  END IF;

  IF to_regclass('public.approval_reviews') IS NOT NULL THEN
    DROP POLICY IF EXISTS "Students read own internship reviews" ON public.approval_reviews;
    CREATE POLICY "Students read own internship reviews" ON public.approval_reviews
      FOR SELECT TO authenticated
      USING (
        EXISTS (
          SELECT 1 FROM public.internships i
          WHERE i.id = approval_reviews.internship_id
            AND (
              i.student_id = auth.uid()
              OR EXISTS (
                SELECT 1 FROM public.students s
                WHERE s.id = i.student_id AND s.user_id = auth.uid()
              )
            )
        )
      );
  END IF;

  IF to_regclass('public.itrs') IS NOT NULL THEN
    ALTER TABLE public.itrs ENABLE ROW LEVEL SECURITY;

    DROP POLICY IF EXISTS "itrs read own or staff" ON public.itrs;
    CREATE POLICY "itrs read own or staff" ON public.itrs
      FOR SELECT TO authenticated
      USING (
        student_id = auth.uid()
        OR EXISTS (
          SELECT 1 FROM public.students s
          WHERE s.id = itrs.student_id AND s.user_id = auth.uid()
        )
        OR public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      );

    DROP POLICY IF EXISTS "itrs staff update" ON public.itrs;
    CREATE POLICY "itrs staff update" ON public.itrs
      FOR UPDATE TO authenticated
      USING (
        public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      )
      WITH CHECK (
        public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
      );
  END IF;
END;
$$;

DO $$
DECLARE
  v_has_user_id boolean;
  v_has_recipient_id boolean;
  v_owner_expr text;
BEGIN
  IF to_regclass('public.notifications') IS NULL THEN
    RETURN;
  END IF;

  SELECT
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'user_id'
    ),
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'notifications' AND column_name = 'recipient_id'
    )
  INTO v_has_user_id, v_has_recipient_id;

  IF v_has_user_id AND v_has_recipient_id THEN
    v_owner_expr := '(auth.uid() = user_id OR auth.uid() = recipient_id)';
  ELSIF v_has_recipient_id THEN
    v_owner_expr := 'auth.uid() = recipient_id';
  ELSIF v_has_user_id THEN
    v_owner_expr := 'auth.uid() = user_id';
  ELSE
    RETURN;
  END IF;

  DROP POLICY IF EXISTS notifications_insert_own_or_staff ON public.notifications;
  DROP POLICY IF EXISTS "Users insert own notifications" ON public.notifications;
  EXECUTE format(
    'CREATE POLICY notifications_insert_own_or_staff ON public.notifications FOR INSERT TO authenticated WITH CHECK (%s OR public.current_role_of_user() IN (''faculty'', ''tnp'', ''industry'', ''admin''))',
    v_owner_expr
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.notify_on_internship_status_changed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row jsonb;
  v_status text;
  v_title text;
  v_notif_title text;
  v_notif_body text;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;

  v_row := to_jsonb(NEW);
  v_status := lower(COALESCE(v_row->>'status', ''));

  IF v_status NOT IN ('approved', 'rejected', 'completed', 'active') THEN
    RETURN NEW;
  END IF;

  v_title := COALESCE(
    NULLIF(trim(v_row->>'title'), ''),
    NULLIF(trim(v_row->>'internship_title'), ''),
    NULLIF(trim(v_row->>'company_name'), ''),
    'your internship'
  );

  IF v_status IN ('approved', 'active') THEN
    v_notif_title := 'Internship Approved';
    v_notif_body := format('Your internship application for %s has been approved.', v_title);
  ELSIF v_status = 'rejected' THEN
    v_notif_title := 'Internship Rejected';
    v_notif_body := format('Your internship application for %s was rejected.', v_title);
  ELSE
    v_notif_title := 'Internship Completed';
    v_notif_body := format('Your internship for %s has been marked as completed.', v_title);
  END IF;

  BEGIN
    PERFORM public.create_user_notification(
      NEW.student_id,
      v_notif_title,
      v_notif_body,
      'application',
      NEW.id,
      NULL,
      NULL,
      NULL
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'notify_on_internship_status_changed failed: %', SQLERRM;
  END;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.internships') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_application_status_change ON public.internships;
    DROP TRIGGER IF EXISTS on_internship_status_changed ON public.internships;
    CREATE TRIGGER on_internship_status_changed
      AFTER UPDATE OF status ON public.internships
      FOR EACH ROW
      WHEN (OLD.status IS DISTINCT FROM NEW.status)
      EXECUTE FUNCTION public.notify_on_internship_status_changed();
  END IF;
END;
$$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'notifications'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications;
  END IF;
EXCEPTION WHEN OTHERS THEN
  NULL;
END;
$$;

NOTIFY pgrst, 'reload schema';
