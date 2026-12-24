-- Fix infinite recursion (42P17) between `public.students` and
-- `public.faculty_mentor_assignments` RLS policies by using a SECURITY DEFINER
-- helper function and replacing any legacy recursive policies on both tables.

CREATE OR REPLACE FUNCTION public.is_current_user_student_record(p_student_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = p_student_id AND s.user_id = auth.uid()
    );
$$;

REVOKE ALL ON FUNCTION public.is_current_user_student_record(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_current_user_student_record(uuid) TO authenticated, service_role;

DO $$
DECLARE
  v_pol record;
BEGIN
  IF to_regclass('public.faculty_mentor_assignments') IS NOT NULL THEN
    ALTER TABLE public.faculty_mentor_assignments ENABLE ROW LEVEL SECURITY;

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
