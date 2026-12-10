-- Fix progress_updates schema, RLS policies (supporting students.id / approved /
-- active internships), and automatic internships.progress sync trigger.

CREATE TABLE IF NOT EXISTS public.progress_updates (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  client_ref    uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  internship_id uuid NOT NULL REFERENCES public.internships(id) ON DELETE CASCADE,
  student_id    uuid NOT NULL,
  note          text NOT NULL DEFAULT '',
  percent       int NOT NULL CHECK (percent BETWEEN 0 AND 100),
  latitude      double precision,
  longitude     double precision,
  accuracy_m    double precision,
  captured_at   timestamptz NOT NULL DEFAULT now(),
  created_at    timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.progress_updates
  ADD COLUMN IF NOT EXISTS client_ref uuid,
  ADD COLUMN IF NOT EXISTS latitude double precision,
  ADD COLUMN IF NOT EXISTS longitude double precision,
  ADD COLUMN IF NOT EXISTS accuracy_m double precision,
  ADD COLUMN IF NOT EXISTS captured_at timestamptz;

UPDATE public.progress_updates
SET client_ref = gen_random_uuid()
WHERE client_ref IS NULL;

UPDATE public.progress_updates
SET captured_at = COALESCE(created_at, now())
WHERE captured_at IS NULL;

ALTER TABLE public.progress_updates
  ALTER COLUMN client_ref SET DEFAULT gen_random_uuid(),
  ALTER COLUMN client_ref SET NOT NULL,
  ALTER COLUMN captured_at SET DEFAULT now(),
  ALTER COLUMN captured_at SET NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS progress_updates_client_ref_key
  ON public.progress_updates (client_ref);

CREATE INDEX IF NOT EXISTS progress_updates_internship_captured_at_idx
  ON public.progress_updates (internship_id, captured_at DESC);

ALTER TABLE public.progress_updates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "progress read" ON public.progress_updates;
CREATE POLICY "progress read" ON public.progress_updates
  FOR SELECT TO authenticated
  USING (
    student_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.students s
      WHERE s.id = progress_updates.student_id AND s.user_id = auth.uid()
    )
    OR public.current_role_of_user() IN ('faculty', 'tnp', 'industry', 'admin')
  );

DROP POLICY IF EXISTS "progress insert own" ON public.progress_updates;
DROP POLICY IF EXISTS "Students log progress on approved internships" ON public.progress_updates;
CREATE POLICY "progress insert own" ON public.progress_updates
  FOR INSERT TO authenticated
  WITH CHECK (
    (
      student_id = auth.uid()
      OR EXISTS (
        SELECT 1 FROM public.students s
        WHERE s.id = progress_updates.student_id AND s.user_id = auth.uid()
      )
    )
    AND EXISTS (
      SELECT 1
      FROM public.internships i
      WHERE i.id = progress_updates.internship_id
        AND (
          i.student_id = auth.uid()
          OR EXISTS (
            SELECT 1 FROM public.students s
            WHERE s.id = i.student_id AND s.user_id = auth.uid()
          )
        )
        AND (
          LOWER(COALESCE(i.status::text, '')) IN ('approved', 'active', 'completed', 'verified')
          OR EXISTS (
            SELECT 1 FROM public.approval_reviews ar
            WHERE ar.internship_id = i.id AND LOWER(ar.status::text) = 'approved'
          )
        )
    )
  );

GRANT SELECT, INSERT ON public.progress_updates TO authenticated;

-- Keep internships.progress automatically synced when a student logs progress
CREATE OR REPLACE FUNCTION public.sync_internship_progress_from_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.internships
  SET progress = GREATEST(COALESCE(progress, 0), COALESCE(NEW.percent, 0)),
      updated_at = now()
  WHERE id = NEW.internship_id;
  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_internship_progress ON public.progress_updates;
CREATE TRIGGER trg_sync_internship_progress
  AFTER INSERT ON public.progress_updates
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_internship_progress_from_update();

NOTIFY pgrst, 'reload schema';
