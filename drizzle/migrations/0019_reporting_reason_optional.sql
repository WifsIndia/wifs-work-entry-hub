-- Make the reporting change reason optional.
-- The reason is still stored when given; a blank reason is now allowed everywhere.

ALTER TABLE public.reporting_history ALTER COLUMN reason DROP NOT NULL;

CREATE OR REPLACE FUNCTION public.wifs_guard_reporting_link_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _employee_role public.app_role;
  _manager_role public.app_role;
BEGIN
  IF _actor IS NOT NULL AND (NOT public.is_admin(_actor) OR ((TG_OP = 'INSERT' AND NEW.employee_id = _actor) AND NOT public.is_super_admin(_actor))) THEN
    RAISE EXCEPTION 'REPORTING_CHANGE_NOT_ALLOWED';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.employee_id = NEW.manager_id THEN RAISE EXCEPTION 'REPORTING_SELF_NOT_ALLOWED'; END IF;
    _employee_role := public.wifs_reporting_role(NEW.employee_id);
    _manager_role := public.wifs_reporting_role(NEW.manager_id);
    IF _employee_role IS NULL OR _manager_role IS NULL
       OR NOT public.wifs_reporting_role_allowed(_employee_role, _manager_role) THEN
      RAISE EXCEPTION 'INVALID_REPORTING_MANAGER';
    END IF;
    IF public.wifs_reporting_would_cycle(NEW.employee_id, NEW.manager_id) THEN RAISE EXCEPTION 'REPORTING_CYCLE'; END IF;
    RETURN NEW;
  END IF;
  RETURN OLD;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_guard_reporting_profile_manager()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _employee_role public.app_role;
  _manager_role public.app_role;
BEGIN
  IF NEW.manager_id IS NOT DISTINCT FROM OLD.manager_id THEN RETURN NEW; END IF;
  IF _actor IS NOT NULL AND (NOT public.is_admin(_actor) OR (NEW.id = _actor AND NOT public.is_super_admin(_actor))) THEN
    RAISE EXCEPTION 'REPORTING_CHANGE_NOT_ALLOWED';
  END IF;
  IF NEW.manager_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.employee_managers em WHERE em.employee_id = NEW.id AND em.manager_id = NEW.manager_id) THEN
    _employee_role := public.wifs_reporting_role(NEW.id);
    _manager_role := public.wifs_reporting_role(NEW.manager_id);
    IF _employee_role IS NULL OR _manager_role IS NULL
       OR NOT public.wifs_reporting_role_allowed(_employee_role, _manager_role) THEN
      RAISE EXCEPTION 'INVALID_REPORTING_MANAGER';
    END IF;
    IF public.wifs_reporting_would_cycle(NEW.id, NEW.manager_id) THEN RAISE EXCEPTION 'REPORTING_CYCLE'; END IF;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_update_user_reporting(_employee uuid, _manager_ids uuid[], _reason text, _new_role app_role DEFAULT NULL::app_role)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _current_role public.app_role;
  _effective_role public.app_role;
  _old_primary uuid;
  _new_primary uuid;
  _old_ids uuid[];
  _new_ids uuid[] := coalesce(_manager_ids, '{}'::uuid[]);
  _old_sorted uuid[];
  _new_sorted uuid[];
  _reporting_changed boolean;
  _role_changed boolean := false;
  _manager uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'REPORTING_CHANGE_NOT_ALLOWED'; END IF;
  IF _employee = _actor AND NOT public.is_super_admin(_actor) THEN RAISE EXCEPTION 'REPORTING_CHANGE_NOT_ALLOWED'; END IF;
  IF cardinality(_new_ids) > 500 OR EXISTS (SELECT 1 FROM unnest(_new_ids) ids WHERE ids IS NULL)
     OR cardinality(_new_ids) <> (SELECT count(DISTINCT ids) FROM unnest(_new_ids) ids) THEN
    RAISE EXCEPTION 'INVALID_REPORTING_MANAGER';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('wifs_reporting_graph', 0));
  SELECT p.manager_id INTO _old_primary FROM public.profiles p WHERE p.id = _employee FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'USER_NOT_FOUND'; END IF;
  _current_role := public.wifs_reporting_role(_employee);
  _effective_role := coalesce(_new_role, _current_role);
  IF _effective_role IS NULL THEN RAISE EXCEPTION 'USER_ROLE_REQUIRED'; END IF;
  IF _new_role IS NOT NULL AND _new_role IS DISTINCT FROM _current_role THEN
    IF _current_role = 'super_admin' AND _new_role <> 'super_admin' THEN RAISE EXCEPTION 'SUPER_ADMIN_PROTECTED'; END IF;
    IF _new_role = 'super_admin' AND NOT public.is_super_admin(_actor) THEN RAISE EXCEPTION 'ONLY_SUPER_ADMIN'; END IF;
    _role_changed := true;
  END IF;
  _new_primary := _new_ids[1];
  SELECT coalesce(array_agg(manager_id ORDER BY manager_id), '{}'::uuid[]) INTO _old_ids
  FROM (
    SELECT em.manager_id FROM public.employee_managers em WHERE em.employee_id = _employee
    UNION SELECT _old_primary WHERE _old_primary IS NOT NULL
  ) existing_links;
  SELECT coalesce(array_agg(id ORDER BY id), '{}'::uuid[]) INTO _old_sorted FROM unnest(_old_ids) id;
  SELECT coalesce(array_agg(id ORDER BY id), '{}'::uuid[]) INTO _new_sorted FROM unnest(_new_ids) id;
  _reporting_changed := _old_sorted IS DISTINCT FROM _new_sorted OR _old_primary IS DISTINCT FROM _new_primary;
  IF _why IS NOT NULL AND length(_why) > 1000 THEN RAISE EXCEPTION 'INVALID_REPORTING_REASON'; END IF;

  IF _role_changed AND EXISTS (
    SELECT 1 FROM (
      SELECT em.employee_id FROM public.employee_managers em WHERE em.manager_id = _employee
      UNION SELECT p.id FROM public.profiles p WHERE p.manager_id = _employee
    ) reports
    WHERE NOT public.wifs_reporting_role_allowed(public.wifs_reporting_role(reports.employee_id), _effective_role)
  ) THEN RAISE EXCEPTION 'REPORTING_ROLE_CHANGE_CONFLICT'; END IF;

  FOREACH _manager IN ARRAY _new_ids LOOP
    IF _manager = _employee THEN RAISE EXCEPTION 'REPORTING_SELF_NOT_ALLOWED'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = _manager) THEN RAISE EXCEPTION 'INVALID_REPORTING_MANAGER'; END IF;
    IF _role_changed OR NOT (_manager = ANY(_old_ids)) THEN
      IF NOT public.wifs_reporting_role_allowed(_effective_role, public.wifs_reporting_role(_manager)) THEN
        RAISE EXCEPTION 'INVALID_REPORTING_MANAGER';
      END IF;
      IF NOT (_manager = ANY(_old_ids)) AND public.wifs_reporting_would_cycle(_employee, _manager) THEN
        RAISE EXCEPTION 'REPORTING_CYCLE';
      END IF;
    END IF;
  END LOOP;

  IF NOT _reporting_changed AND NOT _role_changed THEN
    RETURN jsonb_build_object('changed', false, 'reporting_changed', false, 'role_changed', false);
  END IF;
  IF _reporting_changed THEN PERFORM set_config('wifs.reporting_change_reason', coalesce(_why, ''), true); END IF;
  IF _role_changed THEN
    PERFORM set_config('wifs.reporting_role_change', 'true', true);
    DELETE FROM public.user_roles WHERE user_id = _employee AND role <> 'super_admin';
    INSERT INTO public.user_roles(user_id, role) VALUES (_employee, _new_role) ON CONFLICT DO NOTHING;
    PERFORM set_config('wifs.reporting_role_change', '', true);
  END IF;

  IF _reporting_changed THEN
    UPDATE public.reporting_history rh SET end_date = current_date
    WHERE rh.employee_id = _employee AND rh.end_date IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM unnest(_new_ids) WITH ORDINALITY desired(manager_id, ord)
        WHERE desired.manager_id = rh.manager_id AND (desired.ord = 1) = rh.is_primary
      );
    UPDATE public.profiles SET manager_id = _new_primary WHERE id = _employee;
    DELETE FROM public.employee_managers em
    WHERE em.employee_id = _employee AND NOT (em.manager_id = ANY(_new_ids));
    INSERT INTO public.employee_managers(employee_id, manager_id)
    SELECT _employee, desired.manager_id FROM unnest(_new_ids) WITH ORDINALITY desired(manager_id, ord)
    ON CONFLICT (employee_id, manager_id) DO NOTHING;
    INSERT INTO public.reporting_history(employee_id, manager_id, is_primary, start_date, created_by, reason)
    SELECT _employee, desired.manager_id, desired.ord = 1, current_date, _actor, _why
    FROM unnest(_new_ids) WITH ORDINALITY desired(manager_id, ord)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.reporting_history rh
      WHERE rh.employee_id = _employee AND rh.manager_id = desired.manager_id AND rh.end_date IS NULL
        AND rh.is_primary = (desired.ord = 1)
    );
    PERFORM set_config('wifs.reporting_change_reason', '', true);
  END IF;
  RETURN jsonb_build_object('changed', true, 'reporting_changed', _reporting_changed, 'role_changed', _role_changed);
END;
$function$;
