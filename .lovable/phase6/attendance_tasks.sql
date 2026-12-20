-- Phase 6: attendance without an assigned office, several sessions per day, and the "Awaiting response" task status.
-- Existing rules are kept verbatim; each change below is a single added branch.

ALTER TYPE public.task_status ADD VALUE IF NOT EXISTS 'AWAITING_RESPONSE' AFTER 'IN_PROGRESS';

-- True when an office location is assigned to the user (assignment list or the profile's own office).
CREATE OR REPLACE FUNCTION public.wifs_attendance_office_assigned(_uid uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.employee_locations el WHERE el.user_id=_uid)
      OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=_uid AND p.location_id IS NOT NULL);
$function$;
REVOKE ALL ON FUNCTION public.wifs_attendance_office_assigned(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_attendance_office_assigned(uuid) TO service_role;

-- A1: with no assigned office the location check is skipped; with one it is unchanged.
CREATE OR REPLACE FUNCTION public.authorized_office_for(_uid uuid, _lat double precision, _lon double precision, _accuracy double precision)
 RETURNS TABLE(office_id uuid, dist double precision)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _gps boolean := coalesce((select require_gps from public.organization_settings limit 1), true);
  _slack double precision := least(greatest(coalesce(_accuracy, 0), 0), 30);
  _office uuid; _distance double precision;
BEGIN
  -- No office location assigned to this user: attendance is allowed from anywhere, with no location check.
  IF NOT public.wifs_attendance_office_assigned(_uid) THEN RETURN; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.employee_locations el JOIN public.office_locations o ON o.id=el.location_id WHERE el.user_id=_uid AND o.active) THEN RAISE EXCEPTION 'NO_AUTHORIZED_LOCATION'; END IF;
  IF _lat IS NULL AND _lon IS NULL THEN
    IF _gps THEN RAISE EXCEPTION 'LOCATION_REQUIRED'; END IF;
    RETURN QUERY SELECT o.id, NULL::double precision FROM public.employee_locations el JOIN public.office_locations o ON o.id=el.location_id WHERE el.user_id=_uid AND o.active ORDER BY o.created_at, o.id LIMIT 1;
    RETURN;
  END IF;
  IF _lat IS NULL OR _lon IS NULL OR NOT (_lat BETWEEN -90 AND 90) OR NOT (_lon BETWEEN -180 AND 180) THEN RAISE EXCEPTION 'INVALID_LOCATION'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.employee_locations el JOIN public.office_locations o ON o.id=el.location_id WHERE el.user_id=_uid AND o.active AND o.latitude IS NOT NULL AND o.longitude IS NOT NULL) THEN RAISE EXCEPTION 'OFFICE_NOT_CONFIGURED'; END IF;
  SELECT o.id, public.distance_meters(_lat,_lon,o.latitude,o.longitude) INTO _office, _distance
  FROM public.employee_locations el JOIN public.office_locations o ON o.id=el.location_id
  WHERE el.user_id=_uid AND o.active AND o.latitude IS NOT NULL AND o.longitude IS NOT NULL
    AND public.distance_meters(_lat,_lon,o.latitude,o.longitude) <= o.radius_meters + _slack
  ORDER BY public.distance_meters(_lat,_lon,o.latitude,o.longitude), o.id LIMIT 1;
  IF _office IS NULL THEN RAISE EXCEPTION 'OUTSIDE_OFFICE'; END IF;
  IF _accuracy IS NULL OR NOT (_accuracy BETWEEN 0 AND 150) THEN RAISE EXCEPTION 'POOR_ACCURACY'; END IF;
  RETURN QUERY SELECT _office, _distance;
END; $function$;

-- A1: the app is told not to ask for location when no office is assigned.
CREATE OR REPLACE FUNCTION public.attendance_context()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE _tz text; _gps boolean; _validation jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  SELECT coalesce(timezone,'Asia/Kolkata'),coalesce(require_gps,true) INTO _tz,_gps FROM public.organization_settings LIMIT 1;
  _tz := coalesce(_tz,'Asia/Kolkata'); _gps := coalesce(_gps,true) AND public.wifs_attendance_office_assigned(auth.uid());
  _validation := public.attendance_location_status(NULL,NULL,NULL);
  RETURN jsonb_build_object('timezone',_tz,'today',(now() AT TIME ZONE _tz)::date,'gpsRequired',_gps,'maxAccuracy',(_validation->>'max_accuracy')::integer);
END; $function$;

-- A2/A3: "new_session" adds another entry for the same user and date instead of correcting the existing one.
CREATE OR REPLACE FUNCTION public.admin_save_attendance(_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE _actor uuid:=auth.uid(); _employee uuid; _date date; _checkout_date date; _in_time time; _out_time time; _in timestamptz; _out timestamptz; _tz text; _reason text; _id uuid; _count integer; _before public.attendance; _after public.attendance; _expected timestamptz; _month date; p public.payroll_records; b jsonb; _review jsonb:='[]'::jsonb; _new boolean;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'Only Admin and Super Admin can manage attendance.'; END IF;
  _employee:=(_payload->>'employee_id')::uuid; _date:=(_payload->>'attendance_date')::date;
  _id:=nullif(_payload->>'record_id','')::uuid; _expected:=nullif(_payload->>'expected_updated_at','')::timestamptz;
  _new:=coalesce((_payload->>'new_session')::boolean,false) AND _id IS NULL;
  _reason:=trim(coalesce(_payload->>'reason',''));
  IF length(_reason)=0 THEN RAISE EXCEPTION 'A reason is required for every attendance correction.'; END IF;
  IF length(_reason)>2000 THEN RAISE EXCEPTION 'The correction reason must be 2000 characters or fewer.'; END IF;
  IF _employee IS NULL OR _date IS NULL OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=_employee) THEN RAISE EXCEPTION 'Select an existing user and attendance date.'; END IF;
  SELECT coalesce(timezone,'Asia/Kolkata') INTO _tz FROM public.organization_settings LIMIT 1;
  _tz:=coalesce(_tz,'Asia/Kolkata');
  _in_time:=nullif(_payload->>'check_in_time','')::time; _out_time:=nullif(_payload->>'check_out_time','')::time;
  IF _in_time IS NULL THEN RAISE EXCEPTION 'Check-in time is required.'; END IF;
  _checkout_date:=coalesce(nullif(_payload->>'checkout_date','')::date,_date);
  IF _out_time IS NOT NULL AND (_checkout_date<_date OR _checkout_date>_date+1) THEN RAISE EXCEPTION 'Checkout must be on the attendance date or the following day.'; END IF;
  _in:=(_date+_in_time) AT TIME ZONE _tz;
  _out:=CASE WHEN _out_time IS NULL THEN NULL ELSE (_checkout_date+_out_time) AT TIME ZONE _tz END;
  IF _out IS NOT NULL AND _out<_in THEN RAISE EXCEPTION 'Checkout cannot be earlier than check-in. Select the next day for an overnight session.'; END IF;
  IF _in>now() OR _out>now() THEN RAISE EXCEPTION 'Attendance times cannot be in the future.'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('attendance:'||_employee::text,0));
  IF _id IS NOT NULL THEN
    SELECT * INTO _before FROM public.attendance WHERE id=_id AND employee_id=_employee FOR UPDATE;
    IF _before.id IS NULL THEN RAISE EXCEPTION 'Attendance record not found for this user.'; END IF;
  ELSIF NOT _new THEN
    SELECT count(*) INTO _count FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date;
    IF _count>1 THEN RAISE EXCEPTION 'Multiple sessions exist. Select the session to correct.'; END IF;
    SELECT * INTO _before FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date FOR UPDATE;
  END IF;
  IF _before.id IS NOT NULL AND (_expected IS NULL OR _expected IS DISTINCT FROM _before.updated_at) THEN RAISE EXCEPTION 'Attendance changed since it was loaded. Reload the record before saving.'; END IF;
  IF _before.id IS NOT NULL AND _before.attendance_date<>_date AND EXISTS(SELECT 1 FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date AND id<>_before.id) THEN RAISE EXCEPTION 'This user already has attendance on the destination date. Select that existing record instead.'; END IF;
  IF _out IS NULL AND EXISTS(SELECT 1 FROM public.attendance WHERE employee_id=_employee AND status='checked_in' AND id IS DISTINCT FROM _before.id) THEN RAISE EXCEPTION 'This user already has an open attendance session. Correct or close it first.'; END IF;
  IF EXISTS(SELECT 1 FROM public.attendance a WHERE a.employee_id=_employee AND a.id IS DISTINCT FROM _before.id AND a.check_in_time IS NOT NULL AND tstzrange(a.check_in_time,coalesce(a.check_out_time,'infinity'::timestamptz),'[)') && tstzrange(_in,coalesce(_out,'infinity'::timestamptz),'[)')) THEN RAISE EXCEPTION 'Attendance times overlap another session for this user.'; END IF;
  IF _before.id IS NULL THEN
    INSERT INTO public.attendance(employee_id,attendance_date,check_in_time,check_out_time,status,office_location_id)
    VALUES(_employee,_date,_in,_out,CASE WHEN _out IS NULL THEN 'checked_in'::public.attendance_status ELSE 'checked_out'::public.attendance_status END,(SELECT location_id FROM public.profiles WHERE id=_employee)) RETURNING * INTO _after;
  ELSE
    UPDATE public.attendance SET attendance_date=_date,check_in_time=_in,check_out_time=_out,
      status=CASE WHEN _out IS NULL THEN 'checked_in'::public.attendance_status ELSE 'checked_out'::public.attendance_status END,auto_checked_out=false
      WHERE id=_before.id RETURNING * INTO _after;
  END IF;
  PERFORM public.recalculate_attendance_day(_employee,_date);
  IF _before.id IS NOT NULL AND _before.attendance_date<>_date THEN PERFORM public.recalculate_attendance_day(_employee,_before.attendance_date); END IF;
  SELECT * INTO _after FROM public.attendance WHERE id=_after.id;
  FOR p IN SELECT * FROM public.payroll_records WHERE employee_id=_employee AND (month=date_trunc('month',_date)::date OR month=date_trunc('month',_before.attendance_date)::date) ORDER BY month FOR UPDATE LOOP
    IF p.status='draft' THEN
      b:=public.compute_payroll(_employee,p.month);
      UPDATE public.payroll_records SET gross_salary=coalesce((b->>'prorated_base')::numeric,0),total_deductions=coalesce((b->>'total_deductions')::numeric,0),net_salary=coalesce((b->>'net_salary')::numeric,0),breakdown=b,generated_at=now() WHERE id=p.id;
    ELSE
      UPDATE public.payroll_records SET breakdown=breakdown||jsonb_build_object('attendance_review_required',true,'attendance_corrected_at',now()) WHERE id=p.id;
      _review:=_review||jsonb_build_array(p.month);
    END IF;
  END LOOP;
  INSERT INTO public.audit_logs(actor_id,action,entity,entity_id,details)
  VALUES(_actor,CASE WHEN _before.id IS NULL THEN 'ATTENDANCE_ADMIN_CREATED' ELSE 'ATTENDANCE_ADMIN_UPDATED' END,'attendance',_after.id,
    jsonb_build_object('employee_id',_employee,'reason',_reason,'before',CASE WHEN _before.id IS NULL THEN NULL ELSE to_jsonb(_before) END,'after',to_jsonb(_after),'payroll_review_months',_review));
  RETURN jsonb_build_object('record',to_jsonb(_after),'payroll_review_months',_review);
END; $function$;
