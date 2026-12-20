CREATE OR REPLACE FUNCTION public.can_access_company(_actor uuid, _company uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select _company is null or public.is_hr_or_admin(_actor) or public.in_company(_actor, _company)
$$;

DROP POLICY IF EXISTS "view permitted tasks" ON public.tasks;
DROP POLICY IF EXISTS "managers create tasks" ON public.tasks;
DROP POLICY IF EXISTS "managers manage tasks" ON public.tasks;
DROP POLICY IF EXISTS "managers delete tasks" ON public.tasks;
CREATE POLICY "view permitted tasks" ON public.tasks FOR SELECT TO authenticated USING (
  public.is_super_admin(auth.uid()) or assignee_id = auth.uid() or created_by = auth.uid()
  or (public.has_permission(auth.uid(),'tasks','view') and public.can_view_employee(auth.uid(), assignee_id)
      and public.in_company_scope(auth.uid(), assignee_id)));
CREATE POLICY "managers create tasks" ON public.tasks FOR INSERT TO authenticated WITH CHECK (
  public.is_super_admin(auth.uid()) or (
    public.has_permission(auth.uid(),'tasks','create') and public.in_company_scope(auth.uid(), assignee_id)
    and (public.is_admin(auth.uid()) or (public.has_role(auth.uid(),'manager') and public.is_manager_of(auth.uid(), assignee_id)))));
CREATE POLICY "managers manage tasks" ON public.tasks FOR UPDATE TO authenticated
  USING (public.is_super_admin(auth.uid()) or (public.has_permission(auth.uid(),'tasks','edit')
    and public.in_company_scope(auth.uid(), assignee_id)
    and (public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), assignee_id))))
  WITH CHECK (public.is_super_admin(auth.uid()) or (public.has_permission(auth.uid(),'tasks','edit')
    and public.in_company_scope(auth.uid(), assignee_id)
    and (public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), assignee_id))));
CREATE POLICY "managers delete tasks" ON public.tasks FOR DELETE TO authenticated USING (
  public.is_super_admin(auth.uid()) or (public.has_permission(auth.uid(),'tasks','delete')
    and public.in_company_scope(auth.uid(), assignee_id)
    and (public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), assignee_id))));

DROP POLICY IF EXISTS "read task comments" ON public.task_comments;
DROP POLICY IF EXISTS "write task comments" ON public.task_comments;
CREATE POLICY "read task comments" ON public.task_comments FOR SELECT TO authenticated
  USING (exists (select 1 from public.tasks t where t.id = task_id));
CREATE POLICY "write task comments" ON public.task_comments FOR INSERT TO authenticated
  WITH CHECK (author_id = auth.uid() and exists (select 1 from public.tasks t where t.id = task_id));

CREATE TABLE public.task_history (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null references public.tasks(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  change text not null,
  created_at timestamptz not null default now()
);
GRANT SELECT ON public.task_history TO authenticated;
GRANT ALL ON public.task_history TO service_role;
ALTER TABLE public.task_history ENABLE ROW LEVEL SECURITY;
CREATE POLICY "read task history" ON public.task_history FOR SELECT TO authenticated
  USING (exists (select 1 from public.tasks t where t.id = task_id));
CREATE INDEX task_history_task_idx ON public.task_history(task_id, created_at);

CREATE OR REPLACE FUNCTION public.log_task_history()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
declare _a uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Task created');
    return new;
  end if;
  if new.status is distinct from old.status then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Status: ' || replace(old.status::text,'_',' ') || ' → ' || replace(new.status::text,'_',' ')); end if;
  if new.progress is distinct from old.progress then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Progress: ' || old.progress || '% → ' || new.progress || '%'); end if;
  if new.assignee_id is distinct from old.assignee_id then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Reassigned to ' || coalesce((select full_name from public.profiles where id = new.assignee_id),'—')); end if;
  if new.priority is distinct from old.priority then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Priority: ' || old.priority || ' → ' || new.priority); end if;
  if new.due_date is distinct from old.due_date then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Due date: ' || coalesce(old.due_date::text,'none') || ' → ' || coalesce(new.due_date::text,'none')); end if;
  if new.title is distinct from old.title or new.description is distinct from old.description then
    insert into public.task_history(task_id, actor_id, change) values (new.id, _a, 'Details edited'); end if;
  return new;
end; $$;
CREATE TRIGGER tasks_history AFTER INSERT OR UPDATE ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.log_task_history();

ALTER TABLE public.daily_work_logs ADD COLUMN task_id uuid references public.tasks(id) on delete set null;
ALTER TABLE public.daily_work_logs ADD COLUMN status text check (status in ('IN_PROGRESS','COMPLETED','BLOCKED'));
DROP POLICY IF EXISTS "view permitted work logs" ON public.daily_work_logs;
DROP POLICY IF EXISTS "own work logs write" ON public.daily_work_logs;
DROP POLICY IF EXISTS "own work logs update" ON public.daily_work_logs;
DROP POLICY IF EXISTS "own work logs delete" ON public.daily_work_logs;
CREATE POLICY "view permitted work logs" ON public.daily_work_logs FOR SELECT TO authenticated USING (
  employee_id = auth.uid() or public.is_super_admin(auth.uid())
  or (public.has_permission(auth.uid(),'work_logs','view') and public.can_view_employee(auth.uid(), employee_id)
      and public.in_company_scope(auth.uid(), employee_id)));
CREATE POLICY "own work logs write" ON public.daily_work_logs FOR INSERT TO authenticated WITH CHECK (
  employee_id = auth.uid() and public.has_permission(auth.uid(),'work_logs','create')
  and log_date <= (now() at time zone 'Asia/Kolkata')::date
  and (task_id is null or exists (select 1 from public.tasks t where t.id = task_id)));
CREATE POLICY "own work logs update" ON public.daily_work_logs FOR UPDATE TO authenticated
  USING (employee_id = auth.uid() and public.has_permission(auth.uid(),'work_logs','edit'))
  WITH CHECK (employee_id = auth.uid() and log_date <= (now() at time zone 'Asia/Kolkata')::date
    and (task_id is null or exists (select 1 from public.tasks t where t.id = task_id)));
CREATE POLICY "own work logs delete" ON public.daily_work_logs FOR DELETE TO authenticated
  USING (employee_id = auth.uid() and public.has_permission(auth.uid(),'work_logs','delete'));

CREATE TABLE public.document_folders (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  parent_id uuid references public.document_folders(id) on delete cascade,
  company_id uuid references public.companies(id) on delete set null,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
CREATE TABLE public.documents (
  id uuid primary key default gen_random_uuid(),
  folder_id uuid references public.document_folders(id) on delete cascade,
  company_id uuid references public.companies(id) on delete set null,
  name text not null check (length(trim(name)) between 1 and 255),
  file_path text not null unique,
  mime_type text,
  size_bytes bigint not null default 0,
  uploaded_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.document_folders TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.documents TO authenticated;
GRANT ALL ON public.document_folders TO service_role;
GRANT ALL ON public.documents TO service_role;
ALTER TABLE public.document_folders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER document_folders_updated_at BEFORE UPDATE ON public.document_folders FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER documents_updated_at BEFORE UPDATE ON public.documents FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE INDEX documents_folder_idx ON public.documents(folder_id);

CREATE POLICY "folders view" ON public.document_folders FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(),'documents','view') and public.can_access_company(auth.uid(), company_id));
CREATE POLICY "folders create" ON public.document_folders FOR INSERT TO authenticated
  WITH CHECK (created_by = auth.uid() and public.has_permission(auth.uid(),'documents','create') and public.can_access_company(auth.uid(), company_id));
CREATE POLICY "folders edit" ON public.document_folders FOR UPDATE TO authenticated
  USING (public.has_permission(auth.uid(),'documents','edit') and public.can_access_company(auth.uid(), company_id))
  WITH CHECK (public.has_permission(auth.uid(),'documents','edit') and public.can_access_company(auth.uid(), company_id));
CREATE POLICY "folders delete" ON public.document_folders FOR DELETE TO authenticated
  USING (public.has_permission(auth.uid(),'documents','delete') and public.can_access_company(auth.uid(), company_id));

CREATE POLICY "documents files read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'documents' and exists (select 1 from public.documents d where d.file_path = storage.objects.name));
CREATE POLICY "documents files upload" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'documents' and public.has_permission(auth.uid(),'documents','create'));
CREATE POLICY "documents files delete" ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'documents' and public.has_permission(auth.uid(),'documents','delete'));

CREATE OR REPLACE FUNCTION public.can_view_employee(_viewer uuid, _employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select _viewer = _employee
      or public.is_hr_or_admin(_viewer)
      or ((public.is_manager_of(_viewer, _employee) or public.is_in_hierarchy(_viewer, _employee))
          and (not public.has_role(_viewer,'manager') or public.in_company_scope(_viewer, _employee)));
$$;

DROP POLICY IF EXISTS "review leave" ON public.leave_requests;
CREATE POLICY "review leave" ON public.leave_requests FOR UPDATE TO authenticated
  USING (public.is_hr_or_admin(auth.uid()) or (public.is_manager_of(auth.uid(), employee_id)
    and (not public.has_role(auth.uid(),'manager') or (public.has_permission(auth.uid(),'leave','approve') and public.in_company_scope(auth.uid(), employee_id)))));

alter table public.documents add column if not exists employee_id uuid references public.profiles(id) on delete cascade;
create index if not exists documents_employee_idx on public.documents(employee_id);

create or replace function public.can_manage_employee_docs(_actor uuid, _emp uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_super_admin(_actor) or (public.is_hr_or_admin(_actor)
    and public.can_view_employee(_actor,_emp) and public.in_company_scope(_actor,_emp))
$$;

create policy "documents view" on public.documents for select to authenticated using (
  case when employee_id is null
    then public.has_permission(auth.uid(),'documents','view') and public.can_access_company(auth.uid(), company_id)
    else employee_id = auth.uid() or (public.has_permission(auth.uid(),'documents','view')
      and public.can_view_employee(auth.uid(), employee_id) and public.in_company_scope(auth.uid(), employee_id))
  end);
create policy "documents create" on public.documents for insert to authenticated with check (
  uploaded_by = auth.uid() and public.has_permission(auth.uid(),'documents','create')
  and public.can_access_company(auth.uid(), company_id)
  and (employee_id is null or public.can_manage_employee_docs(auth.uid(), employee_id)));
create policy "documents edit" on public.documents for update to authenticated
using (public.has_permission(auth.uid(),'documents','edit') and public.can_access_company(auth.uid(), company_id)
  and (employee_id is null or public.can_manage_employee_docs(auth.uid(), employee_id)))
with check (public.has_permission(auth.uid(),'documents','edit') and public.can_access_company(auth.uid(), company_id)
  and (employee_id is null or public.can_manage_employee_docs(auth.uid(), employee_id)));
create policy "documents delete" on public.documents for delete to authenticated using (
  public.has_permission(auth.uid(),'documents','delete') and public.can_access_company(auth.uid(), company_id)
  and (employee_id is null or public.can_manage_employee_docs(auth.uid(), employee_id)));

alter table public.leave_policy_sets add column if not exists notify_user_ids uuid[] not null default '{}';

create or replace function public.leave_prevent_overlap()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.leave_requests l where l.employee_id = new.employee_id
      and l.status in ('PENDING','APPROVED') and l.start_date <= new.end_date and l.end_date >= new.start_date) then
    raise exception 'LEAVE_OVERLAP';
  end if;
  return new;
end; $$;
drop trigger if exists leave_overlap on public.leave_requests;
create trigger leave_overlap before insert on public.leave_requests for each row execute function public.leave_prevent_overlap();

create or replace function public.notify_leave_submitted()
returns trigger language plpgsql security definer set search_path = public as $$
declare p public.profiles; _extra uuid[];
begin
  select * into p from public.profiles where id = new.employee_id;
  select notify_user_ids into _extra from public.leave_policy_sets where id = p.leave_policy_id and active;
  insert into public.notifications (user_id, title, body, link)
  select distinct r.id, 'Leave request: ' || p.full_name,
    new.start_date::text || case when new.end_date <> new.start_date then ' to ' || new.end_date::text else '' end
      || case when new.half_day then ' (half day)' else '' end || ' · ' || lower(new.status::text), '/leave'
  from public.profiles r
  where r.status = 'active' and r.id <> new.employee_id
    and (r.id = p.manager_id or r.id = any(coalesce(_extra, '{}')))
    and public.can_view_employee(r.id, new.employee_id);
  return new;
end; $$;
drop trigger if exists leave_notify_submitted on public.leave_requests;
create trigger leave_notify_submitted after insert on public.leave_requests for each row execute function public.notify_leave_submitted();

alter table public.role_permissions drop constraint role_permissions_module_check;
alter table public.role_permissions add constraint role_permissions_module_check check (module = any (array['dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs','documents','announcements','notifications','companies','business_activity','audit_logs','useful_links']));

create table public.useful_links (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 120),
  description text,
  url text not null check (url ~* '^https?://'),
  roles public.app_role[] not null default '{}',
  active boolean not null default true,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
grant select, insert, update, delete on public.useful_links to authenticated;
grant all on public.useful_links to service_role;
alter table public.useful_links enable row level security;
create trigger useful_links_updated_at before update on public.useful_links for each row execute function public.set_updated_at();

create policy "useful links view" on public.useful_links for select to authenticated using (
  public.has_permission(auth.uid(),'useful_links','edit')
  or (active and public.has_permission(auth.uid(),'useful_links','view')
      and (public.is_super_admin(auth.uid()) or roles && array(select role from public.user_roles where user_id = auth.uid()))));
create policy "useful links create" on public.useful_links for insert to authenticated
  with check (public.has_permission(auth.uid(),'useful_links','create'));
create policy "useful links edit" on public.useful_links for update to authenticated
  using (public.has_permission(auth.uid(),'useful_links','edit'))
  with check (public.has_permission(auth.uid(),'useful_links','edit'));
create policy "useful links delete" on public.useful_links for delete to authenticated
  using (public.has_permission(auth.uid(),'useful_links','delete'));

insert into public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
select r.id, 'useful_links', true,
  r.base_role in ('super_admin','admin','hr','manager'), r.base_role in ('super_admin','admin','hr','manager'),
  r.base_role in ('super_admin','admin','hr','manager'), false
from public.roles r where r.base_role is not null
on conflict do nothing;

alter table public.profiles add column if not exists username text;
alter table public.profiles add constraint profiles_username_format check (username is null or username ~ '^[a-z0-9._-]{3,30}$');
create unique index if not exists profiles_username_unique on public.profiles (lower(username));

create or replace function public.guard_profile_username()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.username is distinct from old.username and auth.uid() is not null and not public.is_hr_or_admin(auth.uid()) then
    new.username := old.username;
  end if;
  if new.username is not null then new.username := lower(new.username); end if;
  return new;
end; $$;
drop trigger if exists profiles_username_guard on public.profiles;
create trigger profiles_username_guard before update on public.profiles for each row execute function public.guard_profile_username();

CREATE OR REPLACE FUNCTION public.can_assign_leave_policy(_actor uuid, _target uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  select public.is_super_admin(_actor) or (
    _actor <> _target and (public.has_role(_actor,'admin') or public.has_role(_actor,'hr'))
    and public.has_permission(_actor,'leave','edit')
    and (public.shares_company(_actor,_target) or not exists (select 1 from public.user_companies where user_id = _target))
  )
$function$;

CREATE OR REPLACE FUNCTION public.employee_working_day_count(_start date, _end date, _employee uuid)
 RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare _wd int[]; _loc uuid; _pol uuid;
begin
  select location_id, leave_policy_id into _loc, _pol from public.profiles where id = _employee;
  if _pol is not null then
    select array(select unnest(working_days)::int) into _wd from public.leave_policy_sets where id = _pol;
  end if;
  if _wd is null then
    select array(select case when x = 0 then 7 else x end from unnest(working_days) x) into _wd from public.organization_settings limit 1;
  end if;
  _wd := coalesce(_wd, '{1,2,3,4,5,6}'::int[]);
  return (select count(*)::numeric from generate_series(_start, _end, interval '1 day') g(d)
    where extract(isodow from g.d)::int = any(_wd)
      and not exists (select 1 from public.holidays h where h.active and h.mandatory and h.holiday_date = g.d::date
        and (h.location_id is null or h.location_id = _loc)));
end; $function$;
GRANT EXECUTE ON FUNCTION public.employee_working_day_count(date, date, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.leave_balances(_employee uuid)
 RETURNS TABLE(leave_type leave_type, label text, entitled numeric, carried numeric, used numeric, pending numeric, available numeric)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare _y int := extract(year from (now() at time zone 'Asia/Kolkata'))::int; _pol uuid;
begin
  if auth.uid() is not null and not public.can_view_employee(auth.uid(), _employee) then return; end if;
  select leave_policy_id into _pol from public.profiles where id = _employee;
  return query
  with src as (
    (select distinct on (t.base_type) t.base_type as lt, t.name as lbl, t.days_per_year as dpy, t.carry_forward as cf, t.max_carry_forward as mcf
       from public.leave_policy_types t
       where _pol is not null and t.policy_id = _pol and t.active and t.base_type is not null
       order by t.base_type, t.created_at)
    union all
    select p.leave_type, p.label, p.days_per_year, p.carry_forward, p.max_carry_forward
      from public.leave_policies p where _pol is null and p.active
  )
  select x.lt, x.lbl, x.entitled, x.carried, x.used, x.pending, x.entitled + x.carried - x.used - x.pending
  from (
    select s.lt, s.lbl, s.dpy as entitled,
      case when s.cf then least(s.mcf, greatest(0, s.dpy - coalesce((
        select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=s.lt
          and l.status='APPROVED' and extract(year from l.start_date)=_y-1),0))) else 0 end as carried,
      coalesce((select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=s.lt
          and l.status='APPROVED' and extract(year from l.start_date)=_y),0) as used,
      coalesce((select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=s.lt
          and l.status='PENDING' and extract(year from l.start_date)=_y),0) as pending
    from src s
  ) x;
end; $function$;

CREATE OR REPLACE FUNCTION public.leave_validate_insert()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare _pol uuid; _found boolean := false; _paid boolean; _dpy numeric; _half boolean; _notice int; _appr boolean;
  _tz text; _today date; _avail numeric;
begin
  select leave_policy_id into _pol from public.profiles where id = new.employee_id;
  if _pol is not null then
    select true, t.is_paid, t.days_per_year, t.allow_half_day, t.min_notice_days, t.requires_approval
      into _found, _paid, _dpy, _half, _notice, _appr
      from public.leave_policy_types t
      where t.policy_id = _pol and t.base_type = new.leave_type and t.active
      order by t.created_at limit 1;
  else
    select true, p.is_paid, p.days_per_year, p.allow_half_day, p.min_notice_days, p.requires_approval
      into _found, _paid, _dpy, _half, _notice, _appr
      from public.leave_policies p where p.leave_type = new.leave_type and p.active;
  end if;
  if not coalesce(_found,false) then raise exception 'LEAVE_TYPE_DISABLED'; end if;
  if new.end_date < new.start_date then raise exception 'INVALID_DATES'; end if;
  if new.half_day and (not _half or new.start_date <> new.end_date) then raise exception 'HALF_DAY_NOT_ALLOWED'; end if;
  select timezone into _tz from public.organization_settings limit 1;
  _today := (now() at time zone coalesce(_tz,'Asia/Kolkata'))::date;
  if new.start_date - _today < _notice then raise exception 'NOTICE_REQUIRED:%', _notice; end if;
  new.days := case when new.half_day then 0.5 else public.employee_working_day_count(new.start_date, new.end_date, new.employee_id) end;
  if new.days <= 0 then raise exception 'NO_WORKING_DAYS'; end if;
  if _paid and _dpy > 0 then
    select b.available into _avail from public.leave_balances(new.employee_id) b where b.leave_type = new.leave_type;
    if coalesce(_avail,0) < new.days then raise exception 'INSUFFICIENT_BALANCE'; end if;
  end if;
  new.status := case when _appr then 'PENDING'::public.leave_status else 'APPROVED'::public.leave_status end;
  new.reviewed_by := null; new.reviewed_at := null; new.review_note := null;
  return new;
end; $function$;

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
COMMENT ON COLUMN public.profiles.deleted_at IS 'Soft delete: employee removed from the directory; records kept for attendance, payroll and audit history.';

CREATE OR REPLACE FUNCTION public.delete_employee(_emp uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE _actor uuid := auth.uid();
BEGIN
  IF _actor IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  IF _emp = _actor THEN RAISE EXCEPTION 'You cannot delete your own account.'; END IF;
  IF public.is_super_admin(_emp) THEN RAISE EXCEPTION 'The Super Admin account cannot be deleted.'; END IF;
  IF NOT (public.is_super_admin(_actor) OR (
      public.has_permission(_actor,'employees','delete')
      AND public.can_view_employee(_actor,_emp)
      AND public.in_company_scope(_actor,_emp))) THEN
    RAISE EXCEPTION 'You do not have permission to delete this employee.';
  END IF;
  UPDATE public.profiles SET status = 'inactive', deleted_at = now() WHERE id = _emp AND deleted_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found or already deleted.'; END IF;
  INSERT INTO public.audit_logs(actor_id, action, entity, entity_id) VALUES (_actor,'employee_deleted','profiles',_emp);
END $$;
REVOKE ALL ON FUNCTION public.delete_employee(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.delete_employee(uuid) TO authenticated;


CREATE EXTENSION IF NOT EXISTS pg_cron;

ALTER TABLE public.attendance ADD COLUMN IF NOT EXISTS auto_checked_out boolean NOT NULL DEFAULT false;
ALTER TABLE public.attendance DROP CONSTRAINT IF EXISTS attendance_employee_id_attendance_date_key;
CREATE INDEX IF NOT EXISTS attendance_emp_date_idx ON public.attendance(employee_id, attendance_date);

CREATE OR REPLACE FUNCTION public.compute_attendance_metrics()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
declare s public.organization_settings; _in timestamp; _out timestamp; _m int; _day int; _ot_other int;
begin
  select * into s from public.organization_settings limit 1;
  if s.id is null then return new; end if;
  if new.check_in_time is not null then
    if exists (select 1 from public.attendance a where a.employee_id=new.employee_id and a.attendance_date=new.attendance_date
               and a.id<>new.id and a.check_in_time < new.check_in_time) then
      new.late_minutes := 0;
    else
      _in := new.check_in_time at time zone s.timezone;
      _m := floor(extract(epoch from (_in - (new.attendance_date + s.office_start))) / 60);
      new.late_minutes := case when s.auto_mark_late and _m > s.grace_minutes then _m else 0 end;
    end if;
  end if;
  if new.check_in_time is not null and new.check_out_time is not null then
    _out := new.check_out_time at time zone s.timezone;
    _m := floor(extract(epoch from ((new.attendance_date + s.office_end) - _out)) / 60);
    new.early_departure_minutes := case when not new.auto_checked_out and s.auto_mark_early_departure and _m > s.early_departure_grace_minutes then _m else 0 end;
    new.worked_minutes := greatest(0, floor(extract(epoch from (new.check_out_time - new.check_in_time)) / 60));
    select coalesce(sum(worked_minutes),0), coalesce(sum(overtime_minutes),0) into _day, _ot_other
      from public.attendance a where a.employee_id=new.employee_id and a.attendance_date=new.attendance_date
      and a.id<>new.id and a.check_out_time is not null;
    _day := _day + new.worked_minutes;
    _m := _day - (s.full_day_hours * 60)::int;
    new.overtime_minutes := case when not new.auto_checked_out and s.overtime_enabled and _m >= s.overtime_after_minutes
      then greatest(0, _m - _ot_other) else 0 end;
    new.day_status := case when _day >= s.full_day_hours * 60 then 'full_day'
      when _day >= s.half_day_hours * 60 then 'half_day' else 'short' end;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.sync_attendance_day()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  if pg_trigger_depth() > 1 or new.check_out_time is null then return null; end if;
  update public.attendance set day_status = new.day_status
    where employee_id=new.employee_id and attendance_date=new.attendance_date and id<>new.id
      and check_out_time is not null and day_status is distinct from new.day_status;
  return null;
end $$;
DROP TRIGGER IF EXISTS attendance_sync_day ON public.attendance;
CREATE TRIGGER attendance_sync_day AFTER INSERT OR UPDATE ON public.attendance FOR EACH ROW EXECUTE FUNCTION public.sync_attendance_day();

CREATE OR REPLACE FUNCTION public.auto_close_open_attendance(_uid uuid DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare s public.organization_settings; _n int;
begin
  select * into s from public.organization_settings limit 1;
  update public.attendance a set
    check_out_time = greatest(a.check_in_time, (a.attendance_date + coalesce(s.office_end, time '18:00')) at time zone coalesce(s.timezone,'Asia/Kolkata')),
    status = 'checked_out', auto_checked_out = true
  where a.status = 'checked_in'
    and a.attendance_date < (now() at time zone coalesce(s.timezone,'Asia/Kolkata'))::date
    and (_uid is null or a.employee_id = _uid);
  get diagnostics _n = row_count;
  return _n;
end $$;
REVOKE ALL ON FUNCTION public.auto_close_open_attendance(uuid) FROM public, anon, authenticated;

CREATE UNIQUE INDEX IF NOT EXISTS attendance_one_open_session ON public.attendance(employee_id) WHERE status = 'checked_in';

CREATE OR REPLACE FUNCTION public.check_in(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
declare
  _uid uuid := auth.uid(); _office_id uuid; _dist double precision;
  _tz text := coalesce((select timezone from public.organization_settings limit 1), 'Asia/Kolkata');
  _today date := (now() at time zone _tz)::date;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if not exists (select 1 from public.profiles where id = _uid and status = 'active') then raise exception 'INACTIVE_EMPLOYEE'; end if;
  begin
    select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon);
  exception when others then
    if sqlerrm = 'OUTSIDE_OFFICE' and _accuracy is not null and _accuracy > 200 then raise exception 'POOR_ACCURACY'; end if;
    raise;
  end;
  perform public.auto_close_open_attendance(_uid);
  if exists (select 1 from public.attendance where employee_id=_uid and status='checked_in') then
    raise exception 'ALREADY_CHECKED_IN';
  end if;
  insert into public.attendance (employee_id, attendance_date, check_in_time, check_in_latitude, check_in_longitude, check_in_accuracy, status, office_location_id)
  values (_uid,_today, now(), _lat,_lon,_accuracy,'checked_in',_office_id) returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_IN','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id, 'accuracy_m', _accuracy));
  return _row;
end; $function$;

CREATE OR REPLACE FUNCTION public.check_out(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
declare
  _uid uuid := auth.uid(); _office_id uuid; _dist double precision;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  begin
    select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon);
  exception when others then
    if sqlerrm = 'OUTSIDE_OFFICE' and _accuracy is not null and _accuracy > 200 then raise exception 'POOR_ACCURACY'; end if;
    raise;
  end;
  perform public.auto_close_open_attendance(_uid);
  select * into _row from public.attendance where employee_id=_uid and status='checked_in' order by check_in_time desc limit 1;
  if _row.id is null then raise exception 'NOT_CHECKED_IN'; end if;
  update public.attendance set check_out_time = now(), check_out_latitude=_lat, check_out_longitude=_lon,
    check_out_accuracy=_accuracy, status='checked_out' where id=_row.id returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_OUT','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id, 'accuracy_m', _accuracy, 'attendance_date', _row.attendance_date));
  return _row;
end; $function$;

ALTER TABLE public.notifications ADD COLUMN IF NOT EXISTS expires_at timestamptz;
ALTER TABLE public.notifications ADD COLUMN IF NOT EXISTS reminder_key text;
CREATE UNIQUE INDEX IF NOT EXISTS notifications_reminder_key_idx ON public.notifications(reminder_key) WHERE reminder_key IS NOT NULL;

CREATE OR REPLACE FUNCTION public.send_overdue_task_reminders()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare s public.organization_settings; _today date; _n int;
begin
  select * into s from public.organization_settings limit 1;
  _today := (now() at time zone coalesce(s.timezone,'Asia/Kolkata'))::date;
  if s.id is not null and not (extract(dow from _today)::int = any(s.working_days)) then return 0; end if;
  if exists (select 1 from public.holidays h where h.holiday_date=_today and h.active and h.mandatory and h.location_id is null) then return 0; end if;
  insert into public.notifications (user_id, title, body, link, expires_at, reminder_key)
  select t.assignee_id, 'Task overdue: ' || t.title,
         'This task was due on ' || to_char(t.due_date, 'DD Mon YYYY') || ' and is still open.',
         '/tasks', now() + interval '24 hours', 'task_overdue:' || t.id || ':' || t.due_date
  from public.tasks t
  where t.due_date < _today and t.status not in ('COMPLETED','CANCELLED')
  on conflict (reminder_key) where reminder_key is not null do nothing;
  get diagnostics _n = row_count;
  return _n;
end $$;
REVOKE ALL ON FUNCTION public.send_overdue_task_reminders() FROM public, anon, authenticated;

create or replace function public.guard_profile_username()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_super_admin(auth.uid()) then
    new.username := old.username;
    new.email := old.email;
  end if;
  if new.username is not null then new.username := lower(new.username); end if;
  return new;
end; $$;

DROP POLICY IF EXISTS "read projects" ON public.projects;
CREATE POLICY "read projects" ON public.projects FOR SELECT TO authenticated
USING (public.has_permission(auth.uid(), 'tasks', 'view'));

DROP POLICY IF EXISTS "read role permissions" ON public.role_permissions;
CREATE POLICY "read role permissions" ON public.role_permissions FOR SELECT TO authenticated
USING (public.is_super_admin(auth.uid()));

DROP POLICY IF EXISTS "read org settings" ON public.organization_settings;
CREATE POLICY "read org settings" ON public.organization_settings FOR SELECT TO authenticated
USING (public.is_super_admin(auth.uid()));

DROP POLICY IF EXISTS "read office locations" ON public.office_locations;
CREATE POLICY "read office locations" ON public.office_locations FOR SELECT TO authenticated
USING (
  public.has_permission(auth.uid(), 'locations', 'view')
  OR EXISTS (
    SELECT 1 FROM public.employee_locations el
    WHERE el.location_id = office_locations.id
      AND (el.user_id = auth.uid()
        OR (public.can_view_employee(auth.uid(), el.user_id) AND public.in_company_scope(auth.uid(), el.user_id)))
  )
);

DROP POLICY IF EXISTS "read roles" ON public.roles;
CREATE POLICY "read roles" ON public.roles FOR SELECT TO authenticated
USING (public.is_super_admin(auth.uid()));

DROP POLICY IF EXISTS "read leave policies" ON public.leave_policies;
CREATE POLICY "read leave policies" ON public.leave_policies FOR SELECT TO authenticated
USING (
  public.is_super_admin(auth.uid())
  OR public.has_permission(auth.uid(), 'leave', 'edit')
  OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.leave_policy_id IS NULL)
);

DROP POLICY IF EXISTS "read leave policy types" ON public.leave_policy_types;
CREATE POLICY "read leave policy types" ON public.leave_policy_types FOR SELECT TO authenticated
USING (
  public.is_super_admin(auth.uid())
  OR public.has_permission(auth.uid(), 'leave', 'edit')
  OR EXISTS (SELECT 1 FROM public.leave_policy_sets s WHERE s.id = policy_id)
);

DROP POLICY IF EXISTS "read announcements" ON public.announcements;
CREATE POLICY "read announcements" ON public.announcements FOR SELECT TO authenticated
USING (
  public.has_permission(auth.uid(), 'announcements', 'view')
  AND (active OR public.is_hr_or_admin(auth.uid()))
);

DROP POLICY IF EXISTS "read departments" ON public.departments;
CREATE POLICY "read departments" ON public.departments FOR SELECT TO authenticated
USING (
  public.has_permission(auth.uid(), 'employees', 'view')
  OR public.has_permission(auth.uid(), 'staff', 'view')
  OR id = (SELECT p.department_id FROM public.profiles p WHERE p.id = auth.uid())
);

DROP POLICY IF EXISTS "read leave policy sets" ON public.leave_policy_sets;
CREATE POLICY "read leave policy sets" ON public.leave_policy_sets FOR SELECT TO authenticated
USING (
  public.is_super_admin(auth.uid())
  OR public.has_permission(auth.uid(), 'leave', 'edit')
  OR EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.leave_policy_id = public.leave_policy_sets.id
      AND (p.id = auth.uid()
        OR (public.has_permission(auth.uid(), 'leave', 'view')
          AND public.can_view_employee(auth.uid(), p.id)
          AND public.in_company_scope(auth.uid(), p.id)))
  )
);

DROP POLICY IF EXISTS "documents files read" ON storage.objects;
CREATE POLICY "documents files read" ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'documents'
  AND auth.uid() IS NOT NULL
  AND EXISTS (
    SELECT 1 FROM public.documents d
    WHERE d.file_path = objects.name
      AND (
        (d.employee_id IS NULL
          AND public.has_permission(auth.uid(), 'documents', 'view')
          AND public.can_access_company(auth.uid(), d.company_id))
        OR d.employee_id = auth.uid()
        OR (d.employee_id IS NOT NULL
          AND public.has_permission(auth.uid(), 'documents', 'view')
          AND public.can_view_employee(auth.uid(), d.employee_id)
          AND public.in_company_scope(auth.uid(), d.employee_id))
      )
  )
);

CREATE OR REPLACE FUNCTION public.attendance_requires_gps()
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  RETURN COALESCE((SELECT require_gps FROM public.organization_settings LIMIT 1), true);
END;
$function$;
REVOKE ALL ON FUNCTION public.attendance_requires_gps() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.attendance_requires_gps() FROM anon;
GRANT EXECUTE ON FUNCTION public.attendance_requires_gps() TO authenticated;

CREATE TABLE public.customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_code text NOT NULL UNIQUE DEFAULT ('CUS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  full_name text NOT NULL,
  primary_mobile text NOT NULL,
  primary_mobile_normalized text GENERATED ALWAYS AS (regexp_replace(primary_mobile, '[^0-9]', '', 'g')) STORED,
  alternate_mobile text,
  email text,
  city text,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customers TO authenticated;
GRANT ALL ON public.customers TO service_role;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.leads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_code text NOT NULL UNIQUE DEFAULT ('LD-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  customer_id uuid NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
  product_interest text NOT NULL,
  status text NOT NULL DEFAULT 'NEW' CHECK (status IN ('NEW', 'IN_PROGRESS', 'CONVERTED', 'LOST')),
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  lead_source text,
  next_follow_up date,
  notes text,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.leads TO authenticated;
GRANT ALL ON public.leads TO service_role;
ALTER TABLE public.leads ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.lead_activities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_id uuid NOT NULL REFERENCES public.leads(id) ON DELETE RESTRICT,
  interaction_type text NOT NULL DEFAULT 'NOTE' CHECK (interaction_type IN ('CALL', 'MEETING', 'EMAIL', 'NOTE')),
  summary text NOT NULL,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.lead_activities TO authenticated;
GRANT ALL ON public.lead_activities TO service_role;
ALTER TABLE public.lead_activities ENABLE ROW LEVEL SECURITY;

CREATE INDEX customers_mobile_normalized_idx ON public.customers (primary_mobile_normalized);
CREATE INDEX customers_name_idx ON public.customers (lower(full_name));
CREATE INDEX leads_customer_id_idx ON public.leads (customer_id);
CREATE INDEX leads_owner_status_idx ON public.leads (owner_id, status);
CREATE INDEX leads_follow_up_idx ON public.leads (next_follow_up) WHERE next_follow_up IS NOT NULL;
CREATE INDEX lead_activities_lead_created_idx ON public.lead_activities (lead_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.can_access_customer(_viewer uuid, _customer uuid, _action text DEFAULT 'view')
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL
    AND public.has_permission(_viewer, 'business_activity', _action)
    AND EXISTS (
      SELECT 1 FROM public.customers c
      WHERE c.id = _customer
        AND (
          public.is_super_admin(_viewer)
          OR c.created_by = _viewer
          OR (c.created_by IS NOT NULL
            AND public.can_view_employee(_viewer, c.created_by)
            AND public.in_company_scope(_viewer, c.created_by))
          OR EXISTS (
            SELECT 1 FROM public.leads l
            WHERE l.customer_id = c.id
              AND (l.owner_id = _viewer OR (
                public.can_view_employee(_viewer, l.owner_id)
                AND public.in_company_scope(_viewer, l.owner_id)))
          )
        )
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_access_lead(_viewer uuid, _lead uuid, _action text DEFAULT 'view')
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL
    AND public.has_permission(_viewer, 'business_activity', _action)
    AND EXISTS (
      SELECT 1 FROM public.leads l
      WHERE l.id = _lead
        AND (
          public.is_super_admin(_viewer)
          OR l.owner_id = _viewer
          OR (public.can_view_employee(_viewer, l.owner_id)
            AND public.in_company_scope(_viewer, l.owner_id))
        )
    );
$function$;

CREATE OR REPLACE FUNCTION public.guard_customer_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  NEW.id := OLD.id; NEW.customer_code := OLD.customer_code; NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_lead_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  NEW.id := OLD.id; NEW.lead_code := OLD.lead_code; NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_lead_activity_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  NEW.id := OLD.id; NEW.lead_id := OLD.lead_id; NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.can_access_customer(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.can_access_lead(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.guard_customer_update() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.guard_lead_update() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.guard_lead_activity_update() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_access_customer(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_access_lead(uuid, uuid, text) TO authenticated;

CREATE TRIGGER customers_set_updated_at BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER customers_guard_update BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION public.guard_customer_update();
CREATE TRIGGER leads_set_updated_at BEFORE UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER leads_guard_update BEFORE UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.guard_lead_update();
CREATE TRIGGER lead_activities_guard_update BEFORE UPDATE ON public.lead_activities FOR EACH ROW EXECUTE FUNCTION public.guard_lead_activity_update();

CREATE POLICY customers_scoped_read ON public.customers FOR SELECT TO authenticated
  USING (public.can_access_customer(auth.uid(), id, 'view'));
CREATE POLICY customers_scoped_insert ON public.customers FOR INSERT TO authenticated
  WITH CHECK (created_by = auth.uid() AND public.has_permission(auth.uid(), 'business_activity', 'create'));
CREATE POLICY customers_scoped_update ON public.customers FOR UPDATE TO authenticated
  USING (public.can_access_customer(auth.uid(), id, 'edit'))
  WITH CHECK (public.can_access_customer(auth.uid(), id, 'edit'));
CREATE POLICY customers_scoped_delete ON public.customers FOR DELETE TO authenticated
  USING (public.can_access_customer(auth.uid(), id, 'delete'));

CREATE POLICY leads_scoped_read ON public.leads FOR SELECT TO authenticated
  USING (public.can_access_lead(auth.uid(), id, 'view'));
CREATE POLICY leads_scoped_insert ON public.leads FOR INSERT TO authenticated
  WITH CHECK (
    created_by = auth.uid()
    AND public.has_permission(auth.uid(), 'business_activity', 'create')
    AND public.can_access_customer(auth.uid(), customer_id, 'view')
    AND (owner_id = auth.uid()
      OR (public.can_view_employee(auth.uid(), owner_id) AND public.in_company_scope(auth.uid(), owner_id)))
  );
CREATE POLICY leads_scoped_update ON public.leads FOR UPDATE TO authenticated
  USING (public.can_access_lead(auth.uid(), id, 'edit'))
  WITH CHECK (
    public.has_permission(auth.uid(), 'business_activity', 'edit')
    AND public.can_access_customer(auth.uid(), customer_id, 'view')
    AND (owner_id = auth.uid()
      OR (public.is_super_admin(auth.uid())
        OR (public.can_view_employee(auth.uid(), owner_id) AND public.in_company_scope(auth.uid(), owner_id))))
  );
CREATE POLICY leads_scoped_delete ON public.leads FOR DELETE TO authenticated
  USING (public.can_access_lead(auth.uid(), id, 'delete'));

CREATE POLICY lead_activities_scoped_read ON public.lead_activities FOR SELECT TO authenticated
  USING (public.can_access_lead(auth.uid(), lead_id, 'view'));
CREATE POLICY lead_activities_scoped_insert ON public.lead_activities FOR INSERT TO authenticated
  WITH CHECK (
    created_by = auth.uid()
    AND public.has_permission(auth.uid(), 'business_activity', 'create')
    AND public.can_access_lead(auth.uid(), lead_id, 'view')
  );
CREATE POLICY lead_activities_scoped_update ON public.lead_activities FOR UPDATE TO authenticated
  USING (public.can_access_lead(auth.uid(), lead_id, 'edit'))
  WITH CHECK (public.can_access_lead(auth.uid(), lead_id, 'edit'));
CREATE POLICY lead_activities_scoped_delete ON public.lead_activities FOR DELETE TO authenticated
  USING (public.can_access_lead(auth.uid(), lead_id, 'delete'));


REVOKE ALL ON TABLE public.announcements, public.attendance, public.audit_logs, public.companies, public.customers, public.daily_work_logs, public.departments, public.document_folders, public.documents, public.employee_compensation, public.employee_locations, public.holidays, public.lead_activities, public.leads, public.leave_policies, public.leave_policy_sets, public.leave_policy_types, public.leave_requests, public.notifications, public.office_locations, public.organization_settings, public.payroll_records, public.profiles, public.projects, public.role_permissions, public.roles, public.task_comments, public.task_history, public.tasks, public.useful_links, public.user_companies, public.user_roles FROM anon, authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.announcements, public.companies, public.customers, public.daily_work_logs, public.departments, public.document_folders, public.documents, public.employee_compensation, public.holidays, public.lead_activities, public.leads, public.leave_policies, public.leave_policy_sets, public.leave_policy_types, public.office_locations, public.profiles, public.projects, public.role_permissions, public.roles, public.tasks, public.useful_links, public.user_companies TO authenticated;
GRANT SELECT,UPDATE ON TABLE public.attendance, public.organization_settings TO authenticated;
GRANT SELECT,INSERT ON TABLE public.audit_logs TO authenticated;
GRANT SELECT,INSERT,DELETE ON TABLE public.employee_locations, public.task_comments TO authenticated;
GRANT SELECT,INSERT,UPDATE ON TABLE public.leave_requests, public.notifications TO authenticated;
GRANT SELECT ON TABLE public.payroll_records, public.task_history TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.user_roles TO authenticated;
DO $permissions$
DECLARE f record;
BEGIN
 FOR f IN SELECT p.oid::regprocedure AS signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid='pg_proc'::regclass AND d.objid=p.oid AND d.deptype='e') LOOP
  EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon',f.signature);
 END LOOP;
END;
$permissions$;
ALTER FUNCTION public.set_updated_at() SET search_path = public;
ALTER FUNCTION public.distance_meters(double precision,double precision,double precision,double precision) SET search_path = public;

ALTER TABLE public.leads ADD CONSTRAINT leads_product_interest_valid CHECK (product_interest IN ('LIFE_INSURANCE','HEALTH_INSURANCE','MUTUAL_FUNDS')) NOT VALID;
ALTER TABLE public.customers ADD CONSTRAINT customers_required_details CHECK (length(trim(full_name)) > 0 AND length(primary_mobile_normalized) BETWEEN 6 AND 20) NOT VALID;
CREATE OR REPLACE FUNCTION public.wifs_save_customer(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _id uuid := nullif(_payload->>'id','')::uuid; _mobile text := regexp_replace(coalesce(_payload->>'primary_mobile',''),'[^0-9]','','g'); _action text;
BEGIN
 _action := CASE WHEN _id IS NULL THEN 'create' ELSE 'edit' END;
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity',_action) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF length(trim(coalesce(_payload->>'full_name',''))) = 0 OR length(_mobile) NOT BETWEEN 6 AND 20 THEN RAISE EXCEPTION 'INVALID_CUSTOMER'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(_mobile,0));
 IF EXISTS(SELECT 1 FROM public.customers WHERE primary_mobile_normalized=_mobile AND (_id IS NULL OR id<>_id)) AND NOT coalesce((_payload->>'allow_duplicate')::boolean,false) THEN RAISE EXCEPTION 'DUPLICATE_MOBILE'; END IF;
 IF _id IS NULL THEN
 INSERT INTO public.customers(full_name,primary_mobile,alternate_mobile,email,city,created_by) VALUES(trim(_payload->>'full_name'),trim(_payload->>'primary_mobile'),nullif(trim(_payload->>'alternate_mobile'),''),nullif(trim(_payload->>'email'),''),nullif(trim(_payload->>'city'),''),auth.uid()) RETURNING id INTO _id;
 ELSE
 UPDATE public.customers SET full_name=trim(_payload->>'full_name'),primary_mobile=trim(_payload->>'primary_mobile'),alternate_mobile=nullif(trim(_payload->>'alternate_mobile'),''),email=nullif(trim(_payload->>'email'),''),city=nullif(trim(_payload->>'city'),'') WHERE id=_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 END IF;
 RETURN _id;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_save_customer(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.wifs_save_customer(jsonb) TO authenticated;
CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _customer uuid := nullif(_payload->>'customer_id','')::uuid; _lead uuid;
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF _customer IS NULL THEN
 IF _payload->'customer' IS NULL THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
 _customer := public.wifs_save_customer(_payload->'customer');
 END IF;
 INSERT INTO public.leads(customer_id,product_interest,status,owner_id,lead_source,next_follow_up,notes,created_by) VALUES(_customer,_payload->>'product_interest',coalesce(_payload->>'status','NEW'),(_payload->>'owner_id')::uuid,nullif(_payload->>'lead_source',''),nullif(_payload->>'next_follow_up','')::date,nullif(_payload->>'notes',''),auth.uid()) RETURNING id INTO _lead;
 RETURN _lead;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_create_lead(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.wifs_create_lead(jsonb) TO authenticated;
CREATE POLICY customers_require_view ON public.customers AS RESTRICTIVE FOR ALL TO authenticated USING (public.has_permission(auth.uid(),'business_activity','view')) WITH CHECK (public.has_permission(auth.uid(),'business_activity','view'));
CREATE POLICY leads_require_view ON public.leads AS RESTRICTIVE FOR ALL TO authenticated USING (public.has_permission(auth.uid(),'business_activity','view')) WITH CHECK (public.has_permission(auth.uid(),'business_activity','view'));
CREATE POLICY lead_activities_require_view ON public.lead_activities AS RESTRICTIVE FOR ALL TO authenticated USING (public.has_permission(auth.uid(),'business_activity','view')) WITH CHECK (public.has_permission(auth.uid(),'business_activity','view'));

ALTER POLICY customers_scoped_read ON public.customers USING (public.has_permission(auth.uid(),'business_activity','view') AND (public.is_super_admin(auth.uid()) OR created_by=auth.uid() OR (created_by IS NOT NULL AND public.can_view_employee(auth.uid(),created_by) AND public.in_company_scope(auth.uid(),created_by)) OR public.can_access_customer(auth.uid(),id,'view')));
ALTER POLICY leads_scoped_read ON public.leads USING (public.has_permission(auth.uid(),'business_activity','view') AND (public.is_super_admin(auth.uid()) OR owner_id=auth.uid() OR (public.can_view_employee(auth.uid(),owner_id) AND public.in_company_scope(auth.uid(),owner_id))));

ALTER TABLE public.leads ADD COLUMN referral_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL;
CREATE INDEX leads_referral_id_idx ON public.leads(referral_id) WHERE referral_id IS NOT NULL;
CREATE OR REPLACE FUNCTION public.guard_lead_assignment() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _owner_changed boolean; _referral_changed boolean;
BEGIN
 IF TG_OP='INSERT' THEN _owner_changed:=true; _referral_changed:=true;
 ELSE _owner_changed:=NEW.owner_id IS DISTINCT FROM OLD.owner_id; _referral_changed:=NEW.referral_id IS DISTINCT FROM OLD.referral_id; END IF;
 IF auth.uid() IS NOT NULL THEN
 IF _owner_changed AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=NEW.owner_id AND p.status='active' AND p.deleted_at IS NULL AND (p.id=auth.uid() OR (public.can_view_employee(auth.uid(),p.id) AND public.in_company_scope(auth.uid(),p.id)))) THEN RAISE EXCEPTION 'INVALID_LEAD_OWNER'; END IF;
 IF _referral_changed AND NEW.referral_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=NEW.referral_id AND p.deleted_at IS NULL AND (p.id=auth.uid() OR (public.can_view_employee(auth.uid(),p.id) AND public.in_company_scope(auth.uid(),p.id)))) THEN RAISE EXCEPTION 'INVALID_LEAD_REFERRAL'; END IF;
 END IF;
 RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.guard_lead_assignment() FROM PUBLIC,anon;
CREATE TRIGGER leads_guard_assignment BEFORE INSERT OR UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.guard_lead_assignment();
CREATE OR REPLACE FUNCTION public.wifs_save_customer(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path=public AS $$
DECLARE _id uuid:=nullif(_payload->>'id','')::uuid; _mobile text:=regexp_replace(coalesce(_payload->>'primary_mobile',''),'[^0-9]','','g'); _alternate text:=regexp_replace(coalesce(_payload->>'alternate_mobile',''),'[^0-9]','','g'); _action text; _number text;
BEGIN
 _action:=CASE WHEN _id IS NULL THEN 'create' ELSE 'edit' END;
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity',_action) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF length(trim(coalesce(_payload->>'full_name','')))=0 OR length(_mobile) NOT BETWEEN 6 AND 20 OR (_alternate<>'' AND length(_alternate) NOT BETWEEN 6 AND 20) THEN RAISE EXCEPTION 'INVALID_CUSTOMER'; END IF;
 FOR _number IN SELECT DISTINCT n FROM unnest(ARRAY[_mobile,_alternate]) n WHERE n<>'' ORDER BY n LOOP PERFORM pg_advisory_xact_lock(hashtextextended(_number,0)); END LOOP;
 IF EXISTS(SELECT 1 FROM public.customers c WHERE (_id IS NULL OR c.id<>_id) AND (c.primary_mobile_normalized IN (_mobile,nullif(_alternate,'')) OR nullif(regexp_replace(coalesce(c.alternate_mobile,''),'[^0-9]','','g'),'') IN (_mobile,nullif(_alternate,'')))) AND NOT coalesce((_payload->>'allow_duplicate')::boolean,false) THEN RAISE EXCEPTION 'DUPLICATE_MOBILE'; END IF;
 IF _id IS NULL THEN INSERT INTO public.customers(full_name,primary_mobile,alternate_mobile,email,city,created_by) VALUES(trim(_payload->>'full_name'),trim(_payload->>'primary_mobile'),nullif(trim(_payload->>'alternate_mobile'),''),nullif(trim(_payload->>'email'),''),nullif(trim(_payload->>'city'),''),auth.uid()) RETURNING id INTO _id;
 ELSE UPDATE public.customers SET full_name=trim(_payload->>'full_name'),primary_mobile=trim(_payload->>'primary_mobile'),alternate_mobile=nullif(trim(_payload->>'alternate_mobile'),''),email=nullif(trim(_payload->>'email'),''),city=nullif(trim(_payload->>'city'),'') WHERE id=_id; IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF; END IF;
 RETURN _id;
END; $$;
CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path=public AS $$
DECLARE _customer uuid:=nullif(_payload->>'customer_id','')::uuid; _lead uuid;
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF _customer IS NOT NULL AND _payload->'customer' IS NOT NULL AND _payload->'customer'<>'null'::jsonb THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 IF _customer IS NULL THEN IF _payload->'customer' IS NULL OR _payload->'customer'='null'::jsonb THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
 IF nullif(_payload->'customer'->>'id','') IS NOT NULL THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 _customer:=public.wifs_save_customer(_payload->'customer'); END IF;
 INSERT INTO public.leads(customer_id,product_interest,status,owner_id,referral_id,lead_source,next_follow_up,notes,created_by) VALUES(_customer,_payload->>'product_interest',coalesce(_payload->>'status','NEW'),(_payload->>'owner_id')::uuid,nullif(_payload->>'referral_id','')::uuid,nullif(_payload->>'lead_source',''),nullif(_payload->>'next_follow_up','')::date,nullif(_payload->>'notes',''),auth.uid()) RETURNING id INTO _lead;
 RETURN _lead;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_save_customer(jsonb),public.wifs_create_lead(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.wifs_save_customer(jsonb),public.wifs_create_lead(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_business_people()
RETURNS TABLE(id uuid, full_name text, status public.employee_status, assignable boolean, referrable boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id, p.full_name, p.status, p.status = 'active', true
  FROM public.profiles p
  WHERE auth.uid() IS NOT NULL
    AND public.has_permission(auth.uid(), 'business_activity', 'view')
    AND p.deleted_at IS NULL
    AND (p.id = auth.uid() OR (public.can_view_employee(auth.uid(), p.id) AND public.in_company_scope(auth.uid(), p.id)));
$$;
REVOKE ALL ON FUNCTION public.wifs_business_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_business_people() TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_business_access()
RETURNS TABLE(record_kind text, id uuid, can_edit boolean, can_delete boolean)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT 'customer'::text, c.id,
    public.can_access_customer(auth.uid(), c.id, 'edit'),
    public.can_access_customer(auth.uid(), c.id, 'delete')
  FROM public.customers c
  UNION ALL
  SELECT 'lead'::text, l.id,
    public.can_access_lead(auth.uid(), l.id, 'edit'),
    public.can_access_lead(auth.uid(), l.id, 'delete')
  FROM public.leads l;
$$;
REVOKE ALL ON FUNCTION public.wifs_business_access() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_business_access() TO authenticated;

ALTER FUNCTION public.guard_lead_assignment() SECURITY DEFINER;



ALTER TABLE public.leads
  ADD COLUMN next_action text,
  ADD COLUMN assigned_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  ADD COLUMN assigned_at timestamptz,
  ADD COLUMN previous_owner_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL;
UPDATE public.leads SET assigned_at = created_at, assigned_by = created_by WHERE assigned_at IS NULL;
ALTER TABLE public.leads ADD CONSTRAINT leads_next_action_length CHECK (next_action IS NULL OR char_length(next_action) <= 500);
CREATE INDEX leads_owner_follow_up_idx ON public.leads(owner_id, next_follow_up) WHERE status NOT IN ('CONVERTED','LOST');

ALTER TABLE public.lead_activities
  ADD COLUMN interaction_at timestamptz NOT NULL DEFAULT now(),
  ADD COLUMN outcome text,
  ADD COLUMN next_action text,
  ADD COLUMN next_follow_up date,
  ADD COLUMN closing_notes text;
UPDATE public.lead_activities SET interaction_at = created_at;
ALTER TABLE public.lead_activities DROP CONSTRAINT lead_activities_interaction_type_check;
ALTER TABLE public.lead_activities ADD CONSTRAINT lead_activities_interaction_type_check CHECK (interaction_type IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER','NOTE'));
ALTER TABLE public.lead_activities ADD CONSTRAINT lead_activities_outcome_check CHECK (outcome IS NULL OR outcome IN ('IN_PROGRESS','CONVERTED','LOST'));
ALTER TABLE public.lead_activities ADD CONSTRAINT lead_activities_in_progress_next CHECK (outcome IS DISTINCT FROM 'IN_PROGRESS' OR (next_follow_up IS NOT NULL AND nullif(trim(next_action),'') IS NOT NULL));
ALTER TABLE public.lead_activities ADD CONSTRAINT lead_activities_text_lengths CHECK (char_length(coalesce(next_action,'')) <= 500 AND char_length(coalesce(closing_notes,'')) <= 5000);
CREATE INDEX lead_activities_lead_interaction_idx ON public.lead_activities(lead_id, interaction_at DESC);

CREATE OR REPLACE FUNCTION public.guard_lead_activity_update() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.id := OLD.id; NEW.lead_id := OLD.lead_id; NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at;
  NEW.interaction_at := OLD.interaction_at; NEW.outcome := OLD.outcome; NEW.next_action := OLD.next_action; NEW.next_follow_up := OLD.next_follow_up;
  RETURN NEW;
END; $$;

CREATE TABLE public.lead_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_id uuid NOT NULL REFERENCES public.leads(id) ON DELETE CASCADE,
  actor_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  event text NOT NULL CHECK (event IN ('CREATED','REASSIGNED','RESCHEDULED','FOLLOW_UP_RECORDED','STATUS_CHANGED','UPDATED')),
  from_owner_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  to_owner_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  from_status text, to_status text,
  from_follow_up date, to_follow_up date,
  from_next_action text, to_next_action text,
  reason text,
  activity_id uuid REFERENCES public.lead_activities(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.lead_history TO authenticated;
GRANT ALL ON public.lead_history TO service_role;
ALTER TABLE public.lead_history ENABLE ROW LEVEL SECURITY;
CREATE POLICY lead_history_scoped_read ON public.lead_history FOR SELECT TO authenticated USING (public.can_access_lead(auth.uid(), lead_id, 'view'));
CREATE INDEX lead_history_lead_idx ON public.lead_history(lead_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.wifs_business_today() RETURNS date LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT (now() AT TIME ZONE coalesce((SELECT s.timezone FROM public.organization_settings s LIMIT 1), 'Asia/Kolkata'))::date;
$$;
REVOKE ALL ON FUNCTION public.wifs_business_today() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_business_today() TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_can_own_lead(_actor uuid, _owner uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _actor IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = _owner AND p.status = 'active' AND p.deleted_at IS NULL
      AND public.has_permission(p.id, 'business_activity', 'view')
      AND (p.id = _actor OR public.is_super_admin(_actor)
        OR (public.can_view_employee(_actor, p.id) AND public.in_company_scope(_actor, p.id))));
$$;
REVOKE ALL ON FUNCTION public.wifs_can_own_lead(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.guard_lead_assignment() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE _owner_changed boolean; _referral_changed boolean; _uid uuid := auth.uid();
BEGIN
  IF TG_OP = 'INSERT' THEN
    _owner_changed := true; _referral_changed := true; NEW.previous_owner_id := NULL;
  ELSE
    _owner_changed := NEW.owner_id IS DISTINCT FROM OLD.owner_id;
    _referral_changed := NEW.referral_id IS DISTINCT FROM OLD.referral_id;
    NEW.assigned_by := OLD.assigned_by; NEW.assigned_at := OLD.assigned_at; NEW.previous_owner_id := OLD.previous_owner_id;
  END IF;
  IF _uid IS NOT NULL THEN
    IF _owner_changed AND NOT public.wifs_can_own_lead(_uid, NEW.owner_id) THEN RAISE EXCEPTION 'INVALID_LEAD_OWNER'; END IF;
    IF _owner_changed AND (TG_OP = 'UPDATE' OR NEW.owner_id <> _uid) AND NOT public.has_permission(_uid, 'business_activity', 'approve') THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
    IF _referral_changed AND NEW.referral_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = NEW.referral_id AND p.deleted_at IS NULL AND (p.id = _uid OR (public.can_view_employee(_uid, p.id) AND public.in_company_scope(_uid, p.id)))) THEN RAISE EXCEPTION 'INVALID_LEAD_REFERRAL'; END IF;
  END IF;
  IF _owner_changed THEN
    IF TG_OP = 'UPDATE' THEN NEW.previous_owner_id := OLD.owner_id; END IF;
    NEW.assigned_by := _uid; NEW.assigned_at := now();
  END IF;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.guard_lead_assignment() FROM PUBLIC, anon;

CREATE OR REPLACE FUNCTION public.log_lead_history() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE _event text := nullif(current_setting('wifs.lead_event', true), '');
  _reason text := nullif(current_setting('wifs.lead_reason', true), '');
  _activity uuid := nullif(current_setting('wifs.lead_activity', true), '')::uuid;
  _changed boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.lead_history(lead_id, actor_id, event, to_owner_id, to_status, to_follow_up, to_next_action)
    VALUES (NEW.id, auth.uid(), 'CREATED', NEW.owner_id, NEW.status, NEW.next_follow_up, NEW.next_action);
    RETURN NEW;
  END IF;
  IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN
    INSERT INTO public.lead_history(lead_id, actor_id, event, from_owner_id, to_owner_id, reason)
    VALUES (NEW.id, auth.uid(), 'REASSIGNED', OLD.owner_id, NEW.owner_id, CASE WHEN _event = 'REASSIGN' THEN _reason END);
  END IF;
  _changed := NEW.status IS DISTINCT FROM OLD.status OR NEW.next_follow_up IS DISTINCT FROM OLD.next_follow_up OR NEW.next_action IS DISTINCT FROM OLD.next_action;
  IF _changed OR _event IN ('FOLLOW_UP', 'RESCHEDULE') THEN
    INSERT INTO public.lead_history(lead_id, actor_id, event, from_status, to_status, from_follow_up, to_follow_up, from_next_action, to_next_action, reason, activity_id)
    VALUES (NEW.id, auth.uid(),
      CASE WHEN _event = 'FOLLOW_UP' THEN 'FOLLOW_UP_RECORDED' WHEN _event = 'RESCHEDULE' THEN 'RESCHEDULED'
           WHEN NEW.status IS DISTINCT FROM OLD.status THEN 'STATUS_CHANGED' ELSE 'UPDATED' END,
      OLD.status, NEW.status, OLD.next_follow_up, NEW.next_follow_up, OLD.next_action, NEW.next_action,
      CASE WHEN _event = 'RESCHEDULE' THEN _reason END, CASE WHEN _event = 'FOLLOW_UP' THEN _activity END);
  END IF;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.log_lead_history() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER leads_log_history AFTER INSERT OR UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.log_lead_history();

CREATE OR REPLACE FUNCTION public.notify_lead_assigned() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE _customer text; _prev text;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.owner_id IS NOT DISTINCT FROM OLD.owner_id THEN RETURN NEW; END IF;
  IF auth.uid() IS NOT NULL AND NEW.owner_id = auth.uid() THEN RETURN NEW; END IF;
  SELECT c.full_name INTO _customer FROM public.customers c WHERE c.id = NEW.customer_id;
  IF TG_OP = 'UPDATE' THEN SELECT p.full_name INTO _prev FROM public.profiles p WHERE p.id = OLD.owner_id; END IF;
  INSERT INTO public.notifications(user_id, title, body, link)
  VALUES (NEW.owner_id,
    CASE WHEN TG_OP = 'INSERT' THEN 'Lead assigned to you: ' ELSE 'Lead reassigned to you: ' END || NEW.lead_code,
    concat_ws(' · ', 'Customer: ' || coalesce(_customer, 'Unavailable'),
      'Product: ' || initcap(replace(lower(NEW.product_interest), '_', ' ')),
      CASE WHEN TG_OP = 'UPDATE' THEN 'Previous owner: ' || coalesce(_prev, 'Unavailable') END,
      'Next action: ' || coalesce(NEW.next_action, 'Not set'),
      'Next follow-up: ' || coalesce(to_char(NEW.next_follow_up, 'DD Mon YYYY'), 'Not scheduled')),
    '/leads/' || NEW.id);
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.notify_lead_assigned() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER leads_notify_assigned AFTER INSERT OR UPDATE OF owner_id ON public.leads FOR EACH ROW EXECUTE FUNCTION public.notify_lead_assigned();

CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SET search_path = public AS $$
DECLARE _customer uuid := nullif(_payload->>'customer_id','')::uuid; _lead uuid;
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF _customer IS NOT NULL AND _payload->'customer' IS NOT NULL AND _payload->'customer'<>'null'::jsonb THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 IF _customer IS NULL THEN IF _payload->'customer' IS NULL OR _payload->'customer'='null'::jsonb THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
 IF nullif(_payload->'customer'->>'id','') IS NOT NULL THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 _customer := public.wifs_save_customer(_payload->'customer'); END IF;
 INSERT INTO public.leads(customer_id,product_interest,status,owner_id,referral_id,lead_source,next_follow_up,next_action,notes,created_by)
 VALUES(_customer,_payload->>'product_interest',coalesce(_payload->>'status','NEW'),(_payload->>'owner_id')::uuid,nullif(_payload->>'referral_id','')::uuid,nullif(_payload->>'lead_source',''),nullif(_payload->>'next_follow_up','')::date,nullif(trim(coalesce(_payload->>'next_action','')),''),nullif(_payload->>'notes',''),auth.uid()) RETURNING id INTO _lead;
 RETURN _lead;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_create_lead(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_create_lead(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_record_follow_up(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _lead_id uuid := nullif(_payload->>'lead_id','')::uuid; _lead public.leads; _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
  _closing text := nullif(trim(coalesce(_payload->>'closing_notes','')),'');
BEGIN
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','create') OR NOT public.can_access_lead(auth.uid(), _lead_id, 'edit') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO _lead FROM public.leads WHERE id = _lead_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _lead.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _type NOT IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER') OR _outcome NOT IN ('IN_PROGRESS','CONVERTED','LOST') OR length(_notes) = 0 OR length(_notes) > 5000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  IF _at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'FUTURE_INTERACTION'; END IF;
  IF _outcome = 'IN_PROGRESS' THEN
    IF _next_action IS NULL OR _next IS NULL THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
    IF _next < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
    _closing := NULL;
  ELSE
    _next := NULL; _next_action := NULL;
  END IF;
  INSERT INTO public.lead_activities(lead_id, interaction_type, summary, created_by, interaction_at, outcome, next_action, next_follow_up, closing_notes)
  VALUES (_lead_id, _type, _notes, auth.uid(), _at, _outcome, _next_action, _next, _closing) RETURNING id INTO _id;
  PERFORM set_config('wifs.lead_event', 'FOLLOW_UP', true);
  PERFORM set_config('wifs.lead_activity', _id::text, true);
  UPDATE public.leads SET status = _outcome, next_action = _next_action, next_follow_up = _next WHERE id = _lead_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_activity', '', true);
  RETURN _id;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_record_follow_up(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_record_follow_up(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_reschedule_follow_up(_lead uuid, _follow_up date, _next_action text, _reason text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _row public.leads; _action text := nullif(trim(coalesce(_next_action,'')),''); _why text := nullif(trim(coalesce(_reason,'')),'');
BEGIN
  IF auth.uid() IS NULL OR NOT public.can_access_lead(auth.uid(), _lead, 'edit') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO _row FROM public.leads WHERE id = _lead FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _row.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _follow_up IS NULL OR _action IS NULL OR length(_action) > 500 OR length(coalesce(_why,'')) > 1000 THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
  IF _follow_up < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
  IF _row.next_follow_up IS NOT DISTINCT FROM _follow_up AND _row.next_action IS NOT DISTINCT FROM _action THEN RAISE EXCEPTION 'NOTHING_CHANGED'; END IF;
  PERFORM set_config('wifs.lead_event', 'RESCHEDULE', true);
  PERFORM set_config('wifs.lead_reason', coalesce(_why, ''), true);
  UPDATE public.leads SET next_follow_up = _follow_up, next_action = _action WHERE id = _lead;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_reason', '', true);
  RETURN _lead;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_reschedule_follow_up(uuid, date, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_reschedule_follow_up(uuid, date, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_reassign_lead(_lead uuid, _owner uuid, _reason text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _row public.leads; _why text := nullif(trim(coalesce(_reason,'')),'');
BEGIN
  IF auth.uid() IS NULL OR NOT public.can_access_lead(auth.uid(), _lead, 'approve') OR NOT public.can_access_lead(auth.uid(), _lead, 'edit') THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  IF length(coalesce(_why,'')) > 1000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  SELECT * INTO _row FROM public.leads WHERE id = _lead FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  IF _row.owner_id = _owner THEN RAISE EXCEPTION 'SAME_OWNER'; END IF;
  PERFORM set_config('wifs.lead_event', 'REASSIGN', true);
  PERFORM set_config('wifs.lead_reason', coalesce(_why, ''), true);
  UPDATE public.leads SET owner_id = _owner WHERE id = _lead;
  IF NOT FOUND THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_reason', '', true);
  RETURN jsonb_build_object('lead_id', _lead, 'notified', _owner <> auth.uid());
END; $$;
REVOKE ALL ON FUNCTION public.wifs_reassign_lead(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_reassign_lead(uuid, uuid, text) TO authenticated;

DROP FUNCTION public.wifs_business_people();
CREATE FUNCTION public.wifs_business_people()
RETURNS TABLE(id uuid, full_name text, status public.employee_status, assignable boolean, referrable boolean, employee_code text, designation text, department text, manager_name text, can_follow_up boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id, p.full_name, p.status,
    public.wifs_can_own_lead(auth.uid(), p.id), true,
    p.employee_code, p.designation, d.name, m.full_name,
    public.has_permission(p.id, 'business_activity', 'create') AND public.has_permission(p.id, 'business_activity', 'edit')
  FROM public.profiles p
  LEFT JOIN public.departments d ON d.id = p.department_id
  LEFT JOIN public.profiles m ON m.id = p.manager_id
  WHERE auth.uid() IS NOT NULL
    AND public.has_permission(auth.uid(), 'business_activity', 'view')
    AND p.deleted_at IS NULL
    AND (p.id = auth.uid() OR public.is_super_admin(auth.uid()) OR (public.can_view_employee(auth.uid(), p.id) AND public.in_company_scope(auth.uid(), p.id)));
$$;
REVOKE ALL ON FUNCTION public.wifs_business_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_business_people() TO authenticated;

DROP FUNCTION public.wifs_business_access();
CREATE FUNCTION public.wifs_business_access()
RETURNS TABLE(record_kind text, id uuid, can_edit boolean, can_delete boolean, can_assign boolean, can_follow_up boolean)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT 'customer'::text, c.id,
    public.can_access_customer(auth.uid(), c.id, 'edit'),
    public.can_access_customer(auth.uid(), c.id, 'delete'), false, false
  FROM public.customers c
  UNION ALL
  SELECT 'lead'::text, l.id,
    public.can_access_lead(auth.uid(), l.id, 'edit'),
    public.can_access_lead(auth.uid(), l.id, 'delete'),
    public.can_access_lead(auth.uid(), l.id, 'approve') AND public.can_access_lead(auth.uid(), l.id, 'edit'),
    public.has_permission(auth.uid(), 'business_activity', 'create') AND public.can_access_lead(auth.uid(), l.id, 'edit')
  FROM public.leads l;
$$;
REVOKE ALL ON FUNCTION public.wifs_business_access() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_business_access() TO authenticated;

CREATE OR REPLACE FUNCTION public.send_lead_follow_up_reminders() RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE _today date := public.wifs_business_today(); _n int;
BEGIN
  INSERT INTO public.notifications(user_id, title, body, link, expires_at, reminder_key)
  SELECT l.owner_id,
    CASE WHEN l.next_follow_up < _today THEN 'Lead follow-up overdue: ' ELSE 'Lead follow-up due today: ' END || l.lead_code,
    concat_ws(' · ', 'Customer: ' || coalesce(c.full_name, 'Unavailable'), 'Next action: ' || coalesce(l.next_action, 'Not set'), 'Follow-up date: ' || to_char(l.next_follow_up, 'DD Mon YYYY')),
    '/leads/' || l.id, now() + interval '24 hours',
    'lead_follow_up:' || l.id || ':' || l.next_follow_up || ':' || l.owner_id
  FROM public.leads l LEFT JOIN public.customers c ON c.id = l.customer_id
  JOIN public.profiles p ON p.id = l.owner_id AND p.status = 'active' AND p.deleted_at IS NULL
  WHERE l.next_follow_up <= _today AND l.status NOT IN ('CONVERTED','LOST')
  ON CONFLICT (reminder_key) WHERE reminder_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS _n = ROW_COUNT;
  RETURN _n;
END; $$;
REVOKE ALL ON FUNCTION public.send_lead_follow_up_reminders() FROM PUBLIC, anon, authenticated;
SELECT cron.schedule('wifs-lead-follow-up-reminders', '30 3 * * *', $cron$SELECT public.send_lead_follow_up_reminders();$cron$);



CREATE OR REPLACE FUNCTION public.guard_lead_activity_insert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF (NEW.outcome IS NOT NULL OR NEW.next_action IS NOT NULL OR NEW.next_follow_up IS NOT NULL OR NEW.closing_notes IS NOT NULL)
     AND coalesce(current_setting('wifs.lead_event', true), '') <> 'FOLLOW_UP' THEN
    RAISE EXCEPTION 'INVALID_FOLLOW_UP';
  END IF;
  RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION public.guard_lead_activity_insert() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER lead_activities_guard_insert BEFORE INSERT ON public.lead_activities FOR EACH ROW EXECUTE FUNCTION public.guard_lead_activity_insert();

CREATE OR REPLACE FUNCTION public.wifs_record_follow_up(_payload jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE _lead_id uuid := nullif(_payload->>'lead_id','')::uuid; _lead public.leads; _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
  _closing text := nullif(trim(coalesce(_payload->>'closing_notes','')),'');
BEGIN
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','create') OR NOT public.can_access_lead(auth.uid(), _lead_id, 'edit') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO _lead FROM public.leads WHERE id = _lead_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _lead.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _type NOT IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER') OR _outcome NOT IN ('IN_PROGRESS','CONVERTED','LOST') OR length(_notes) = 0 OR length(_notes) > 5000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  IF _at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'FUTURE_INTERACTION'; END IF;
  IF _outcome = 'IN_PROGRESS' THEN
    IF _next_action IS NULL OR _next IS NULL THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
    IF _next < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
    _closing := NULL;
  ELSE
    _next := NULL; _next_action := NULL;
  END IF;
  PERFORM set_config('wifs.lead_event', 'FOLLOW_UP', true);
  INSERT INTO public.lead_activities(lead_id, interaction_type, summary, created_by, interaction_at, outcome, next_action, next_follow_up, closing_notes)
  VALUES (_lead_id, _type, _notes, auth.uid(), _at, _outcome, _next_action, _next, _closing) RETURNING id INTO _id;
  PERFORM set_config('wifs.lead_activity', _id::text, true);
  UPDATE public.leads SET status = _outcome, next_action = _next_action, next_follow_up = _next WHERE id = _lead_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_activity', '', true);
  RETURN _id;
END; $$;
REVOKE ALL ON FUNCTION public.wifs_record_follow_up(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_record_follow_up(jsonb) TO authenticated;



-- ========== Multiple reporting managers ==========
CREATE TABLE public.employee_managers (
  employee_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  manager_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (employee_id, manager_id),
  CHECK (employee_id <> manager_id)
);
CREATE INDEX employee_managers_manager_idx ON public.employee_managers(manager_id);
GRANT SELECT, INSERT, DELETE ON public.employee_managers TO authenticated;
GRANT ALL ON public.employee_managers TO service_role;
ALTER TABLE public.employee_managers ENABLE ROW LEVEL SECURITY;
INSERT INTO public.employee_managers(employee_id, manager_id)
  SELECT id, manager_id FROM public.profiles WHERE manager_id IS NOT NULL AND manager_id <> id ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.is_manager_of(_manager uuid, _employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select exists (select 1 from public.employee_managers m where m.employee_id = _employee and m.manager_id = _manager)
      or exists (select 1 from public.profiles p where p.id = _employee and p.manager_id = _manager);
$$;

CREATE OR REPLACE FUNCTION public.is_in_hierarchy(_supervisor uuid, _employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  with recursive chain(id, depth) as (
    select x.mid, 1 from (
      select m.manager_id mid from public.employee_managers m where m.employee_id = _employee
      union
      select p.manager_id from public.profiles p where p.id = _employee and p.manager_id is not null
    ) x
    union
    select m.manager_id, c.depth + 1 from public.employee_managers m join chain c on m.employee_id = c.id
    where c.depth < 10
  )
  select exists (select 1 from chain where id = _supervisor);
$$;

CREATE POLICY "view permitted manager links" ON public.employee_managers FOR SELECT TO authenticated
  USING (employee_id = auth.uid() OR manager_id = auth.uid() OR public.can_view_employee(auth.uid(), employee_id));
CREATE POLICY "admins add manager links" ON public.employee_managers FOR INSERT TO authenticated
  WITH CHECK ((public.is_hr_or_admin(auth.uid()) AND employee_id <> auth.uid()) OR public.is_super_admin(auth.uid()));
CREATE POLICY "admins remove manager links" ON public.employee_managers FOR DELETE TO authenticated
  USING ((public.is_hr_or_admin(auth.uid()) AND employee_id <> auth.uid()) OR public.is_super_admin(auth.uid()));

CREATE OR REPLACE FUNCTION public.sync_profile_assignments()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  if new.manager_id is not null and new.manager_id <> new.id
     and (tg_op = 'INSERT' or new.manager_id is distinct from old.manager_id) then
    insert into public.employee_managers(employee_id, manager_id) values (new.id, new.manager_id) on conflict do nothing;
  end if;
  if new.location_id is not null and (tg_op = 'INSERT' or new.location_id is distinct from old.location_id) then
    insert into public.employee_locations(user_id, location_id) values (new.id, new.location_id) on conflict do nothing;
  end if;
  return new;
end $$;
CREATE TRIGGER profiles_sync_assignments AFTER INSERT OR UPDATE OF manager_id, location_id ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.sync_profile_assignments();

INSERT INTO public.employee_locations(user_id, location_id)
  SELECT id, location_id FROM public.profiles WHERE location_id IS NOT NULL ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.notify_leave_submitted()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare p public.profiles; _extra uuid[];
begin
  select * into p from public.profiles where id = new.employee_id;
  select notify_user_ids into _extra from public.leave_policy_sets where id = p.leave_policy_id and active;
  insert into public.notifications (user_id, title, body, link)
  select distinct r.id, 'Leave request: ' || p.full_name,
    new.start_date::text || case when new.end_date <> new.start_date then ' to ' || new.end_date::text else '' end
      || case when new.half_day then ' (half day)' else '' end || ' · ' || lower(new.status::text), '/leave'
  from public.profiles r
  where r.status = 'active' and r.id <> new.employee_id
    and (public.is_manager_of(r.id, new.employee_id) or r.id = any(coalesce(_extra, '{}')))
    and public.can_view_employee(r.id, new.employee_id);
  return new;
end; $$;

INSERT INTO public.role_permissions(role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
  SELECT id, 'staff', true, false, false, false, false FROM public.roles WHERE base_role = 'ado'
  ON CONFLICT DO NOTHING;

-- ========== Attendance ==========
CREATE OR REPLACE FUNCTION public.authorized_office_for(_uid uuid, _lat double precision, _lon double precision, _accuracy double precision)
RETURNS TABLE(office_id uuid, dist double precision) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
declare _gps boolean := coalesce((select require_gps from public.organization_settings limit 1), true);
  _slack double precision := least(greatest(coalesce(_accuracy, 0), 0), 30);
begin
  if not exists (select 1 from public.employee_locations el join public.office_locations o on o.id = el.location_id
                 where el.user_id = _uid and o.active) then
    raise exception 'NO_AUTHORIZED_LOCATION';
  end if;
  if _lat is null or _lon is null then
    if _gps then raise exception 'LOCATION_REQUIRED'; end if;
    return query select el.location_id, null::double precision
      from public.employee_locations el join public.office_locations o on o.id = el.location_id
      where el.user_id = _uid and o.active order by o.created_at limit 1;
    return;
  end if;
  if not exists (select 1 from public.employee_locations el join public.office_locations o on o.id = el.location_id
                 where el.user_id = _uid and o.active and o.latitude is not null and o.longitude is not null) then
    raise exception 'OFFICE_NOT_CONFIGURED';
  end if;
  if _accuracy is not null and _accuracy > 150 then raise exception 'POOR_ACCURACY'; end if;
  return query
    select o.id, public.distance_meters(_lat,_lon,o.latitude,o.longitude) d
    from public.employee_locations el join public.office_locations o on o.id = el.location_id
    where el.user_id = _uid and o.active and o.latitude is not null and o.longitude is not null
      and public.distance_meters(_lat,_lon,o.latitude,o.longitude) <= o.radius_meters + _slack
    order by d limit 1;
  if not found then raise exception 'OUTSIDE_OFFICE'; end if;
end; $$;

CREATE OR REPLACE FUNCTION public.authorized_office_for(_uid uuid, _lat double precision, _lon double precision)
RETURNS TABLE(office_id uuid, dist double precision) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select * from public.authorized_office_for(_uid, _lat, _lon, null::double precision);
$$;

CREATE OR REPLACE FUNCTION public.auto_close_open_attendance(_uid uuid DEFAULT NULL::uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare s public.organization_settings; _n int; _tz text; _end time;
begin
  select * into s from public.organization_settings limit 1;
  _tz := coalesce(s.timezone, 'Asia/Kolkata'); _end := coalesce(s.office_end, time '18:00');
  update public.attendance a set
    check_out_time = case
      when a.check_in_time < ((a.attendance_date + _end) at time zone _tz) then (a.attendance_date + _end) at time zone _tz
      else greatest(a.check_in_time, ((a.attendance_date + 1)::timestamp - interval '1 second') at time zone _tz) end,
    status = 'checked_out', auto_checked_out = true
  where a.status = 'checked_in' and a.check_out_time is null
    and (_uid is null or a.employee_id = _uid)
    and ((a.check_in_time < ((a.attendance_date + _end) at time zone _tz) and now() >= ((a.attendance_date + _end) at time zone _tz))
      or now() >= ((a.attendance_date + 1)::timestamp at time zone _tz));
  get diagnostics _n = row_count;
  return _n;
end $$;

CREATE OR REPLACE FUNCTION public.check_in(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare
  _uid uuid := auth.uid(); _office_id uuid; _dist double precision;
  _tz text := coalesce((select timezone from public.organization_settings limit 1), 'Asia/Kolkata');
  _today date := (now() at time zone _tz)::date;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if not exists (select 1 from public.profiles where id = _uid and status = 'active') then raise exception 'INACTIVE_EMPLOYEE'; end if;
  select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon, _accuracy);
  perform public.auto_close_open_attendance(_uid);
  if exists (select 1 from public.attendance where employee_id=_uid and status='checked_in' and attendance_date = _today) then
    raise exception 'ALREADY_CHECKED_IN';
  end if;
  insert into public.attendance (employee_id, attendance_date, check_in_time, check_in_latitude, check_in_longitude, check_in_accuracy, status, office_location_id)
  values (_uid,_today, now(), _lat,_lon,_accuracy,'checked_in',_office_id) returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_IN','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id, 'accuracy_m', _accuracy));
  return _row;
end; $$;

CREATE OR REPLACE FUNCTION public.check_out(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare
  _uid uuid := auth.uid(); _office_id uuid; _dist double precision;
  _tz text := coalesce((select timezone from public.organization_settings limit 1), 'Asia/Kolkata');
  _today date := (now() at time zone _tz)::date;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon, _accuracy);
  perform public.auto_close_open_attendance(_uid);
  select * into _row from public.attendance where employee_id=_uid and status='checked_in' and attendance_date = _today
    order by check_in_time desc limit 1;
  if _row.id is null then raise exception 'NOT_CHECKED_IN'; end if;
  update public.attendance set check_out_time = now(), check_out_latitude=_lat, check_out_longitude=_lon,
    check_out_accuracy=_accuracy, status='checked_out' where id=_row.id and status='checked_in' returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_OUT','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id, 'accuracy_m', _accuracy, 'attendance_date', _row.attendance_date));
  return _row;
end; $$;

-- ========== Lead referrals ==========
CREATE OR REPLACE FUNCTION public.wifs_can_refer(_actor uuid, _ref uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select _actor is not null and exists (
    select 1 from public.profiles p
    where p.id = _ref and p.deleted_at is null and p.status = 'active'
      and (p.id = _actor or public.is_hr_or_admin(_actor) or public.is_super_admin(_actor)
        or not exists (select 1 from public.user_companies where user_id = _actor)
        or public.in_company_scope(_actor, p.id)));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_can_refer(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_can_refer(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.guard_lead_assignment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE _owner_changed boolean; _referral_changed boolean; _uid uuid := auth.uid();
BEGIN
  IF TG_OP = 'INSERT' THEN
    _owner_changed := true; _referral_changed := true; NEW.previous_owner_id := NULL;
  ELSE
    _owner_changed := NEW.owner_id IS DISTINCT FROM OLD.owner_id;
    _referral_changed := NEW.referral_id IS DISTINCT FROM OLD.referral_id;
    NEW.assigned_by := OLD.assigned_by; NEW.assigned_at := OLD.assigned_at; NEW.previous_owner_id := OLD.previous_owner_id;
  END IF;
  IF _uid IS NOT NULL THEN
    IF _owner_changed AND NOT public.wifs_can_own_lead(_uid, NEW.owner_id) THEN RAISE EXCEPTION 'INVALID_LEAD_OWNER'; END IF;
    IF _owner_changed AND (TG_OP = 'UPDATE' OR NEW.owner_id <> _uid) AND NOT public.has_permission(_uid, 'business_activity', 'approve') THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
    IF _referral_changed AND NEW.referral_id IS NOT NULL AND NOT public.wifs_can_refer(_uid, NEW.referral_id) THEN RAISE EXCEPTION 'INVALID_LEAD_REFERRAL'; END IF;
  END IF;
  IF _owner_changed THEN
    IF TG_OP = 'UPDATE' THEN NEW.previous_owner_id := OLD.owner_id; END IF;
    NEW.assigned_by := _uid; NEW.assigned_at := now();
  END IF;
  RETURN NEW;
END; $$;

CREATE OR REPLACE FUNCTION public.wifs_business_people()
RETURNS TABLE(id uuid, full_name text, status employee_status, assignable boolean, referrable boolean, employee_code text, designation text, department text, manager_name text, can_follow_up boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT p.id, p.full_name, p.status,
    public.wifs_can_own_lead(auth.uid(), p.id), public.wifs_can_refer(auth.uid(), p.id),
    p.employee_code, p.designation, d.name, m.full_name,
    public.has_permission(p.id, 'business_activity', 'create') AND public.has_permission(p.id, 'business_activity', 'edit')
  FROM public.profiles p
  LEFT JOIN public.departments d ON d.id = p.department_id
  LEFT JOIN public.profiles m ON m.id = p.manager_id
  WHERE auth.uid() IS NOT NULL
    AND public.has_permission(auth.uid(), 'business_activity', 'view')
    AND p.deleted_at IS NULL
    AND (p.id = auth.uid() OR public.is_super_admin(auth.uid())
      OR (public.can_view_employee(auth.uid(), p.id) AND public.in_company_scope(auth.uid(), p.id))
      OR public.wifs_can_refer(auth.uid(), p.id));
$$;

-- ========== Tasks ==========
ALTER TABLE public.tasks ADD COLUMN task_type text, ADD COLUMN task_type_other text,
  ADD COLUMN company_id uuid REFERENCES public.companies(id) ON DELETE SET NULL, ADD COLUMN company_other text;
ALTER TABLE public.tasks ADD CONSTRAINT tasks_task_type_check CHECK (task_type IS NULL OR task_type IN ('NEW_BUSINESS','SERVICING','OPERATION','RENEWAL','OTHER'));
ALTER TABLE public.tasks ADD CONSTRAINT tasks_other_text_len CHECK (coalesce(length(task_type_other),0) <= 120 AND coalesce(length(company_other),0) <= 120);

CREATE TABLE public.task_assignees (
  task_id uuid NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (task_id, user_id)
);
CREATE INDEX task_assignees_user_idx ON public.task_assignees(user_id);
GRANT SELECT, INSERT, DELETE ON public.task_assignees TO authenticated;
GRANT ALL ON public.task_assignees TO service_role;
ALTER TABLE public.task_assignees ENABLE ROW LEVEL SECURITY;
INSERT INTO public.task_assignees(task_id, user_id) SELECT id, assignee_id FROM public.tasks ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.is_task_assignee(_task uuid, _user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select exists (select 1 from public.task_assignees where task_id = _task and user_id = _user);
$$;
CREATE OR REPLACE FUNCTION public.can_manage_task(_task uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select exists (select 1 from public.tasks t where t.id = _task and (public.is_super_admin(auth.uid())
    or ((public.has_permission(auth.uid(),'tasks','edit') or public.has_permission(auth.uid(),'tasks','create'))
        and (public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), t.assignee_id) or t.created_by = auth.uid()))));
$$;

CREATE POLICY "view task assignees" ON public.task_assignees FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR EXISTS (SELECT 1 FROM public.tasks t WHERE t.id = task_id));
CREATE POLICY "managers add task assignees" ON public.task_assignees FOR INSERT TO authenticated
  WITH CHECK (public.can_manage_task(task_id) AND (public.is_super_admin(auth.uid()) OR public.in_company_scope(auth.uid(), user_id)));
CREATE POLICY "managers remove task assignees" ON public.task_assignees FOR DELETE TO authenticated
  USING (public.can_manage_task(task_id));

DROP POLICY "view permitted tasks" ON public.tasks;
CREATE POLICY "view permitted tasks" ON public.tasks FOR SELECT TO authenticated
  USING (is_super_admin(auth.uid()) OR assignee_id = auth.uid() OR created_by = auth.uid() OR public.is_task_assignee(id, auth.uid())
    OR (has_permission(auth.uid(), 'tasks', 'view') AND can_view_employee(auth.uid(), assignee_id) AND in_company_scope(auth.uid(), assignee_id)));
DROP POLICY "assignee updates own task" ON public.tasks;
CREATE POLICY "assignee updates own task" ON public.tasks FOR UPDATE TO authenticated
  USING (assignee_id = auth.uid() OR public.is_task_assignee(id, auth.uid()))
  WITH CHECK (assignee_id = auth.uid() OR public.is_task_assignee(id, auth.uid()));

CREATE OR REPLACE FUNCTION public.sync_task_primary_assignee()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  insert into public.task_assignees(task_id, user_id) values (new.id, new.assignee_id) on conflict do nothing;
  return new;
end $$;
CREATE TRIGGER tasks_sync_primary_assignee AFTER INSERT OR UPDATE OF assignee_id ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.sync_task_primary_assignee();

CREATE OR REPLACE FUNCTION public.guard_task_company()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  if new.company_id is not null and auth.uid() is not null
     and (tg_op = 'INSERT' or new.company_id is distinct from old.company_id)
     and not (public.is_hr_or_admin(auth.uid()) or public.in_company(auth.uid(), new.company_id)) then
    raise exception 'COMPANY_NOT_ALLOWED';
  end if;
  if new.company_id is not null then new.company_other := null; end if;
  if new.task_type is distinct from 'OTHER' then new.task_type_other := null; end if;
  return new;
end $$;
CREATE TRIGGER tasks_guard_company BEFORE INSERT OR UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.guard_task_company();

CREATE OR REPLACE FUNCTION public.notify_task_coassignee()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare t public.tasks;
begin
  select * into t from public.tasks where id = new.task_id;
  if t.id is not null and new.user_id <> t.assignee_id and new.user_id is distinct from auth.uid() then
    insert into public.notifications (user_id, title, body, link) values (new.user_id, 'New task assigned', t.title, '/tasks');
  end if;
  return new;
end $$;
CREATE TRIGGER task_assignees_notify AFTER INSERT ON public.task_assignees
  FOR EACH ROW EXECUTE FUNCTION public.notify_task_coassignee();

CREATE OR REPLACE FUNCTION public.notify_task_updated()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  if (new.status is distinct from old.status or new.progress is distinct from old.progress) then
    insert into public.notifications (user_id, title, body, link)
    select x.u, 'Task updated',
      case when x.u = new.created_by then new.title || ' — ' || replace(new.status::text,'_',' ') || ' (' || new.progress || '%)' else new.title end, '/tasks'
    from (select new.created_by u union select new.assignee_id union select user_id from public.task_assignees where task_id = new.id) x
    where x.u is not null and x.u <> coalesce(auth.uid(), '00000000-0000-0000-0000-000000000000'::uuid);
  end if;
  return new;
end; $$;

-- ========== Daily work logs ==========
ALTER TABLE public.daily_work_logs DROP CONSTRAINT daily_work_logs_employee_id_log_date_key;
ALTER TABLE public.daily_work_logs ADD COLUMN start_time time, ADD COLUMN end_time time;
ALTER TABLE public.daily_work_logs ADD CONSTRAINT daily_work_logs_time_check CHECK (start_time IS NULL OR end_time IS NULL OR start_time <> end_time);
CREATE INDEX daily_work_logs_emp_date_idx ON public.daily_work_logs(employee_id, log_date);

-- ========== Audience targeting ==========
CREATE OR REPLACE FUNCTION public.wifs_audience_ok(_all_roles boolean, _roles app_role[], _all_companies boolean, _companies uuid[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  select auth.uid() is not null and (public.is_super_admin(auth.uid()) or (
    (_all_roles or exists (select 1 from public.user_roles where user_id = auth.uid() and role = any(coalesce(_roles,'{}'))))
    and (_all_companies or exists (select 1 from public.user_companies where user_id = auth.uid() and company_id = any(coalesce(_companies,'{}'))))));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_audience_ok(boolean, app_role[], boolean, uuid[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_audience_ok(boolean, app_role[], boolean, uuid[]) TO authenticated, service_role;

ALTER TABLE public.announcements ADD COLUMN all_roles boolean NOT NULL DEFAULT true,
  ADD COLUMN target_roles app_role[] NOT NULL DEFAULT '{}',
  ADD COLUMN all_companies boolean NOT NULL DEFAULT true,
  ADD COLUMN company_ids uuid[] NOT NULL DEFAULT '{}';
ALTER TABLE public.announcements ADD CONSTRAINT announcements_audience_check CHECK ((all_roles OR cardinality(target_roles) > 0) AND (all_companies OR cardinality(company_ids) > 0));
DROP POLICY "read announcements" ON public.announcements;
CREATE POLICY "read announcements" ON public.announcements FOR SELECT TO authenticated
  USING (has_permission(auth.uid(), 'announcements', 'view') AND (is_hr_or_admin(auth.uid())
    OR (active AND public.wifs_audience_ok(all_roles, target_roles, all_companies, company_ids))));

CREATE OR REPLACE FUNCTION public.notify_announcement()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
begin
  if new.active and (tg_op = 'INSERT' or not old.active) then
    insert into public.notifications (user_id, title, body, link)
    select p.id, 'New announcement', new.title, '/announcements' from public.profiles p
    where p.status = 'active' and p.deleted_at is null
      and (public.is_super_admin(p.id) or (
        (new.all_roles or exists (select 1 from public.user_roles r where r.user_id = p.id and r.role = any(new.target_roles)))
        and (new.all_companies or exists (select 1 from public.user_companies c where c.user_id = p.id and c.company_id = any(new.company_ids)))));
  end if;
  return new;
end; $$;

ALTER TABLE public.useful_links ADD COLUMN all_roles boolean NOT NULL DEFAULT false,
  ADD COLUMN all_companies boolean NOT NULL DEFAULT true,
  ADD COLUMN company_ids uuid[] NOT NULL DEFAULT '{}';
DROP POLICY "useful links view" ON public.useful_links;
CREATE POLICY "useful links view" ON public.useful_links FOR SELECT TO authenticated
  USING (has_permission(auth.uid(), 'useful_links', 'edit') OR (active AND has_permission(auth.uid(), 'useful_links', 'view')
    AND public.wifs_audience_ok(all_roles, roles, all_companies, company_ids)));

-- ========== Tutorial videos ==========
ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY['dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs','documents','announcements','notifications','companies','business_activity','audit_logs','useful_links','tutorials']));

CREATE TABLE public.tutorial_videos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 150),
  description text CHECK (description IS NULL OR length(description) <= 1000),
  video_url text NOT NULL CHECK (video_url ~* '^https://' AND length(video_url) <= 500),
  category text NOT NULL DEFAULT 'General' CHECK (length(trim(category)) BETWEEN 1 AND 60),
  display_order integer NOT NULL DEFAULT 0,
  active boolean NOT NULL DEFAULT true,
  all_roles boolean NOT NULL DEFAULT true,
  target_roles app_role[] NOT NULL DEFAULT '{}',
  all_companies boolean NOT NULL DEFAULT true,
  company_ids uuid[] NOT NULL DEFAULT '{}',
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((all_roles OR cardinality(target_roles) > 0) AND (all_companies OR cardinality(company_ids) > 0))
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.tutorial_videos TO authenticated;
GRANT ALL ON public.tutorial_videos TO service_role;
ALTER TABLE public.tutorial_videos ENABLE ROW LEVEL SECURITY;
CREATE POLICY "tutorials view" ON public.tutorial_videos FOR SELECT TO authenticated
  USING (has_permission(auth.uid(), 'tutorials', 'edit') OR (active AND has_permission(auth.uid(), 'tutorials', 'view')
    AND public.wifs_audience_ok(all_roles, target_roles, all_companies, company_ids)));
CREATE POLICY "tutorials create" ON public.tutorial_videos FOR INSERT TO authenticated
  WITH CHECK (has_permission(auth.uid(), 'tutorials', 'create'));
CREATE POLICY "tutorials edit" ON public.tutorial_videos FOR UPDATE TO authenticated
  USING (has_permission(auth.uid(), 'tutorials', 'edit')) WITH CHECK (has_permission(auth.uid(), 'tutorials', 'edit'));
CREATE POLICY "tutorials delete" ON public.tutorial_videos FOR DELETE TO authenticated
  USING (has_permission(auth.uid(), 'tutorials', 'delete'));
CREATE TRIGGER tutorial_videos_updated_at BEFORE UPDATE ON public.tutorial_videos FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

INSERT INTO public.role_permissions(role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
  SELECT id, 'tutorials', true, base_role IN ('super_admin','admin'), base_role IN ('super_admin','admin'), base_role IN ('super_admin','admin'), false
  FROM public.roles ON CONFLICT DO NOTHING;


CREATE TABLE public.meetings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  description text,
  meeting_date date NOT NULL,
  start_time time without time zone NOT NULL,
  end_time time without time zone NOT NULL,
  meeting_link text NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  status text NOT NULL DEFAULT 'scheduled',
  created_at timestamp with time zone NOT NULL DEFAULT now(),
  updated_at timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT meetings_status_check CHECK (status IN ('scheduled', 'completed', 'cancelled')),
  CONSTRAINT meetings_time_check CHECK (end_time > start_time)
);

CREATE TABLE public.meeting_participants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  meeting_id uuid NOT NULL REFERENCES public.meetings(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  attendance_status text NOT NULL DEFAULT 'pending',
  created_at timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT meeting_participants_unique UNIQUE (meeting_id, employee_id),
  CONSTRAINT meeting_attendance_status_check CHECK (attendance_status IN ('pending', 'accepted', 'declined'))
);

GRANT SELECT ON public.meetings TO authenticated;
GRANT SELECT ON public.meeting_participants TO authenticated;
GRANT ALL ON public.meetings TO service_role;
GRANT ALL ON public.meeting_participants TO service_role;

ALTER TABLE public.meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meeting_participants ENABLE ROW LEVEL SECURITY;

CREATE INDEX meetings_schedule_idx ON public.meetings (meeting_date, start_time);
CREATE INDEX meetings_creator_idx ON public.meetings (created_by);
CREATE INDEX meeting_participants_employee_idx ON public.meeting_participants (employee_id, meeting_id);

ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check
CHECK (module = ANY (ARRAY['dashboard', 'staff', 'attendance', 'leave', 'payroll', 'locations', 'reports', 'settings', 'roles', 'employees', 'tasks', 'work_logs', 'documents', 'announcements', 'notifications', 'companies', 'business_activity', 'audit_logs', 'useful_links', 'tutorials', 'meetings']));

INSERT INTO public.role_permissions
  (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, 'meetings', true, true,
       r.base_role IN ('admin', 'super_admin'),
       r.base_role IN ('admin', 'super_admin'), false
FROM public.roles r
ON CONFLICT (role_id, module) DO NOTHING;


CREATE OR REPLACE FUNCTION public.can_view_meeting(_meeting uuid, _user uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.meetings m
    WHERE m.id = _meeting
      AND (m.created_by = _user OR public.is_admin(_user) OR EXISTS (
        SELECT 1 FROM public.meeting_participants mp
        WHERE mp.meeting_id = m.id AND mp.employee_id = _user
      ))
  );
$$;

CREATE OR REPLACE FUNCTION public.can_manage_meeting(_meeting uuid, _user uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.meetings m
    WHERE m.id = _meeting AND (m.created_by = _user OR public.is_admin(_user))
  );
$$;

REVOKE EXECUTE ON FUNCTION public.can_view_meeting(uuid, uuid) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.can_manage_meeting(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.can_view_meeting(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_meeting(uuid, uuid) TO authenticated, service_role;

CREATE POLICY "view own meetings"
ON public.meetings FOR SELECT TO authenticated
USING (public.can_view_meeting(id, auth.uid()));

CREATE POLICY "view own meeting participants"
ON public.meeting_participants FOR SELECT TO authenticated
USING (public.can_view_meeting(meeting_id, auth.uid()));


CREATE OR REPLACE FUNCTION public.meeting_employee_directory()
RETURNS TABLE(id uuid, full_name text, email text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.id, p.full_name, p.email
  FROM public.profiles p
  WHERE p.status = 'active' AND p.deleted_at IS NULL
  ORDER BY p.full_name, p.email;
$$;

REVOKE EXECUTE ON FUNCTION public.meeting_employee_directory() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.meeting_employee_directory() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.validate_meeting()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF length(trim(NEW.title)) = 0 OR length(NEW.title) > 200 THEN
    RAISE EXCEPTION 'Meeting title is required and must be at most 200 characters.';
  END IF;
  IF NEW.description IS NOT NULL AND length(NEW.description) > 5000 THEN
    RAISE EXCEPTION 'Meeting description must be at most 5000 characters.';
  END IF;
  IF NEW.meeting_link !~ '^https?://[^[:space:]]+$' OR length(NEW.meeting_link) > 2048 THEN
    RAISE EXCEPTION 'Meeting link must be a valid http or https URL.';
  END IF;
  IF NEW.end_time <= NEW.start_time THEN
    RAISE EXCEPTION 'Meeting end time must be later than start time.';
  END IF;
  IF NEW.status = 'scheduled'
     AND (NEW.meeting_date + NEW.start_time) AT TIME ZONE 'Asia/Kolkata' <= now() THEN
    RAISE EXCEPTION 'Meetings cannot be scheduled in the past (IST).';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER meetings_validate
BEFORE INSERT OR UPDATE ON public.meetings
FOR EACH ROW EXECUTE FUNCTION public.validate_meeting();

CREATE TRIGGER meetings_set_updated_at
BEFORE UPDATE ON public.meetings
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


CREATE OR REPLACE FUNCTION public.create_meeting(_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_participants uuid[] := '{}'::uuid[];
  v_employee uuid;
  v_count integer;
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Sign in is required.';
  END IF;
  IF NOT public.has_permission(v_actor, 'meetings', 'create') THEN
    RAISE EXCEPTION 'You do not have permission to schedule meetings.';
  END IF;

  SELECT coalesce(array_agg(DISTINCT x.value::uuid), '{}'::uuid[])
  INTO v_participants
  FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb)) AS x(value);

  IF coalesce(array_length(v_participants, 1), 0) = 0 THEN
    RAISE EXCEPTION 'Select at least one participant.';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN
    RAISE EXCEPTION 'Every participant must be an active user.';
  END IF;

  v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' ||
    to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST';

  INSERT INTO public.meetings
    (title, description, meeting_date, start_time, end_time, meeting_link, created_by, status)
  VALUES
    (v_title, v_description, v_date, v_start, v_end, v_link, v_actor, 'scheduled')
  RETURNING id INTO v_id;

  INSERT INTO public.meeting_participants (meeting_id, employee_id)
  SELECT v_id, x FROM unnest(v_participants) AS x;

  FOR v_employee IN
    SELECT x FROM unnest(v_participants) AS x WHERE x <> v_actor
  LOOP
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    VALUES (
      v_employee,
      'Meeting invitation: ' || v_title,
      'You are invited on ' || v_schedule || '.',
      '/meetings?meeting=' || v_id,
      'meeting:' || v_id || ':invited:' || v_employee
    ) ON CONFLICT DO NOTHING;
  END LOOP;

  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_meeting(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.create_meeting(jsonb) TO authenticated, service_role;


CREATE OR REPLACE FUNCTION public.update_meeting(_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid := (_payload->>'id')::uuid;
  v_old public.meetings%ROWTYPE;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_participants uuid[] := '{}'::uuid[];
  v_old_participants uuid[] := '{}'::uuid[];
  v_added uuid[] := '{}'::uuid[];
  v_removed uuid[] := '{}'::uuid[];
  v_retained uuid[] := '{}'::uuid[];
  v_count integer;
  v_event uuid := gen_random_uuid();
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Sign in is required.';
  END IF;

  SELECT * INTO v_old FROM public.meetings WHERE id = v_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Meeting not found.';
  END IF;
  IF NOT public.can_manage_meeting(v_id, v_actor) THEN
    RAISE EXCEPTION 'Only the meeting creator or an administrator can edit this meeting.';
  END IF;
  IF v_old.status = 'cancelled' THEN
    RAISE EXCEPTION 'A cancelled meeting cannot be edited.';
  END IF;

  SELECT coalesce(array_agg(DISTINCT x.value::uuid), '{}'::uuid[])
  INTO v_participants
  FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb)) AS x(value);
  IF coalesce(array_length(v_participants, 1), 0) = 0 THEN
    RAISE EXCEPTION 'Select at least one participant.';
  END IF;

  SELECT count(*) INTO v_count
  FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN
    RAISE EXCEPTION 'Every participant must be an active user.';
  END IF;

  SELECT coalesce(array_agg(mp.employee_id), '{}'::uuid[])
  INTO v_old_participants
  FROM public.meeting_participants mp WHERE mp.meeting_id = v_id;

  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_added
  FROM unnest(v_participants) AS x WHERE NOT x = ANY(v_old_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_removed
  FROM unnest(v_old_participants) AS x WHERE NOT x = ANY(v_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_retained
  FROM unnest(v_participants) AS x WHERE x = ANY(v_old_participants);

  v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' ||
    to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST';

  UPDATE public.meetings
  SET title = v_title,
      description = v_description,
      meeting_date = v_date,
      start_time = v_start,
      end_time = v_end,
      meeting_link = v_link,
      status = 'scheduled'
  WHERE id = v_id;

  DELETE FROM public.meeting_participants
  WHERE meeting_id = v_id AND employee_id = ANY(v_removed);
  INSERT INTO public.meeting_participants (meeting_id, employee_id)
  SELECT v_id圆弧, x FROM unnest(v_added) AS x;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x,
    'Removed from meeting: ' || v_old.title,
    'You are no longer a participant in the meeting scheduled for ' || to_char(v_old.meeting_date, 'DD Mon YYYY') || '.',
    '/meetings',
    'meeting:' || v_id || ':' || v_event || ':removed:' || x
  FROM unnest(v_removed) AS x WHERE x <> v_actor
  ON CONFLICT DO NOTHING;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x,
    'Meeting invitation: ' || v_title,
    'You are invited on ' || v_schedule || '.',
    '/meetings?meeting=' || v_id,
    'meeting:' || v_id || ':' || v_event || ':invited:' || x
  FROM unnest(v_added) AS x WHERE x <> v_actor
  ON CONFLICT DO NOTHING;

  IF v_old.title IS DISTINCT FROM v_title
     OR v_old.description IS DISTINCT FROM v_description
     OR v_old.meeting_date IS DISTINCT FROM v_date
     OR v_old.start_time IS DISTINCT FROM v_start
     OR v_old.end_time IS DISTINCT FROM v_end
     OR v_old.meeting_link IS DISTINCT FROM v_link THEN
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    SELECT x,
      'Meeting updated: ' || v_title,
      'Current schedule: ' || v_schedule || '. Open the meeting for the latest agenda and link.',
      '/meetings?meeting=' || v_id,
      'meeting:' || v_id || ':' || v_event || ':updated:' || x
    FROM unnest(v_retained) AS x WHERE x <> v_actor
    ON CONFLICT DO NOTHING;
  END IF;

  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.update_meeting(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.update_meeting(jsonb) TO authenticated, service_role;


CREATE OR REPLACE FUNCTION public.cancel_meeting(_meeting uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_meeting public.meetings%ROWTYPE;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Sign in is required.';
  END IF;
  SELECT * INTO v_meeting FROM public.meetings WHERE id = _meeting FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Meeting not found.';
  END IF;
  IF NOT public.can_manage_meeting(_meeting, v_actor) THEN
    RAISE EXCEPTION 'Only the meeting creator or an administrator can cancel this meeting.';
  END IF;
  IF v_meeting.status = 'cancelled' THEN
    RETURN;
  END IF;
  UPDATE public.meetings SET status = 'cancelled' WHERE id = _meeting;
  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT mp.employee_id,
    'Meeting cancelled: ' || v_meeting.title,
    'The meeting on ' || to_char(v_meeting.meeting_date, 'DD Mon YYYY') || ', ' ||
      to_char(v_meeting.start_time, 'HH24:MI') || ' IST was cancelled.',
    '/meetings?meeting=' || _meeting,
    'meeting:' || _meeting || ':cancelled:' || mp.employee_id
  FROM public.meeting_participants mp
  WHERE mp.meeting_id = _meeting AND mp.employee_id <> v_actor
  ON CONFLICT DO NOTHING;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.cancel_meeting(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.cancel_meeting(uuid) TO authenticated, service_role;


CREATE OR REPLACE FUNCTION public.update_meeting(_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid := (_payload->>'id')::uuid;
  v_old public.meetings%ROWTYPE;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_participants uuid[] := '{}'::uuid[];
  v_old_participants uuid[] := '{}'::uuid[];
  v_added uuid[] := '{}'::uuid[];
  v_removed uuid[] := '{}'::uuid[];
  v_retained uuid[] := '{}'::uuid[];
  v_count integer;
  v_event uuid := gen_random_uuid();
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  SELECT * INTO v_old FROM public.meetings WHERE id = v_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found.'; END IF;
  IF NOT public.can_manage_meeting(v_id, v_actor) THEN
    RAISE EXCEPTION 'Only the meeting creator or an administrator can edit this meeting.';
  END IF;
  IF v_old.status = 'cancelled' THEN RAISE EXCEPTION 'A cancelled meeting cannot be edited.'; END IF;

  SELECT coalesce(array_agg(DISTINCT x.value::uuid), '{}'::uuid[]) INTO v_participants
  FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb)) AS x(value);
  IF coalesce(array_length(v_participants, 1), 0) = 0 THEN
    RAISE EXCEPTION 'Select at least one participant.';
  END IF;
  SELECT count(*) INTO v_count FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN
    RAISE EXCEPTION 'Every participant must be an active user.';
  END IF;

  SELECT coalesce(array_agg(mp.employee_id), '{}'::uuid[]) INTO v_old_participants
  FROM public.meeting_participants mp WHERE mp.meeting_id = v_id;
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_added
  FROM unnest(v_participants) AS x WHERE NOT x = ANY(v_old_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_removed
  FROM unnest(v_old_participants) AS x WHERE NOT x = ANY(v_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_retained
  FROM unnest(v_participants) AS x WHERE x = ANY(v_old_participants);

  v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' ||
    to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST';

  UPDATE public.meetings SET
    title = v_title, description = v_description, meeting_date = v_date,
    start_time = v_start, end_time = v_end, meeting_link = v_link, status = 'scheduled'
  WHERE id = v_id;
  DELETE FROM public.meeting_participants
  WHERE meeting_id = v_id AND employee_id = ANY(v_removed);
  INSERT INTO public.meeting_participants (meeting_id, employee_id)
  SELECT v_id, x FROM unnest(v_added) AS x;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x, 'Removed from meeting: ' || v_old.title,
    'You are no longer a participant in the meeting scheduled for ' || to_char(v_old.meeting_date, 'DD Mon YYYY') || '.',
    '/meetings', 'meeting:' || v_id || ':' || v_event || ':removed:' || x
  FROM unnest(v_removed) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x, 'Meeting invitation: ' || v_title, 'You are invited on ' || v_schedule || '.',
    '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':' || v_event || ':invited:' || x
  FROM unnest(v_added) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;

  IF v_old.title IS DISTINCT FROM v_title
     OR v_old.description IS DISTINCT FROM v_description
     OR v_old.meeting_date IS DISTINCT FROM v_date
     OR v_old.start_time IS DISTINCT FROM v_start
     OR v_old.end_time IS DISTINCT FROM v_end
     OR v_old.meeting_link IS DISTINCT FROM v_link THEN
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    SELECT x, 'Meeting updated: ' || v_title,
      'Current schedule: ' || v_schedule || '. Open the meeting for the latest agenda and link.',
      '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':' || v_event || ':updated:' || x
    FROM unnest(v_retained) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;
  END IF;
  RETURN v_id;
END;
$$;


create or replace function public.wifs_import_customers(_rows jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare r jsonb; ids jsonb := '[]'::jsonb; nid uuid;
begin
  if not public.is_admin(auth.uid()) then raise exception 'NOT_ALLOWED'; end if;
  if jsonb_typeof(_rows) <> 'array' or jsonb_array_length(_rows) > 1000 then raise exception 'INVALID_IMPORT'; end if;
  for r in select * from jsonb_array_elements(_rows) loop
    nid := public.wifs_save_customer(r - 'id' || jsonb_build_object('allow_duplicate', false));
    ids := ids || to_jsonb(nid);
  end loop;
  return ids;
end $$;
revoke execute on function public.wifs_import_customers(jsonb) from public, anon;
grant execute on function public.wifs_import_customers(jsonb) to authenticated;

CREATE OR REPLACE FUNCTION public.authorized_office_for(_uid uuid, _lat double precision, _lon double precision, _accuracy double precision)
RETURNS TABLE(office_id uuid, dist double precision)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE
  _gps boolean := coalesce((select require_gps from public.organization_settings limit 1), true);
  _slack double precision := least(greatest(coalesce(_accuracy, 0), 0), 30);
  _office uuid; _distance double precision;
BEGIN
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
END; $$;

CREATE OR REPLACE FUNCTION public.attendance_location_status(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _uid uuid := auth.uid(); _office uuid; _dist double precision; _name text; _code text := 'OK'; _radius integer;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  BEGIN
    SELECT office_id, dist INTO _office, _dist FROM public.authorized_office_for(_uid,_lat,_lon,_accuracy);
  EXCEPTION WHEN raise_exception THEN
    _code := SQLERRM;
    IF _code NOT IN ('NO_AUTHORIZED_LOCATION','LOCATION_REQUIRED','INVALID_LOCATION','OFFICE_NOT_CONFIGURED','OUTSIDE_OFFICE','POOR_ACCURACY') THEN RAISE; END IF;
    IF _code IN ('OUTSIDE_OFFICE','POOR_ACCURACY') THEN
      SELECT o.id, public.distance_meters(_lat,_lon,o.latitude,o.longitude) INTO _office,_dist
      FROM public.employee_locations el JOIN public.office_locations o ON o.id=el.location_id
      WHERE el.user_id=_uid AND o.active AND o.latitude IS NOT NULL AND o.longitude IS NOT NULL
        AND (_code='OUTSIDE_OFFICE' OR public.distance_meters(_lat,_lon,o.latitude,o.longitude) <= o.radius_meters + least(greatest(coalesce(_accuracy,0),0),30))
      ORDER BY public.distance_meters(_lat,_lon,o.latitude,o.longitude), o.id LIMIT 1;
    END IF;
  END;
  SELECT name,radius_meters INTO _name,_radius FROM public.office_locations WHERE id=_office;
  RETURN jsonb_build_object('code',_code,'office',_name,'distance',_dist,'accuracy',_accuracy,'radius',_radius,'max_accuracy',150);
END; $$;
REVOKE ALL ON FUNCTION public.attendance_location_status(double precision,double precision,double precision) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.attendance_location_status(double precision,double precision,double precision) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.check_in(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS public.attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _uid uuid:=auth.uid(); _office_id uuid; _dist double precision;
  _tz text:=coalesce((SELECT timezone FROM public.organization_settings LIMIT 1),'Asia/Kolkata');
  _today date:=(now() AT TIME ZONE _tz)::date; _row public.attendance;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('attendance:' || _uid::text,0));
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=_uid AND status='active') THEN RAISE EXCEPTION 'INACTIVE_EMPLOYEE'; END IF;
  SELECT office_id,dist INTO _office_id,_dist FROM public.authorized_office_for(_uid,_lat,_lon,_accuracy);
  PERFORM public.auto_close_open_attendance(_uid);
  IF EXISTS (SELECT 1 FROM public.attendance WHERE employee_id=_uid AND status='checked_in') THEN RAISE EXCEPTION 'ALREADY_CHECKED_IN'; END IF;
  INSERT INTO public.attendance(employee_id,attendance_date,check_in_time,check_in_latitude,check_in_longitude,check_in_accuracy,status,office_location_id)
  VALUES(_uid,_today,now(),_lat,_lon,_accuracy,'checked_in',_office_id) RETURNING * INTO _row;
  INSERT INTO public.audit_logs(actor_id,action,entity,entity_id,details) VALUES(_uid,'ATTENDANCE_CHECK_IN','attendance',_row.id,jsonb_build_object('distance_m',round(_dist::numeric,1),'location_id',_office_id,'accuracy_m',_accuracy));
  RETURN _row;
END; $$;
CREATE OR REPLACE FUNCTION public.check_out(_lat double precision, _lon double precision, _accuracy double precision)
RETURNS public.attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _uid uuid:=auth.uid(); _office_id uuid; _dist double precision;
  _tz text:=coalesce((SELECT timezone FROM public.organization_settings LIMIT 1),'Asia/Kolkata');
  _today date:=(now() AT TIME ZONE _tz)::date; _row public.attendance;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('attendance:' || _uid::text,0));
  SELECT office_id,dist INTO _office_id,_dist FROM public.authorized_office_for(_uid,_lat,_lon,_accuracy);
  PERFORM public.auto_close_open_attendance(_uid);
  SELECT * INTO _row FROM public.attendance WHERE employee_id=_uid AND status='checked_in' AND attendance_date=_today ORDER BY check_in_time DESC LIMIT 1 FOR UPDATE;
  IF _row.id IS NULL THEN RAISE EXCEPTION 'NOT_CHECKED_IN'; END IF;
  UPDATE public.attendance SET check_out_time=now(),check_out_latitude=_lat,check_out_longitude=_lon,check_out_accuracy=_accuracy,status='checked_out'
  WHERE id=_row.id AND status='checked_in' RETURNING * INTO _row;
  IF _row.id IS NULL THEN RAISE EXCEPTION 'NOT_CHECKED_IN'; END IF;
  INSERT INTO public.audit_logs(actor_id,action,entity,entity_id,details) VALUES(_uid,'ATTENDANCE_CHECK_OUT','attendance',_row.id,jsonb_build_object('distance_m',round(_dist::numeric,1),'location_id',_office_id,'accuracy_m',_accuracy,'attendance_date',_row.attendance_date));
  RETURN _row;
END; $$;

CREATE OR REPLACE FUNCTION public.attendance_context()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _tz text; _gps boolean; _validation jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'NOT_AUTHENTICATED'; END IF;
  SELECT coalesce(timezone,'Asia/Kolkata'),coalesce(require_gps,true) INTO _tz,_gps FROM public.organization_settings LIMIT 1;
  _tz := coalesce(_tz,'Asia/Kolkata'); _gps := coalesce(_gps,true);
  _validation := public.attendance_location_status(NULL,NULL,NULL);
  RETURN jsonb_build_object('timezone',_tz,'today',(now() AT TIME ZONE _tz)::date,'gpsRequired',_gps,'maxAccuracy',(_validation->>'max_accuracy')::integer);
END; $$;
REVOKE ALL ON FUNCTION public.attendance_context() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.attendance_context() TO authenticated, service_role;

REVOKE INSERT, UPDATE, DELETE ON public.attendance FROM authenticated, anon;
DROP POLICY IF EXISTS "admin correct attendance" ON public.attendance;
CREATE POLICY "admins read all attendance" ON public.attendance FOR SELECT TO authenticated USING (public.is_admin(auth.uid()));
CREATE POLICY "manual attendance audit only through secured action" ON public.audit_logs AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (action NOT IN ('ATTENDANCE_ADMIN_CREATED','ATTENDANCE_ADMIN_UPDATED'));

-- Only maintenance inside the secured correction can bypass incremental metric updates.
DO $$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef('public.compute_attendance_metrics()'::regprocedure) INTO d;
  IF position(E'begin\n  select * into s' IN d)=0 THEN RAISE EXCEPTION 'Unexpected attendance metrics definition'; END IF;
  EXECUTE replace(d,E'begin\n  select * into s',E'begin\n  if current_setting(''wifs.attendance_recalculating'',true) = ''on'' then return new; end if;\n  select * into s');
  SELECT pg_get_functiondef('public.sync_attendance_day()'::regprocedure) INTO d;
  IF position('if pg_trigger_depth() > 1' IN d)=0 THEN RAISE EXCEPTION 'Unexpected day sync definition'; END IF;
  EXECUTE replace(d,'if pg_trigger_depth() > 1','if current_setting(''wifs.attendance_recalculating'',true) = ''on'' or pg_trigger_depth() > 1');
END $$;

CREATE OR REPLACE FUNCTION public.recalculate_attendance_day(_employee uuid,_date date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE s public.organization_settings; r public.attendance; _first uuid; _total integer; _cumulative integer:=0; _ot integer:=0; _worked integer; _eligible integer; _day text; _late integer; _early integer; _previous_setting text;
BEGIN
  SELECT * INTO s FROM public.organization_settings LIMIT 1;
  IF s.id IS NULL THEN RAISE EXCEPTION 'Organization attendance settings are missing.'; END IF;
  SELECT id INTO _first FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date ORDER BY check_in_time,id LIMIT 1;
  SELECT coalesce(sum(greatest(0,floor(extract(epoch FROM (check_out_time-check_in_time))/60))),0)::integer INTO _total FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date AND check_out_time IS NOT NULL;
  _day := CASE WHEN _total >= s.full_day_hours*60 THEN 'full_day' WHEN _total >= s.half_day_hours*60 THEN 'half_day' ELSE 'short' END;
  _previous_setting:=coalesce(current_setting('wifs.attendance_recalculating',true),'');
  PERFORM set_config('wifs.attendance_recalculating','on',true);
  FOR r IN SELECT * FROM public.attendance WHERE employee_id=_employee AND attendance_date=_date ORDER BY check_in_time,id LOOP
    _worked:=CASE WHEN r.check_out_time IS NULL THEN NULL ELSE greatest(0,floor(extract(epoch FROM (r.check_out_time-r.check_in_time))/60))::integer END;
    _late:=greatest(0,floor(extract(epoch FROM ((r.check_in_time AT TIME ZONE s.timezone)-(_date+s.office_start)))/60))::integer;
    _early:=CASE WHEN r.check_out_time IS NULL THEN 0 ELSE greatest(0,floor(extract(epoch FROM ((_date+s.office_end)-(r.check_out_time AT TIME ZONE s.timezone)))/60))::integer END;
    _cumulative:=_cumulative+coalesce(_worked,0);
    _eligible:=greatest(0,_cumulative-(s.full_day_hours*60)::integer);
    UPDATE public.attendance SET worked_minutes=_worked,
      late_minutes=CASE WHEN r.id=_first AND s.auto_mark_late AND _late>s.grace_minutes THEN _late ELSE 0 END,
      early_departure_minutes=CASE WHEN NOT r.auto_checked_out AND s.auto_mark_early_departure AND _early>s.early_departure_grace_minutes THEN _early ELSE 0 END,
      overtime_minutes=CASE WHEN r.check_out_time IS NOT NULL AND NOT r.auto_checked_out AND s.overtime_enabled AND _eligible>=s.overtime_after_minutes THEN greatest(0,_eligible-_ot) ELSE 0 END,
      day_status=CASE WHEN r.check_out_time IS NULL THEN NULL ELSE _day END WHERE id=r.id;
    SELECT _ot+coalesce(overtime_minutes,0) INTO _ot FROM public.attendance WHERE id=r.id;
  END LOOP;
  PERFORM set_config('wifs.attendance_recalculating',_previous_setting,true);
END; $$;
REVOKE ALL ON FUNCTION public.recalculate_attendance_day(uuid,date) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.recalculate_attendance_day(uuid,date) TO service_role;

CREATE OR REPLACE FUNCTION public.admin_save_attendance(_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _actor uuid:=auth.uid(); _employee uuid; _date date; _checkout_date date; _in_time time; _out_time time; _in timestamptz; _out timestamptz; _tz text; _reason text; _id uuid; _count integer; _before public.attendance; _after public.attendance; _expected timestamptz; _month date; p public.payroll_records; b jsonb; _review jsonb:='[]'::jsonb;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'Only Admin and Super Admin can manage attendance.'; END IF;
  _employee:=(_payload->>'employee_id')::uuid; _date:=(_payload->>'attendance_date')::date;
  _id:=nullif(_payload->>'record_id','')::uuid; _expected:=nullif(_payload->>'expected_updated_at','')::timestamptz;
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
  ELSE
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
      UPDATE public.payroll_records SET gross_salary=coalesce((b->>'gross_salary')::numeric,0),total_deductions=coalesce((b->>'total_deductions')::numeric,0),net_salary=coalesce((b->>'net_salary')::numeric,0),breakdown=b,generated_at=now() WHERE id=p.id;
    ELSE
      UPDATE public.payroll_records SET breakdown=breakdown||jsonb_build_object('attendance_review_required',true,'attendance_corrected_at',now()) WHERE id=p.id;
      _review:=_review||jsonb_build_array(p.month);
    END IF;
  END LOOP;
  INSERT INTO public.audit_logs(actor_id,action,entity,entity_id,details)
  VALUES(_actor,CASE WHEN _before.id IS NULL THEN 'ATTENDANCE_ADMIN_CREATED' ELSE 'ATTENDANCE_ADMIN_UPDATED' END,'attendance',_after.id,
    jsonb_build_object('employee_id',_employee,'reason',_reason,'before',CASE WHEN _before.id IS NULL THEN NULL ELSE to_jsonb(_before) END,'after',to_jsonb(_after),'payroll_review_months',_review));
  RETURN jsonb_build_object('record',to_jsonb(_after),'payroll_review_months',_review);
END; $$;
REVOKE ALL ON FUNCTION public.admin_save_attendance(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_save_attendance(jsonb) TO authenticated,service_role;

DO $$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef('public.admin_save_attendance(jsonb)'::regprocedure) INTO d;
  IF position('gross_salary=coalesce((b->>''gross_salary'')::numeric,0)' IN d)=0 THEN RAISE EXCEPTION 'Unexpected correction payroll calculation'; END IF;
  EXECUTE replace(d,'gross_salary=coalesce((b->>''gross_salary'')::numeric,0)','gross_salary=coalesce((b->>''prorated_base'')::numeric,0)');
END $$;

-- ===== Meetings: online / offline =====
ALTER TABLE public.meetings ADD COLUMN meeting_type text NOT NULL DEFAULT 'online';
ALTER TABLE public.meetings ADD COLUMN meeting_location text;
ALTER TABLE public.meetings ALTER COLUMN meeting_link SET DEFAULT '';
ALTER TABLE public.meetings ADD CONSTRAINT meetings_type_check CHECK (meeting_type IN ('online','offline'));

CREATE OR REPLACE FUNCTION public.validate_meeting()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
BEGIN
  IF length(trim(NEW.title)) = 0 OR length(NEW.title) > 200 THEN
    RAISE EXCEPTION 'Meeting title is required and must be at most 200 characters.';
  END IF;
  IF NEW.description IS NOT NULL AND length(NEW.description) > 5000 THEN
    RAISE EXCEPTION 'Meeting description must be at most 5000 characters.';
  END IF;
  IF NEW.meeting_type = 'offline' THEN
    NEW.meeting_location := NULLIF(trim(coalesce(NEW.meeting_location, '')), '');
    IF NEW.meeting_location IS NULL OR length(NEW.meeting_location) > 500 THEN
      RAISE EXCEPTION 'Meeting location is required for offline meetings (at most 500 characters).';
    END IF;
    NEW.meeting_link := '';
  ELSE
    IF NEW.meeting_link !~ '^https?://[^[:space:]]+$' OR length(NEW.meeting_link) > 2048 THEN
      RAISE EXCEPTION 'Meeting link must be a valid http or https URL.';
    END IF;
    NEW.meeting_location := NULL;
  END IF;
  IF NEW.end_time <= NEW.start_time THEN
    RAISE EXCEPTION 'Meeting end time must be later than start time.';
  END IF;
  IF NEW.status = 'scheduled'
     AND (NEW.meeting_date + NEW.start_time) AT TIME ZONE 'Asia/Kolkata' <= now()
     AND (TG_OP = 'INSERT' OR NEW.meeting_date IS DISTINCT FROM OLD.meeting_date OR NEW.start_time IS DISTINCT FROM OLD.start_time OR OLD.status <> 'scheduled') THEN
    RAISE EXCEPTION 'Meetings cannot be scheduled in the past (IST).';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_meeting(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_type text := coalesce(NULLIF(_payload->>'meeting_type', ''), 'online');
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_location text := NULLIF(trim(coalesce(_payload->>'meeting_location', '')), '');
  v_participants uuid[] := '{}'::uuid[];
  v_employee uuid;
  v_count integer;
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  IF NOT public.has_permission(v_actor, 'meetings', 'create') THEN
    RAISE EXCEPTION 'You do not have permission to schedule meetings.';
  END IF;
  IF v_type NOT IN ('online','offline') THEN RAISE EXCEPTION 'Choose Online or Offline as the meeting type.'; END IF;
  IF v_type = 'offline' THEN v_link := ''; ELSE v_location := NULL; END IF;

  SELECT coalesce(array_agg(DISTINCT x.value::uuid), '{}'::uuid[]) INTO v_participants
  FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb)) AS x(value);
  IF coalesce(array_length(v_participants, 1), 0) = 0 THEN RAISE EXCEPTION 'Select at least one participant.'; END IF;
  SELECT count(*) INTO v_count FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN RAISE EXCEPTION 'Every participant must be an active user.'; END IF;

  v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' || to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST'
    || CASE WHEN v_type = 'offline' THEN ' at ' || v_location ELSE ' (online)' END;

  INSERT INTO public.meetings
    (title, description, meeting_date, start_time, end_time, meeting_type, meeting_link, meeting_location, created_by, status)
  VALUES
    (v_title, v_description, v_date, v_start, v_end, v_type, v_link, v_location, v_actor, 'scheduled')
  RETURNING id INTO v_id;

  INSERT INTO public.meeting_participants (meeting_id, employee_id)
  SELECT v_id, x FROM unnest(v_participants) AS x;

  FOR v_employee IN SELECT x FROM unnest(v_participants) AS x WHERE x <> v_actor LOOP
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    VALUES (v_employee, 'Meeting invitation: ' || v_title, 'You are invited on ' || v_schedule || '.',
      '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':invited:' || v_employee)
    ON CONFLICT DO NOTHING;
  END LOOP;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_meeting(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid := (_payload->>'id')::uuid;
  v_old public.meetings%ROWTYPE;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_type text := coalesce(NULLIF(_payload->>'meeting_type', ''), 'online');
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_location text := NULLIF(trim(coalesce(_payload->>'meeting_location', '')), '');
  v_participants uuid[] := '{}'::uuid[];
  v_old_participants uuid[] := '{}'::uuid[];
  v_added uuid[] := '{}'::uuid[];
  v_removed uuid[] := '{}'::uuid[];
  v_retained uuid[] := '{}'::uuid[];
  v_count integer;
  v_event uuid := gen_random_uuid();
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  SELECT * INTO v_old FROM public.meetings WHERE id = v_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found.'; END IF;
  IF NOT public.can_manage_meeting(v_id, v_actor) THEN
    RAISE EXCEPTION 'Only the meeting creator or an administrator can edit this meeting.';
  END IF;
  IF v_old.status = 'cancelled' THEN RAISE EXCEPTION 'A cancelled meeting cannot be edited.'; END IF;
  IF v_type NOT IN ('online','offline') THEN RAISE EXCEPTION 'Choose Online or Offline as the meeting type.'; END IF;
  IF v_type = 'offline' THEN v_link := ''; ELSE v_location := NULL; END IF;

  SELECT coalesce(array_agg(DISTINCT x.value::uuid), '{}'::uuid[]) INTO v_participants
  FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb)) AS x(value);
  IF coalesce(array_length(v_participants, 1), 0) = 0 THEN RAISE EXCEPTION 'Select at least one participant.'; END IF;
  SELECT count(*) INTO v_count FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN RAISE EXCEPTION 'Every participant must be an active user.'; END IF;

  SELECT coalesce(array_agg(mp.employee_id), '{}'::uuid[]) INTO v_old_participants
  FROM public.meeting_participants mp WHERE mp.meeting_id = v_id;
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_added FROM unnest(v_participants) AS x WHERE NOT x = ANY(v_old_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_removed FROM unnest(v_old_participants) AS x WHERE NOT x = ANY(v_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_retained FROM unnest(v_participants) AS x WHERE x = ANY(v_old_participants);

  v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' || to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST'
    || CASE WHEN v_type = 'offline' THEN ' at ' || v_location ELSE ' (online)' END;

  UPDATE public.meetings SET
    title = v_title, description = v_description, meeting_date = v_date,
    start_time = v_start, end_time = v_end, meeting_type = v_type, meeting_link = v_link,
    meeting_location = v_location, status = 'scheduled'
  WHERE id = v_id;
  DELETE FROM public.meeting_participants WHERE meeting_id = v_id AND employee_id = ANY(v_removed);
  INSERT INTO public.meeting_participants (meeting_id, employee_id) SELECT v_id, x FROM unnest(v_added) AS x;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x, 'Removed from meeting: ' || v_old.title,
    'You are no longer a participant in the meeting scheduled for ' || to_char(v_old.meeting_date, 'DD Mon YYYY') || '.',
    '/meetings', 'meeting:' || v_id || ':' || v_event || ':removed:' || x
  FROM unnest(v_removed) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x, 'Meeting invitation: ' || v_title, 'You are invited on ' || v_schedule || '.',
    '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':' || v_event || ':invited:' || x
  FROM unnest(v_added) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;

  IF v_old.title IS DISTINCT FROM v_title OR v_old.description IS DISTINCT FROM v_description
     OR v_old.meeting_date IS DISTINCT FROM v_date OR v_old.start_time IS DISTINCT FROM v_start
     OR v_old.end_time IS DISTINCT FROM v_end OR v_old.meeting_type IS DISTINCT FROM v_type
     OR v_old.meeting_link IS DISTINCT FROM v_link OR v_old.meeting_location IS DISTINCT FROM v_location THEN
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    SELECT x, 'Meeting updated: ' || v_title,
      'Current schedule: ' || v_schedule || '. Open the meeting for the latest agenda and details.',
      '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':' || v_event || ':updated:' || x
    FROM unnest(v_retained) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;
  END IF;
  RETURN v_id;
END;
$function$;

-- ===== Role directory for user pickers =====
CREATE OR REPLACE FUNCTION public.user_role_directory()
 RETURNS TABLE(id uuid, role public.app_role)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT p.id,
    (SELECT ur.role FROM public.user_roles ur WHERE ur.user_id = p.id
     ORDER BY array_position(ARRAY['super_admin','admin','hr','manager','ado','agent','employee']::public.app_role[], ur.role)
     LIMIT 1)
  FROM public.profiles p
  WHERE auth.uid() IS NOT NULL AND p.deleted_at IS NULL;
$function$;
REVOKE EXECUTE ON FUNCTION public.user_role_directory() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.user_role_directory() TO authenticated, service_role;

-- ===== Lead assignees =====
CREATE TABLE public.lead_assignees (
  lead_id uuid NOT NULL REFERENCES public.leads(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  assigned_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (lead_id, user_id)
);
CREATE INDEX lead_assignees_user_idx ON public.lead_assignees(user_id);
CREATE INDEX lead_assignees_assigned_by_idx ON public.lead_assignees(assigned_by);
GRANT SELECT ON public.lead_assignees TO authenticated;
GRANT ALL ON public.lead_assignees TO service_role;
ALTER TABLE public.lead_assignees ENABLE ROW LEVEL SECURITY;

INSERT INTO public.lead_assignees (lead_id, user_id, assigned_by, created_at)
SELECT l.id, l.owner_id, l.assigned_by, coalesce(l.assigned_at, l.created_at) FROM public.leads l
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.wifs_lead_visible(_viewer uuid, _lead uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL AND (
    public.is_admin(_viewer)
    OR EXISTS (
      SELECT 1 FROM (
        SELECT l.owner_id AS uid FROM public.leads l WHERE l.id = _lead
        UNION
        SELECT a.user_id FROM public.lead_assignees a WHERE a.lead_id = _lead
      ) x
      WHERE x.uid = _viewer OR public.is_in_hierarchy(_viewer, x.uid)
    )
  );
$function$;

CREATE OR REPLACE FUNCTION public.wifs_customer_visible(_viewer uuid, _customer uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL AND (
    public.is_admin(_viewer)
    OR EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer
      AND (c.created_by = _viewer OR (c.created_by IS NOT NULL AND public.is_in_hierarchy(_viewer, c.created_by))))
    OR EXISTS (SELECT 1 FROM public.leads l WHERE l.customer_id = _customer AND public.wifs_lead_visible(_viewer, l.id))
  );
$function$;
REVOKE EXECUTE ON FUNCTION public.wifs_lead_visible(uuid, uuid) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_customer_visible(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_lead_visible(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_customer_visible(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.can_access_lead(_viewer uuid, _lead uuid, _action text DEFAULT 'view'::text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL
    AND public.has_permission(_viewer, 'business_activity', _action)
    AND EXISTS (SELECT 1 FROM public.leads l WHERE l.id = _lead)
    AND public.wifs_lead_visible(_viewer, _lead);
$function$;

CREATE OR REPLACE FUNCTION public.can_access_customer(_viewer uuid, _customer uuid, _action text DEFAULT 'view'::text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL
    AND public.has_permission(_viewer, 'business_activity', _action)
    AND EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer)
    AND public.wifs_customer_visible(_viewer, _customer);
$function$;

DROP POLICY IF EXISTS leads_scoped_read ON public.leads;
CREATE POLICY leads_scoped_read ON public.leads FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'business_activity', 'view') AND public.wifs_lead_visible(auth.uid(), id));
DROP POLICY IF EXISTS customers_scoped_read ON public.customers;
CREATE POLICY customers_scoped_read ON public.customers FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'business_activity', 'view') AND public.wifs_customer_visible(auth.uid(), id));
CREATE POLICY lead_assignees_scoped_read ON public.lead_assignees FOR SELECT TO authenticated
  USING (public.can_access_lead(auth.uid(), lead_id, 'view'));

-- Primary owner is always an assignee; a reassignment transfers responsibility from the old owner.
CREATE OR REPLACE FUNCTION public.sync_lead_primary_assignee()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.owner_id IS NOT DISTINCT FROM OLD.owner_id THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' THEN
    DELETE FROM public.lead_assignees WHERE lead_id = NEW.id AND user_id = OLD.owner_id;
  END IF;
  INSERT INTO public.lead_assignees (lead_id, user_id, assigned_by) VALUES (NEW.id, NEW.owner_id, auth.uid())
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END; $function$;
CREATE TRIGGER leads_sync_primary_assignee AFTER INSERT OR UPDATE OF owner_id ON public.leads
  FOR EACH ROW EXECUTE FUNCTION public.sync_lead_primary_assignee();

ALTER TABLE public.lead_history DROP CONSTRAINT lead_history_event_check;
ALTER TABLE public.lead_history ADD CONSTRAINT lead_history_event_check CHECK (event = ANY (ARRAY['CREATED','REASSIGNED','RESCHEDULED','FOLLOW_UP_RECORDED','STATUS_CHANGED','UPDATED','ASSIGNEE_ADDED','ASSIGNEE_REMOVED']::text[]));

CREATE OR REPLACE FUNCTION public.log_lead_assignee_history()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE _owner uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT owner_id INTO _owner FROM public.leads WHERE id = NEW.lead_id;
    IF _owner IS NOT NULL AND _owner <> NEW.user_id THEN
      INSERT INTO public.lead_history(lead_id, actor_id, event, to_owner_id) VALUES (NEW.lead_id, auth.uid(), 'ASSIGNEE_ADDED', NEW.user_id);
    END IF;
    RETURN NEW;
  END IF;
  SELECT owner_id INTO _owner FROM public.leads WHERE id = OLD.lead_id;
  IF FOUND AND _owner <> OLD.user_id AND NOT EXISTS (
    SELECT 1 FROM public.lead_history h WHERE h.lead_id = OLD.lead_id AND h.event = 'REASSIGNED' AND h.from_owner_id = OLD.user_id AND h.created_at = now()) THEN
    INSERT INTO public.lead_history(lead_id, actor_id, event, from_owner_id) VALUES (OLD.lead_id, auth.uid(), 'ASSIGNEE_REMOVED', OLD.user_id);
  END IF;
  RETURN OLD;
END; $function$;
CREATE TRIGGER lead_assignees_log_history AFTER INSERT OR DELETE ON public.lead_assignees
  FOR EACH ROW EXECUTE FUNCTION public.log_lead_assignee_history();

-- Set the full list of assigned users for a lead (add/remove), atomically.
CREATE OR REPLACE FUNCTION public.wifs_set_lead_assignees(_lead uuid, _users uuid[])
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  _uid uuid := auth.uid(); _row public.leads; _old uuid[]; _new uuid[]; _added uuid[]; _removed uuid[];
  _u uuid; _is_new boolean; _first uuid; _customer text;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}'::uuid[]) INTO _new FROM unnest(coalesce(_users, '{}'::uuid[])) x WHERE x IS NOT NULL;
  IF cardinality(_new) = 0 THEN RAISE EXCEPTION 'ASSIGNEE_REQUIRED'; END IF;
  IF cardinality(_new) > 50 THEN RAISE EXCEPTION 'TOO_MANY_ASSIGNEES'; END IF;
  SELECT * INTO _row FROM public.leads WHERE id = _lead FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT coalesce(array_agg(user_id), '{}'::uuid[]) INTO _old FROM public.lead_assignees WHERE lead_id = _lead;
  -- A lead created in this same transaction by the caller (wifs_create_lead).
  _is_new := _row.created_by = _uid AND _row.created_at = now() AND _old <@ ARRAY[_row.owner_id];
  IF NOT _is_new AND NOT (public.can_access_lead(_uid, _lead, 'edit') AND public.can_access_lead(_uid, _lead, 'approve')) THEN
    RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED';
  END IF;
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO _added FROM unnest(_new) x WHERE NOT x = ANY(_old);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO _removed FROM unnest(_old) x WHERE NOT x = ANY(_new);
  FOREACH _u IN ARRAY _added LOOP
    IF NOT public.wifs_can_own_lead(_uid, _u) THEN RAISE EXCEPTION 'INVALID_LEAD_OWNER'; END IF;
    IF _u <> _uid AND NOT public.has_permission(_uid, 'business_activity', 'approve') THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  END LOOP;

  IF NOT _row.owner_id = ANY(_new) THEN
    SELECT t.x INTO _first FROM unnest(_users) WITH ORDINALITY t(x, o) WHERE t.x = ANY(_new) ORDER BY t.o LIMIT 1;
    PERFORM set_config('wifs.lead_event', 'REASSIGN', true);
    UPDATE public.leads SET owner_id = _first WHERE id = _lead;
    PERFORM set_config('wifs.lead_event', '', true);
  ELSE
    _first := _row.owner_id;
  END IF;

  DELETE FROM public.lead_assignees WHERE lead_id = _lead AND user_id = ANY(_removed) AND user_id <> _first;
  INSERT INTO public.lead_assignees (lead_id, user_id, assigned_by)
  SELECT _lead, x, _uid FROM unnest(_added) x ON CONFLICT DO NOTHING;

  SELECT c.full_name INTO _customer FROM public.customers c WHERE c.id = _row.customer_id;
  INSERT INTO public.notifications(user_id, title, body, link)
  SELECT x, 'Lead assigned to you: ' || _row.lead_code,
    concat_ws(' · ', 'Customer: ' || coalesce(_customer, 'Unavailable'),
      'Product: ' || initcap(replace(lower(_row.product_interest), '_', ' ')),
      'Next action: ' || coalesce(_row.next_action, 'Not set'),
      'Next follow-up: ' || coalesce(to_char(_row.next_follow_up, 'DD Mon YYYY'), 'Not scheduled')),
    '/leads/' || _lead
  FROM unnest(_added) x WHERE x <> _uid AND x <> _first AND NOT _is_new OR (x <> _uid AND x <> _first AND _is_new);

  RETURN jsonb_build_object('lead_id', _lead, 'owner_id', _first, 'added', to_jsonb(_added), 'removed', to_jsonb(_removed));
END; $function$;
REVOKE EXECUTE ON FUNCTION public.wifs_set_lead_assignees(uuid, uuid[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_set_lead_assignees(uuid, uuid[]) TO authenticated, service_role;

-- Create lead without RETURNING (the creator may not be an assignee), then apply assignees.
CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
DECLARE _customer uuid := nullif(_payload->>'customer_id','')::uuid; _lead uuid := gen_random_uuid(); _assignees uuid[];
BEGIN
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF _customer IS NOT NULL AND _payload->'customer' IS NOT NULL AND _payload->'customer'<>'null'::jsonb THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 IF _customer IS NULL THEN IF _payload->'customer' IS NULL OR _payload->'customer'='null'::jsonb THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
 IF nullif(_payload->'customer'->>'id','') IS NOT NULL THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 _customer := public.wifs_save_customer(_payload->'customer'); END IF;
 INSERT INTO public.leads(id,customer_id,product_interest,status,owner_id,referral_id,lead_source,next_follow_up,next_action,notes,created_by)
 VALUES(_lead,_customer,_payload->>'product_interest',coalesce(_payload->>'status','NEW'),(_payload->>'owner_id')::uuid,nullif(_payload->>'referral_id','')::uuid,nullif(_payload->>'lead_source',''),nullif(_payload->>'next_follow_up','')::date,nullif(trim(coalesce(_payload->>'next_action','')),''),nullif(_payload->>'notes',''),auth.uid());
 SELECT coalesce(array_agg(x.value::uuid), '{}'::uuid[]) INTO _assignees FROM jsonb_array_elements_text(coalesce(_payload->'assignee_ids','[]'::jsonb)) x(value);
 IF cardinality(_assignees) > 0 THEN
   PERFORM public.wifs_set_lead_assignees(_lead, array_prepend((_payload->>'owner_id')::uuid, _assignees));
 END IF;
 RETURN _lead;
END; $function$;

-- Reminders go to every assigned user.
CREATE OR REPLACE FUNCTION public.send_lead_follow_up_reminders()
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE _today date := public.wifs_business_today(); _n int;
BEGIN
  INSERT INTO public.notifications(user_id, title, body, link, expires_at, reminder_key)
  SELECT a.user_id,
    CASE WHEN l.next_follow_up < _today THEN 'Lead follow-up overdue: ' ELSE 'Lead follow-up due today: ' END || l.lead_code,
    concat_ws(' · ', 'Customer: ' || coalesce(c.full_name, 'Unavailable'), 'Next action: ' || coalesce(l.next_action, 'Not set'), 'Follow-up date: ' || to_char(l.next_follow_up, 'DD Mon YYYY')),
    '/leads/' || l.id, now() + interval '24 hours',
    'lead_follow_up:' || l.id || ':' || l.next_follow_up || ':' || a.user_id
  FROM public.leads l
  JOIN (SELECT lead_id, user_id FROM public.lead_assignees UNION SELECT id, owner_id FROM public.leads) a ON a.lead_id = l.id
  LEFT JOIN public.customers c ON c.id = l.customer_id
  JOIN public.profiles p ON p.id = a.user_id AND p.status = 'active' AND p.deleted_at IS NULL
  WHERE l.next_follow_up <= _today AND l.status NOT IN ('CONVERTED','LOST')
  ON CONFLICT (reminder_key) WHERE reminder_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS _n = ROW_COUNT;
  RETURN _n;
END; $function$;

CREATE OR REPLACE FUNCTION public.validate_meeting()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
BEGIN
  IF length(trim(NEW.title)) = 0 OR length(NEW.title) > 200 THEN
    RAISE EXCEPTION 'Meeting title is required and must be at most 200 characters.';
  END IF;
  IF NEW.description IS NOT NULL AND length(NEW.description) > 5000 THEN
    RAISE EXCEPTION 'Meeting description must be at most 5000 characters.';
  END IF;
  IF NEW.meeting_type = 'offline' THEN
    NEW.meeting_location := NULLIF(trim(coalesce(NEW.meeting_location, '')), '');
    IF NEW.meeting_location IS NULL OR length(NEW.meeting_location) > 500 THEN
      RAISE EXCEPTION 'Meeting location is required for offline meetings (at most 500 characters).';
    END IF;
    NEW.meeting_link := '';
  ELSE
    IF NEW.meeting_link !~ '^https?://[^[:space:]]+$' OR length(NEW.meeting_link) > 2048 THEN
      RAISE EXCEPTION 'Meeting link must be a valid http or https URL.';
    END IF;
    NEW.meeting_location := NULL;
  END IF;
  IF NEW.end_time <= NEW.start_time THEN
    RAISE EXCEPTION 'Meeting end time must be later than start time.';
  END IF;
  IF NEW.status = 'scheduled'
     AND (NEW.meeting_date + NEW.start_time) AT TIME ZONE 'Asia/Kolkata' <= now() THEN
    RAISE EXCEPTION 'Meetings cannot be scheduled in the past (IST).';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_mobile_duplicate_state(_mobile text, _alternate text, _exclude uuid)
 RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH m AS (
    SELECT c.id FROM public.customers c
    WHERE (_exclude IS NULL OR c.id <> _exclude)
      AND (c.primary_mobile_normalized IN (_mobile, nullif(_alternate,''))
        OR nullif(regexp_replace(coalesce(c.alternate_mobile,''),'[^0-9]','','g'),'') IN (_mobile, nullif(_alternate,'')))
  )
  SELECT CASE
    WHEN auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM m) THEN 'none'
    WHEN EXISTS (SELECT 1 FROM m WHERE NOT public.wifs_customer_visible(auth.uid(), m.id)) THEN 'restricted'
    ELSE 'visible' END;
$function$;
REVOKE EXECUTE ON FUNCTION public.wifs_mobile_duplicate_state(text, text, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_mobile_duplicate_state(text, text, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wifs_save_customer(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
DECLARE _id uuid:=nullif(_payload->>'id','')::uuid; _mobile text:=regexp_replace(coalesce(_payload->>'primary_mobile',''),'[^0-9]','','g'); _alternate text:=regexp_replace(coalesce(_payload->>'alternate_mobile',''),'[^0-9]','','g'); _action text; _number text; _dup text; _changed boolean := true; _old public.customers;
BEGIN
 _action:=CASE WHEN _id IS NULL THEN 'create' ELSE 'edit' END;
 IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(),'business_activity','view') OR NOT public.has_permission(auth.uid(),'business_activity',_action) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF length(trim(coalesce(_payload->>'full_name','')))=0 OR length(_mobile) NOT BETWEEN 6 AND 20 OR (_alternate<>'' AND length(_alternate) NOT BETWEEN 6 AND 20) THEN RAISE EXCEPTION 'INVALID_CUSTOMER'; END IF;
 FOR _number IN SELECT DISTINCT n FROM unnest(ARRAY[_mobile,_alternate]) n WHERE n<>'' ORDER BY n LOOP PERFORM pg_advisory_xact_lock(hashtextextended(_number,0)); END LOOP;
 IF _id IS NOT NULL THEN
   SELECT * INTO _old FROM public.customers WHERE id=_id;
   IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
   _changed := coalesce(_old.primary_mobile_normalized, regexp_replace(_old.primary_mobile,'[^0-9]','','g')) IS DISTINCT FROM _mobile
     OR regexp_replace(coalesce(_old.alternate_mobile,''),'[^0-9]','','g') IS DISTINCT FROM _alternate;
 END IF;
 IF _changed THEN
   _dup := public.wifs_mobile_duplicate_state(_mobile, _alternate, _id);
   IF _dup = 'restricted' THEN RAISE EXCEPTION 'DUPLICATE_MOBILE_RESTRICTED'; END IF;
   IF _dup = 'visible' AND NOT coalesce((_payload->>'allow_duplicate')::boolean,false) THEN RAISE EXCEPTION 'DUPLICATE_MOBILE'; END IF;
 END IF;
 IF _id IS NULL THEN INSERT INTO public.customers(full_name,primary_mobile,alternate_mobile,email,city,created_by) VALUES(trim(_payload->>'full_name'),trim(_payload->>'primary_mobile'),nullif(trim(_payload->>'alternate_mobile'),''),nullif(trim(_payload->>'email'),''),nullif(trim(_payload->>'city'),''),auth.uid()) RETURNING id INTO _id;
 ELSE UPDATE public.customers SET full_name=trim(_payload->>'full_name'),primary_mobile=trim(_payload->>'primary_mobile'),alternate_mobile=nullif(trim(_payload->>'alternate_mobile'),''),email=nullif(trim(_payload->>'email'),''),city=nullif(trim(_payload->>'city'),'') WHERE id=_id; IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF; END IF;
 RETURN _id;
END; $function$;

ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY['dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs','documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links','tutorials','meetings']::text[]));

INSERT INTO public.role_permissions(role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT role_id, m.module, can_view, can_create, can_edit, can_delete, CASE WHEN m.module = 'leads' THEN can_approve ELSE false END
FROM public.role_permissions rp CROSS JOIN (VALUES ('customers'), ('leads')) m(module)
WHERE rp.module = 'business_activity'
ON CONFLICT DO NOTHING;

DO $$
DECLARE f record; def text; target text;
BEGIN
  FOR f IN SELECT p.oid, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'public' AND p.prokind = 'f' AND p.prosrc LIKE '%business_activity%' LOOP
    target := CASE WHEN f.proname IN ('can_access_customer', 'wifs_save_customer') THEN 'customers' ELSE 'leads' END;
    def := replace(pg_get_functiondef(f.oid), '''business_activity''', '''' || target || '''');
    EXECUTE def;
  END LOOP;
END $$;

DO $$
DECLARE p record; target text; q text; c text; stmt text;
BEGIN
  FOR p IN SELECT * FROM pg_policies WHERE schemaname = 'public'
           AND (coalesce(qual,'') LIKE '%business_activity%' OR coalesce(with_check,'') LIKE '%business_activity%') LOOP
    target := CASE WHEN p.tablename = 'customers' THEN 'customers' ELSE 'leads' END;
    q := replace(p.qual, '''business_activity''', '''' || target || '''');
    c := replace(p.with_check, '''business_activity''', '''' || target || '''');
    stmt := format('ALTER POLICY %I ON public.%I', p.policyname, p.tablename);
    IF q IS NOT NULL THEN stmt := stmt || ' USING (' || q || ')'; END IF;
    IF c IS NOT NULL THEN stmt := stmt || ' WITH CHECK (' || c || ')'; END IF;
    EXECUTE stmt;
  END LOOP;
END $$;

COMMENT ON TABLE public.role_permissions IS 'Module "business_activity" is DEPRECATED: replaced by separate "customers" and "leads" modules.';

ALTER TABLE public.meeting_participants ADD COLUMN has_conflict boolean NOT NULL DEFAULT false;
ALTER TABLE public.meeting_participants ADD COLUMN responded_at timestamptz;
ALTER TABLE public.meetings ADD COLUMN schedule_version integer NOT NULL DEFAULT 1;

-- Existing creators become accepted participants of their own meetings.
INSERT INTO public.meeting_participants (meeting_id, employee_id, attendance_status, responded_at)
SELECT m.id, m.created_by, 'accepted', now() FROM public.meetings m
ON CONFLICT (meeting_id, employee_id) DO NOTHING;
UPDATE public.meeting_participants mp SET attendance_status = 'accepted', responded_at = coalesce(mp.responded_at, now())
FROM public.meetings m WHERE m.id = mp.meeting_id AND mp.employee_id = m.created_by AND mp.attendance_status = 'pending';

CREATE OR REPLACE FUNCTION public.meeting_busy_users(_date date, _start time, _end time, _users uuid[], _exclude uuid)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(array_agg(DISTINCT u), '{}'::uuid[])
  FROM unnest(_users) AS u
  WHERE EXISTS (
    SELECT 1 FROM public.meetings m
    JOIN public.meeting_participants mp ON mp.meeting_id = m.id
    WHERE mp.employee_id = u AND mp.attendance_status <> 'declined'
      AND m.status = 'scheduled' AND m.meeting_date = _date
      AND m.start_time < _end AND m.end_time > _start
      AND (_exclude IS NULL OR m.id <> _exclude)
  );
$$;
REVOKE EXECUTE ON FUNCTION public.meeting_busy_users(date, time, time, uuid[], uuid) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.meeting_busy_users(date, time, time, uuid[], uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.meeting_availability(_date date, _start time, _end time, _users uuid[], _exclude uuid DEFAULT NULL)
RETURNS TABLE(user_id uuid, busy boolean) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_busy uuid[];
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  IF NOT (public.has_permission(auth.uid(), 'meetings', 'create')
          OR (_exclude IS NOT NULL AND public.can_manage_meeting(_exclude, auth.uid()))) THEN
    RAISE EXCEPTION 'You do not have permission to schedule meetings.';
  END IF;
  IF _end <= _start OR coalesce(array_length(_users, 1), 0) > 500 THEN RETURN; END IF;
  v_busy := public.meeting_busy_users(_date, _start, _end, _users, _exclude);
  RETURN QUERY SELECT DISTINCT u, u = ANY(v_busy) FROM unnest(_users) AS u;
END; $$;
REVOKE EXECUTE ON FUNCTION public.meeting_availability(date, time, time, uuid[], uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.meeting_availability(date, time, time, uuid[], uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.meeting_lock_users(_users uuid[])
RETURNS void LANGUAGE plpgsql SET search_path = public AS $$
DECLARE u uuid;
BEGIN
  FOR u IN SELECT x FROM unnest(_users) AS x ORDER BY x LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('meeting-user:' || u::text, 0));
  END LOOP;
END; $$;
REVOKE EXECUTE ON FUNCTION public.meeting_lock_users(uuid[]) FROM public, anon, authenticated;

-- Sends invitations (normal or conflict) to pending non-creator participants listed in _users.
CREATE OR REPLACE FUNCTION public.meeting_send_invites(_meeting uuid, _users uuid[], _kind text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m public.meetings%ROWTYPE; v_creator text; v_schedule text;
BEGIN
  SELECT * INTO m FROM public.meetings WHERE id = _meeting;
  SELECT full_name INTO v_creator FROM public.profiles WHERE id = m.created_by;
  v_schedule := to_char(m.meeting_date, 'DD Mon YYYY') || ', ' || to_char(m.start_time, 'HH24:MI') || '–' || to_char(m.end_time, 'HH24:MI') || ' IST'
    || CASE WHEN m.meeting_type = 'offline' THEN ' · Offline at ' || m.meeting_location ELSE ' · Online' END;
  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT mp.employee_id,
    CASE WHEN mp.has_conflict THEN 'Conflicting meeting invitation: ' ELSE
      CASE WHEN _kind = 'rescheduled' THEN 'Meeting time changed: ' ELSE 'Meeting invitation: ' END END || m.title,
    coalesce(v_creator, 'A user') || ' invited you to "' || m.title || '" on ' || v_schedule || '.'
      || CASE WHEN mp.has_conflict THEN ' You already have another meeting at this time — accepting means accepting an overlapping meeting.' ELSE '' END
      || ' Please Accept or Decline.',
    '/meetings?meeting=' || m.id,
    'meeting:' || m.id || ':v' || m.schedule_version || ':invite:' || mp.employee_id
  FROM public.meeting_participants mp
  WHERE mp.meeting_id = _meeting AND mp.employee_id = ANY(_users) AND mp.employee_id <> m.created_by
  ON CONFLICT DO NOTHING;
END; $$;
REVOKE EXECUTE ON FUNCTION public.meeting_send_invites(uuid, uuid[], text) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_meeting(_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_type text := coalesce(NULLIF(_payload->>'meeting_type', ''), 'online');
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_location text := NULLIF(trim(coalesce(_payload->>'meeting_location', '')), '');
  v_override boolean := coalesce((_payload->>'allow_overlap')::boolean, false);
  v_participants uuid[];
  v_busy uuid[];
  v_count integer;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  IF NOT public.has_permission(v_actor, 'meetings', 'create') THEN
    RAISE EXCEPTION 'You do not have permission to schedule meetings.';
  END IF;
  IF v_type NOT IN ('online','offline') THEN RAISE EXCEPTION 'Choose Online or Offline as the meeting type.'; END IF;
  IF v_type = 'offline' THEN v_link := ''; ELSE v_location := NULL; END IF;
  IF v_end <= v_start THEN RAISE EXCEPTION 'Meeting end time must be later than start time.'; END IF;

  SELECT array_agg(DISTINCT x) INTO v_participants FROM (
    SELECT value::uuid AS x FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb))
    UNION SELECT v_actor) s;
  SELECT count(*) INTO v_count FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN RAISE EXCEPTION 'Every participant must be an active user.'; END IF;

  PERFORM public.meeting_lock_users(v_participants);
  v_busy := public.meeting_busy_users(v_date, v_start, v_end, v_participants, NULL);
  IF v_actor = ANY(v_busy) AND NOT v_override THEN
    RAISE EXCEPTION 'You already have another meeting at this time. Confirm the overlap to schedule anyway.';
  END IF;

  INSERT INTO public.meetings
    (title, description, meeting_date, start_time, end_time, meeting_type, meeting_link, meeting_location, created_by, status)
  VALUES (v_title, v_description, v_date, v_start, v_end, v_type, v_link, v_location, v_actor, 'scheduled')
  RETURNING id INTO v_id;

  INSERT INTO public.meeting_participants (meeting_id, employee_id, attendance_status, has_conflict, responded_at)
  SELECT v_id, x, CASE WHEN x = v_actor THEN 'accepted' ELSE 'pending' END, x = ANY(v_busy),
         CASE WHEN x = v_actor THEN now() END
  FROM unnest(v_participants) AS x;

  PERFORM public.meeting_send_invites(v_id, v_participants, 'invited');
  RETURN v_id;
END; $function$;

CREATE OR REPLACE FUNCTION public.update_meeting(_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_id uuid := (_payload->>'id')::uuid;
  v_old public.meetings%ROWTYPE;
  v_title text := trim(coalesce(_payload->>'title', ''));
  v_description text := NULLIF(trim(_payload->>'description'), '');
  v_date date := (_payload->>'meeting_date')::date;
  v_start time := (_payload->>'start_time')::time;
  v_end time := (_payload->>'end_time')::time;
  v_type text := coalesce(NULLIF(_payload->>'meeting_type', ''), 'online');
  v_link text := trim(coalesce(_payload->>'meeting_link', ''));
  v_location text := NULLIF(trim(coalesce(_payload->>'meeting_location', '')), '');
  v_override boolean := coalesce((_payload->>'allow_overlap')::boolean, false);
  v_participants uuid[];
  v_old_participants uuid[];
  v_added uuid[];
  v_removed uuid[];
  v_retained uuid[];
  v_busy uuid[];
  v_reinvite uuid[];
  v_time_changed boolean;
  v_count integer;
  v_event uuid := gen_random_uuid();
  v_schedule text;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  SELECT * INTO v_old FROM public.meetings WHERE id = v_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found.'; END IF;
  IF NOT public.can_manage_meeting(v_id, v_actor) THEN
    RAISE EXCEPTION 'Only the meeting creator or an administrator can edit this meeting.';
  END IF;
  IF v_old.status = 'cancelled' THEN RAISE EXCEPTION 'A cancelled meeting cannot be edited.'; END IF;
  IF v_type NOT IN ('online','offline') THEN RAISE EXCEPTION 'Choose Online or Offline as the meeting type.'; END IF;
  IF v_type = 'offline' THEN v_link := ''; ELSE v_location := NULL; END IF;
  IF v_end <= v_start THEN RAISE EXCEPTION 'Meeting end time must be later than start time.'; END IF;

  SELECT array_agg(DISTINCT x) INTO v_participants FROM (
    SELECT value::uuid AS x FROM jsonb_array_elements_text(coalesce(_payload->'participant_ids', '[]'::jsonb))
    UNION SELECT v_old.created_by) s;
  SELECT count(*) INTO v_count FROM public.profiles p
  WHERE p.id = ANY(v_participants) AND p.status = 'active' AND p.deleted_at IS NULL;
  IF v_count <> array_length(v_participants, 1) THEN RAISE EXCEPTION 'Every participant must be an active user.'; END IF;

  v_time_changed := v_old.meeting_date IS DISTINCT FROM v_date OR v_old.start_time IS DISTINCT FROM v_start OR v_old.end_time IS DISTINCT FROM v_end;

  SELECT coalesce(array_agg(mp.employee_id), '{}'::uuid[]) INTO v_old_participants
  FROM public.meeting_participants mp WHERE mp.meeting_id = v_id;
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_added FROM unnest(v_participants) AS x WHERE NOT x = ANY(v_old_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_removed FROM unnest(v_old_participants) AS x WHERE NOT x = ANY(v_participants);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO v_retained FROM unnest(v_participants) AS x WHERE x = ANY(v_old_participants);

  PERFORM public.meeting_lock_users(v_participants);
  v_busy := public.meeting_busy_users(v_date, v_start, v_end, v_participants, v_id);
  IF v_time_changed AND v_old.created_by = ANY(v_busy) AND NOT v_override THEN
    RAISE EXCEPTION 'The meeting creator already has another meeting at this time. Confirm the overlap to save anyway.';
  END IF;

  UPDATE public.meetings SET
    title = v_title, description = v_description, meeting_date = v_date,
    start_time = v_start, end_time = v_end, meeting_type = v_type, meeting_link = v_link,
    meeting_location = v_location, status = 'scheduled',
    schedule_version = schedule_version + CASE WHEN v_time_changed THEN 1 ELSE 0 END
  WHERE id = v_id;
  DELETE FROM public.meeting_participants WHERE meeting_id = v_id AND employee_id = ANY(v_removed);
  INSERT INTO public.meeting_participants (meeting_id, employee_id, attendance_status, has_conflict, responded_at)
  SELECT v_id, x, CASE WHEN x = v_old.created_by THEN 'accepted' ELSE 'pending' END, x = ANY(v_busy),
         CASE WHEN x = v_old.created_by THEN now() END
  FROM unnest(v_added) AS x;

  v_reinvite := v_added;
  IF v_time_changed THEN
    UPDATE public.meeting_participants SET attendance_status = 'pending', responded_at = NULL, has_conflict = employee_id = ANY(v_busy)
    WHERE meeting_id = v_id AND employee_id = ANY(v_retained) AND employee_id <> v_old.created_by;
    UPDATE public.meeting_participants SET has_conflict = employee_id = ANY(v_busy)
    WHERE meeting_id = v_id AND employee_id = v_old.created_by;
    v_reinvite := v_participants;
  END IF;

  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  SELECT x, 'Removed from meeting: ' || v_old.title,
    'You are no longer a participant in the meeting scheduled for ' || to_char(v_old.meeting_date, 'DD Mon YYYY') || '.',
    '/meetings', 'meeting:' || v_id || ':' || v_event || ':removed:' || x
  FROM unnest(v_removed) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;

  PERFORM public.meeting_send_invites(v_id, v_reinvite, CASE WHEN v_time_changed THEN 'rescheduled' ELSE 'invited' END);

  IF NOT v_time_changed AND (v_old.title IS DISTINCT FROM v_title OR v_old.description IS DISTINCT FROM v_description
     OR v_old.meeting_type IS DISTINCT FROM v_type
     OR v_old.meeting_link IS DISTINCT FROM v_link OR v_old.meeting_location IS DISTINCT FROM v_location) THEN
    v_schedule := to_char(v_date, 'DD Mon YYYY') || ', ' || to_char(v_start, 'HH24:MI') || '–' || to_char(v_end, 'HH24:MI') || ' IST'
      || CASE WHEN v_type = 'offline' THEN ' at ' || v_location ELSE ' (online)' END;
    INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
    SELECT x, 'Meeting updated: ' || v_title,
      'Current schedule: ' || v_schedule || '. Open the meeting for the latest agenda and details.',
      '/meetings?meeting=' || v_id, 'meeting:' || v_id || ':' || v_event || ':updated:' || x
    FROM unnest(v_retained) AS x WHERE x <> v_actor ON CONFLICT DO NOTHING;
  END IF;
  RETURN v_id;
END; $function$;

CREATE OR REPLACE FUNCTION public.respond_meeting(_meeting uuid, _response text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_actor uuid := auth.uid();
  m public.meetings%ROWTYPE;
  p public.meeting_participants%ROWTYPE;
  v_name text;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  IF _response NOT IN ('accepted', 'declined') THEN RAISE EXCEPTION 'Choose Accept or Decline.'; END IF;
  SELECT * INTO m FROM public.meetings WHERE id = _meeting FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found.'; END IF;
  SELECT * INTO p FROM public.meeting_participants WHERE meeting_id = _meeting AND employee_id = v_actor FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'You are not invited to this meeting.'; END IF;
  IF m.status = 'cancelled' THEN RAISE EXCEPTION 'This meeting was cancelled.'; END IF;
  IF (m.meeting_date + m.end_time) AT TIME ZONE 'Asia/Kolkata' <= now() THEN RAISE EXCEPTION 'This meeting has already ended.'; END IF;
  IF v_actor = m.created_by THEN RAISE EXCEPTION 'You organise this meeting.'; END IF;
  IF p.attendance_status = _response THEN RETURN; END IF;

  -- Recheck at response time; conflict flag reflects the schedule when accepting.
  IF _response = 'accepted' THEN
    PERFORM public.meeting_lock_users(ARRAY[v_actor]);
    p.has_conflict := v_actor = ANY(public.meeting_busy_users(m.meeting_date, m.start_time, m.end_time, ARRAY[v_actor], m.id));
  END IF;
  UPDATE public.meeting_participants SET attendance_status = _response, responded_at = now(), has_conflict = p.has_conflict
  WHERE id = p.id;

  SELECT full_name INTO v_name FROM public.profiles WHERE id = v_actor;
  INSERT INTO public.notifications (user_id, title, body, link, reminder_key)
  VALUES (m.created_by,
    coalesce(v_name, 'A participant') || CASE WHEN _response = 'accepted' THEN ' accepted ' ELSE ' declined ' END || m.title,
    coalesce(v_name, 'A participant') ||
      CASE WHEN _response = 'accepted' AND p.has_conflict THEN ' accepted despite a scheduling conflict.'
           WHEN _response = 'accepted' THEN ' accepted the invitation.'
           WHEN p.has_conflict THEN ' declined because of a scheduling conflict.'
           ELSE ' declined the invitation.' END,
    '/meetings?meeting=' || m.id,
    'meeting:' || m.id || ':v' || m.schedule_version || ':response:' || v_actor || ':' || _response)
  ON CONFLICT DO NOTHING;
END; $$;
REVOKE EXECUTE ON FUNCTION public.respond_meeting(uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.respond_meeting(uuid, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.meeting_busy_users(_date date, _start time, _end time, _users uuid[], _exclude uuid)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(array_agg(DISTINCT u), '{}'::uuid[])
  FROM unnest(_users) AS u
  WHERE EXISTS (
    SELECT 1 FROM public.meetings m
    JOIN public.meeting_participants mp ON mp.meeting_id = m.id
    WHERE mp.employee_id = u AND mp.attendance_status = 'accepted'
      AND m.status = 'scheduled' AND m.meeting_date = _date
      AND m.start_time < _end AND m.end_time > _start
      AND (_exclude IS NULL OR m.id <> _exclude)
  );
$$;

DROP FUNCTION public.meeting_availability(date, time, time, uuid[], uuid);
CREATE FUNCTION public.meeting_availability(_date date, _start time, _end time, _users uuid[], _exclude uuid DEFAULT NULL)
RETURNS TABLE(user_id uuid, availability text, free_slots jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_day_start time; v_day_end time; u uuid; v_cursor time; r record;
  v_slots jsonb; v_busy boolean; v_pending boolean;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in is required.'; END IF;
  IF NOT (public.has_permission(auth.uid(), 'meetings', 'create')
          OR (_exclude IS NOT NULL AND public.can_manage_meeting(_exclude, auth.uid()))) THEN
    RAISE EXCEPTION 'You do not have permission to schedule meetings.';
  END IF;
  IF coalesce(array_length(_users, 1), 0) > 500 THEN RETURN; END IF;
  SELECT office_start, office_end INTO v_day_start, v_day_end FROM public.organization_settings LIMIT 1;

  FOR u IN SELECT DISTINCT x FROM unnest(_users) AS x LOOP
    v_slots := '[]'::jsonb;
    IF v_day_start IS NOT NULL AND v_day_end > v_day_start THEN
      v_cursor := v_day_start;
      FOR r IN
        SELECT m.start_time AS s, m.end_time AS e FROM public.meetings m
        JOIN public.meeting_participants mp ON mp.meeting_id = m.id
        WHERE mp.employee_id = u AND mp.attendance_status = 'accepted' AND m.status = 'scheduled'
          AND m.meeting_date = _date AND (_exclude IS NULL OR m.id <> _exclude)
          AND m.end_time > v_day_start AND m.start_time < v_day_end
        ORDER BY m.start_time
      LOOP
        IF r.s > v_cursor THEN
          v_slots := v_slots || jsonb_build_object('start', to_char(v_cursor, 'HH24:MI'), 'end', to_char(r.s, 'HH24:MI'));
        END IF;
        IF r.e > v_cursor THEN v_cursor := r.e; END IF;
      END LOOP;
      IF v_cursor < v_day_end THEN
        v_slots := v_slots || jsonb_build_object('start', to_char(v_cursor, 'HH24:MI'), 'end', to_char(v_day_end, 'HH24:MI'));
      END IF;
    END IF;
    v_busy := _end > _start AND u = ANY(public.meeting_busy_users(_date, _start, _end, ARRAY[u], _exclude));
    v_pending := NOT v_busy AND _end > _start AND EXISTS (
      SELECT 1 FROM public.meetings m JOIN public.meeting_participants mp ON mp.meeting_id = m.id
      WHERE mp.employee_id = u AND mp.attendance_status = 'pending' AND m.status = 'scheduled'
        AND m.meeting_date = _date AND m.start_time < _end AND m.end_time > _start
        AND (_exclude IS NULL OR m.id <> _exclude));
    user_id := u;
    availability := CASE WHEN v_busy THEN 'busy' WHEN v_pending THEN 'pending' ELSE 'available' END;
    free_slots := v_slots;
    RETURN NEXT;
  END LOOP;
END; $$;
REVOKE EXECUTE ON FUNCTION public.meeting_availability(date, time, time, uuid[], uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.meeting_availability(date, time, time, uuid[], uuid) TO authenticated, service_role;
