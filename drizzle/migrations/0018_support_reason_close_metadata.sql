-- Support assignment reasons become optional.
-- The reason box on the Edit user dialog and on the Support Assignments page
-- no longer blocks a change; the reason is still stored when one is given.

ALTER TABLE public.support_assignments ALTER COLUMN reason DROP NOT NULL;

CREATE OR REPLACE FUNCTION public.wifs_guard_support_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := (select auth.uid());
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN
    RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_HISTORY_CANNOT_BE_DELETED' USING ERRCODE = '42501';
  ELSIF TG_OP = 'INSERT' THEN
    IF NEW.created_by IS DISTINCT FROM _actor THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CREATOR_MISMATCH' USING ERRCODE = '42501';
    END IF;
    IF NEW.end_date IS NOT NULL OR NEW.end_reason IS NOT NULL OR NEW.ended_by IS NOT NULL THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_MUST_START_ACTIVE' USING ERRCODE = '23514';
    END IF;
    IF NEW.subject_id = NEW.helper_id THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SELF_NOT_ALLOWED' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.subject_id
        AND ur.role IN ('ado', 'agent', 'company_manager')
    ) THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_INVALID_SUBJECT_ROLE' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.helper_id
        AND ur.role IN ('employee', 'manager', 'company_manager')
    ) THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_INVALID_HELPER_ROLE' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    IF OLD.end_date IS NOT NULL OR NEW.end_date IS NULL THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_ALREADY_CLOSED' USING ERRCODE = '42501';
    END IF;
    IF NEW.ended_by IS DISTINCT FROM _actor THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CLOSE_NOT_ALLOWED' USING ERRCODE = '42501';
    END IF;
    IF (to_jsonb(NEW) - ARRAY['end_date', 'end_reason', 'ended_by'])
       IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['end_date', 'end_reason', 'ended_by']) THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_HISTORY_IS_IMMUTABLE' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_OPERATION_NOT_SUPPORTED' USING ERRCODE = '42501';
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_support_add_helper(_subject uuid, _helper uuid, _reason text, _is_primary boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _old_primary uuid;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0));
  PERFORM 1 FROM public.profiles p WHERE p.id = _subject FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SUBJECT_NOT_FOUND'; END IF;
  IF EXISTS (SELECT 1 FROM public.support_assignments sa WHERE sa.subject_id = _subject AND sa.helper_id = _helper AND sa.end_date IS NULL) THEN
    RAISE EXCEPTION 'SUPPORT_HELPER_ALREADY_ACTIVE';
  END IF;
  IF coalesce(_is_primary, false) THEN
    UPDATE public.support_assignments sa
      SET end_date = current_date, end_reason = _why, ended_by = _actor
      WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary
      RETURNING sa.helper_id INTO _old_primary;
  END IF;
  INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
    VALUES (_subject, _helper, coalesce(_is_primary, false), _actor, _why)
    RETURNING id INTO _new_id;
  IF coalesce(_is_primary, false) AND _old_primary IS NOT NULL THEN
    INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
      VALUES (_subject, _old_primary, false, _actor, _why);
  END IF;
  RETURN _new_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_support_remove_helper(_subject uuid, _helper uuid, _reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0));
  PERFORM 1 FROM public.profiles p WHERE p.id = _subject FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SUBJECT_NOT_FOUND'; END IF;
  SELECT sa.* INTO _assignment FROM public.support_assignments sa
    WHERE sa.subject_id = _subject AND sa.helper_id = _helper AND sa.end_date IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_HELPER_NOT_ACTIVE'; END IF;
  UPDATE public.support_assignments
    SET end_date = current_date, end_reason = _why, ended_by = _actor
    WHERE id = _assignment.id;
  RETURN _assignment.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_support_transfer_helper(_subject uuid, _old_helper uuid, _new_helper uuid, _reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _old_helper IS NULL OR _new_helper IS NULL OR _old_helper = _new_helper THEN
    RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USERS_INVALID';
  END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0));
  PERFORM 1 FROM public.profiles p WHERE p.id = _subject FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SUBJECT_NOT_FOUND'; END IF;
  SELECT sa.* INTO _assignment FROM public.support_assignments sa
    WHERE sa.subject_id = _subject AND sa.helper_id = _old_helper AND sa.end_date IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_HELPER_NOT_ACTIVE'; END IF;
  IF EXISTS (SELECT 1 FROM public.support_assignments sa WHERE sa.subject_id = _subject AND sa.helper_id = _new_helper AND sa.end_date IS NULL) THEN
    RAISE EXCEPTION 'SUPPORT_HELPER_ALREADY_ACTIVE';
  END IF;
  UPDATE public.support_assignments
    SET end_date = current_date, end_reason = _why, ended_by = _actor
    WHERE id = _assignment.id;
  INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
    VALUES (_subject, _new_helper, _assignment.is_primary, _actor, _why)
    RETURNING id INTO _new_id;
  RETURN _new_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_support_change_primary(_subject uuid, _helper uuid, _reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
  _old_primary public.support_assignments%ROWTYPE;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0));
  PERFORM 1 FROM public.profiles p WHERE p.id = _subject FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SUBJECT_NOT_FOUND'; END IF;
  SELECT sa.* INTO _assignment FROM public.support_assignments sa
    WHERE sa.subject_id = _subject AND sa.helper_id = _helper AND sa.end_date IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_HELPER_NOT_ACTIVE'; END IF;
  IF _assignment.is_primary THEN RETURN _assignment.id; END IF;
  SELECT sa.* INTO _old_primary FROM public.support_assignments sa
    WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary FOR UPDATE;
  IF FOUND THEN
    UPDATE public.support_assignments
      SET end_date = current_date, end_reason = _why, ended_by = _actor
      WHERE id = _old_primary.id;
    INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
      VALUES (_subject, _old_primary.helper_id, false, _actor, _why);
  END IF;
  UPDATE public.support_assignments
    SET end_date = current_date, end_reason = _why, ended_by = _actor
    WHERE id = _assignment.id;
  INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
    VALUES (_subject, _helper, true, _actor, _why)
    RETURNING id INTO _new_id;
  RETURN _new_id;
END;
$function$;

-- A closed assignment no longer has to carry a reason: the check that forced one
-- when an assignment was ended is replaced by one that only requires the closer.
ALTER TABLE public.support_assignments DROP CONSTRAINT IF EXISTS support_assignments_close_metadata;
ALTER TABLE public.support_assignments ADD CONSTRAINT support_assignments_close_metadata
  CHECK ((end_date IS NULL AND end_reason IS NULL AND ended_by IS NULL)
      OR (end_date IS NOT NULL AND ended_by IS NOT NULL));
