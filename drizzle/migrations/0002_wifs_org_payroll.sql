create or replace function public.is_super_admin(_user_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.has_role(_user_id,'super_admin');
$$;
create or replace function public.is_admin(_user_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.has_role(_user_id,'admin') or public.has_role(_user_id,'super_admin');
$$;
create or replace function public.is_hr_or_admin(_user_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.has_role(_user_id,'admin') or public.has_role(_user_id,'hr') or public.has_role(_user_id,'super_admin');
$$;

create table public.organization_settings (
  id boolean primary key default true check (id),
  name text not null default 'WIFS India',
  logo_url text, address text, city text default 'Nashik', state text default 'Maharashtra',
  country text default 'India', pin_code text, phone text, email text, website text default 'https://www.wifsindia.com',
  timezone text not null default 'Asia/Kolkata', currency text not null default 'INR',
  working_days int[] not null default '{1,2,3,4,5,6}',
  office_start time not null default '09:30', office_end time not null default '18:30',
  grace_minutes int not null default 10,
  early_departure_grace_minutes int not null default 10,
  full_day_hours numeric not null default 8,
  half_day_hours numeric not null default 4,
  overtime_enabled boolean not null default true,
  overtime_after_minutes int not null default 30,
  salary_divisor_mode text not null default 'fixed' check (salary_divisor_mode in ('fixed','calendar','working_days')),
  salary_fixed_divisor int not null default 26 check (salary_fixed_divisor > 0),
  date_format text not null default 'dd MMM yyyy',
  audit_retention_days int not null default 365,
  updated_at timestamptz not null default now()
);
grant select, update on public.organization_settings to authenticated;
grant all on public.organization_settings to service_role;
alter table public.organization_settings enable row level security;
create policy "read org settings" on public.organization_settings for select to authenticated using (true);
create policy "super admin update org settings" on public.organization_settings for update to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));
insert into public.organization_settings default values;
create trigger org_settings_updated_at before update on public.organization_settings for each row execute function public.set_updated_at();

alter table public.office_locations add column if not exists address text, add column if not exists state text,
  add column if not exists pin_code text, add column if not exists phone text, add column if not exists email text;

create table public.roles (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  base_role public.app_role unique,
  is_system boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
grant select, insert, update, delete on public.roles to authenticated;
grant all on public.roles to service_role;
alter table public.roles enable row level security;
create policy "read roles" on public.roles for select to authenticated using (true);
create policy "super admin manage roles" on public.roles for all to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));

create table public.role_permissions (
  role_id uuid not null references public.roles(id) on delete cascade,
  module text not null check (module in ('dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles')),
  can_view boolean not null default false,
  can_create boolean not null default false,
  can_edit boolean not null default false,
  can_delete boolean not null default false,
  can_approve boolean not null default false,
  primary key (role_id, module)
);
grant select, insert, update, delete on public.role_permissions to authenticated;
grant all on public.role_permissions to service_role;
alter table public.role_permissions enable row level security;
create policy "read role permissions" on public.role_permissions for select to authenticated using (true);
create policy "super admin manage role permissions" on public.role_permissions for all to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));

insert into public.roles (name, description, base_role, is_system) values
  ('Super Admin','Full access to everything','super_admin',true),
  ('Admin','Organization administrator','admin',true),
  ('HR','Human resources','hr',true),
  ('Manager','Team manager','manager',true),
  ('Employee','Standard staff member','employee',true);

insert into public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
select r.id, m.module,
  case r.base_role when 'super_admin' then true
    when 'admin' then m.module not in ('payroll','roles','settings')
    when 'hr' then m.module in ('dashboard','staff','attendance','leave','reports')
    when 'manager' then m.module in ('dashboard','staff','attendance','leave','reports')
    else m.module in ('dashboard','attendance','leave') end,
  case r.base_role when 'super_admin' then true
    when 'admin' then m.module in ('staff','locations','leave')
    when 'hr' then m.module in ('staff','leave')
    else m.module = 'leave' end,
  case r.base_role when 'super_admin' then true
    when 'admin' then m.module in ('staff','locations','attendance')
    when 'hr' then m.module = 'staff' else false end,
  r.base_role = 'super_admin',
  case r.base_role when 'employee' then false when 'super_admin' then true else m.module = 'leave' end
from public.roles r
cross join (values ('dashboard'),('staff'),('attendance'),('leave'),('payroll'),('locations'),('reports'),('settings'),('roles')) as m(module);

alter table public.profiles add column if not exists location_id uuid references public.office_locations(id) on delete set null,
  add column if not exists employment_type text not null default 'full_time',
  add column if not exists custom_role_id uuid references public.roles(id) on delete set null;

create or replace function public.guard_profile_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_hr_or_admin(auth.uid()) then
    new.status := old.status; new.manager_id := old.manager_id; new.department_id := old.department_id;
    new.designation := old.designation; new.employee_code := old.employee_code; new.joining_date := old.joining_date;
    new.location_id := old.location_id; new.employment_type := old.employment_type; new.custom_role_id := old.custom_role_id;
  elsif not public.is_super_admin(auth.uid()) then
    new.custom_role_id := old.custom_role_id;
  end if;
  return new;
end; $$;

create table public.employee_compensation (
  employee_id uuid primary key references public.profiles(id) on delete cascade,
  basic_salary numeric not null default 0 check (basic_salary >= 0),
  allowances numeric not null default 0 check (allowances >= 0),
  deductions numeric not null default 0 check (deductions >= 0),
  payment_mode text not null default 'bank',
  bank_name text, account_holder text, account_number text, ifsc text, upi_id text,
  updated_at timestamptz not null default now()
);
grant select, insert, update, delete on public.employee_compensation to authenticated;
grant all on public.employee_compensation to service_role;
alter table public.employee_compensation enable row level security;
create policy "super admin manage compensation" on public.employee_compensation for all to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));
create trigger compensation_updated_at before update on public.employee_compensation for each row execute function public.set_updated_at();

create table public.leave_policies (
  leave_type public.leave_type primary key,
  label text not null,
  days_per_year numeric not null default 0 check (days_per_year >= 0),
  is_paid boolean not null default true,
  carry_forward boolean not null default false,
  max_carry_forward numeric not null default 0 check (max_carry_forward >= 0),
  requires_approval boolean not null default true,
  approver text not null default 'manager' check (approver in ('manager','hr','admin','super_admin')),
  min_notice_days int not null default 0 check (min_notice_days >= 0),
  allow_half_day boolean not null default true,
  active boolean not null default true
);
grant select, insert, update, delete on public.leave_policies to authenticated;
grant all on public.leave_policies to service_role;
alter table public.leave_policies enable row level security;
create policy "read leave policies" on public.leave_policies for select to authenticated using (true);
create policy "super admin manage leave policies" on public.leave_policies for all to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));
insert into public.leave_policies (leave_type,label,days_per_year,is_paid,carry_forward,max_carry_forward,min_notice_days) values
  ('CASUAL','Casual leave',12,true,false,0,1),
  ('SICK','Sick leave',8,true,false,0,0),
  ('EARNED','Annual / earned leave',15,true,true,30,7),
  ('UNPAID','Unpaid leave',0,false,false,0,1),
  ('OTHER','Other leave',0,true,false,0,1),
  ('EMERGENCY','Emergency leave',3,true,false,0,0);

alter table public.leave_requests add column if not exists half_day boolean not null default false,
  add column if not exists days numeric;

create table public.holidays (
  id uuid primary key default gen_random_uuid(),
  holiday_date date not null,
  name text not null,
  holiday_type text not null default 'public' check (holiday_type in ('public','national','festival','company','optional')),
  mandatory boolean not null default true,
  location_id uuid references public.office_locations(id) on delete cascade,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
grant select, insert, update, delete on public.holidays to authenticated;
grant all on public.holidays to service_role;
alter table public.holidays enable row level security;
create policy "read holidays" on public.holidays for select to authenticated using (true);
create policy "super admin manage holidays" on public.holidays for all to authenticated
  using (public.is_super_admin(auth.uid())) with check (public.is_super_admin(auth.uid()));
insert into public.holidays (holiday_date,name,holiday_type) values
  ('2026-01-26','Republic Day','national'),('2026-08-15','Independence Day','national'),('2026-10-02','Gandhi Jayanti','national');

create or replace function public.working_day_count(_start date, _end date, _location uuid default null) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare _wd int[];
begin
  select working_days into _wd from public.organization_settings limit 1;
  _wd := coalesce(_wd, '{1,2,3,4,5,6}'::int[]);
  return (select count(*)::numeric from generate_series(_start, _end, interval '1 day') g(d)
    where extract(dow from g.d)::int = any(_wd)
      and not exists (select 1 from public.holidays h where h.active and h.mandatory and h.holiday_date = g.d::date
        and (h.location_id is null or h.location_id = _location)));
end; $$;

create or replace function public.leave_balances(_employee uuid)
returns table(leave_type public.leave_type, label text, entitled numeric, carried numeric, used numeric, pending numeric, available numeric)
language plpgsql stable security definer set search_path = public as $$
declare _y int := extract(year from (now() at time zone 'Asia/Kolkata'))::int;
begin
  if auth.uid() is not null and not public.can_view_employee(auth.uid(), _employee) then return; end if;
  return query
  select x.leave_type, x.label, x.entitled, x.carried, x.used, x.pending, x.entitled + x.carried - x.used - x.pending
  from (
    select p.leave_type, p.label, p.days_per_year as entitled,
      case when p.carry_forward then least(p.max_carry_forward, greatest(0, p.days_per_year - coalesce((
        select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=p.leave_type
          and l.status='APPROVED' and extract(year from l.start_date)=_y-1),0))) else 0 end as carried,
      coalesce((select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=p.leave_type
          and l.status='APPROVED' and extract(year from l.start_date)=_y),0) as used,
      coalesce((select sum(coalesce(l.days,0)) from public.leave_requests l where l.employee_id=_employee and l.leave_type=p.leave_type
          and l.status='PENDING' and extract(year from l.start_date)=_y),0) as pending
    from public.leave_policies p where p.active
  ) x;
end; $$;

create or replace function public.leave_validate_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare _p public.leave_policies; _tz text; _today date; _loc uuid; _avail numeric;
begin
  select * into _p from public.leave_policies where leave_type = new.leave_type;
  if _p.leave_type is null or not _p.active then raise exception 'LEAVE_TYPE_DISABLED'; end if;
  if new.end_date < new.start_date then raise exception 'INVALID_DATES'; end if;
  if new.half_day and (not _p.allow_half_day or new.start_date <> new.end_date) then raise exception 'HALF_DAY_NOT_ALLOWED'; end if;
  select timezone into _tz from public.organization_settings limit 1;
  _today := (now() at time zone coalesce(_tz,'Asia/Kolkata'))::date;
  if new.start_date - _today < _p.min_notice_days then raise exception 'NOTICE_REQUIRED:%', _p.min_notice_days; end if;
  select location_id into _loc from public.profiles where id = new.employee_id;
  new.days := case when new.half_day then 0.5 else public.working_day_count(new.start_date, new.end_date, _loc) end;
  if new.days <= 0 then raise exception 'NO_WORKING_DAYS'; end if;
  if _p.is_paid and _p.days_per_year > 0 then
    select b.available into _avail from public.leave_balances(new.employee_id) b where b.leave_type = new.leave_type;
    if coalesce(_avail,0) < new.days then raise exception 'INSUFFICIENT_BALANCE'; end if;
  end if;
  new.status := case when _p.requires_approval then 'PENDING'::public.leave_status else 'APPROVED'::public.leave_status end;
  new.reviewed_by := null; new.reviewed_at := null; new.review_note := null;
  return new;
end; $$;
create trigger leave_validate before insert on public.leave_requests for each row execute function public.leave_validate_insert();

create or replace function public.guard_leave_update() returns trigger
language plpgsql security definer set search_path = public as $$
declare _approver text; _ok boolean;
begin
  if public.is_hr_or_admin(auth.uid()) or public.is_manager_of(auth.uid(), old.employee_id) then
    if new.status is distinct from old.status and new.status in ('APPROVED','REJECTED') then
      select approver into _approver from public.leave_policies where leave_type = old.leave_type;
      _ok := case coalesce(_approver,'manager')
        when 'manager' then true
        when 'hr' then public.is_hr_or_admin(auth.uid())
        when 'admin' then public.is_admin(auth.uid())
        else public.is_super_admin(auth.uid()) end;
      if not _ok then raise exception 'NOT_ALLOWED_APPROVER'; end if;
      new.reviewed_by := auth.uid(); new.reviewed_at := now();
    end if;
    new.employee_id := old.employee_id;
    return new;
  end if;
  if new.status is distinct from old.status and new.status <> 'CANCELLED' then raise exception 'NOT_ALLOWED'; end if;
  new.employee_id := old.employee_id; new.reviewed_by := old.reviewed_by;
  new.reviewed_at := old.reviewed_at; new.review_note := old.review_note;
  return new;
end; $$;

alter table public.attendance add column if not exists late_minutes int, add column if not exists early_departure_minutes int,
  add column if not exists overtime_minutes int, add column if not exists worked_minutes int, add column if not exists day_status text;

create or replace function public.compute_attendance_metrics() returns trigger
language plpgsql security definer set search_path = public as $$
declare s public.organization_settings; _in timestamp; _out timestamp; _m int;
begin
  select * into s from public.organization_settings limit 1;
  if s.id is null then return new; end if;
  if new.check_in_time is not null then
    _in := new.check_in_time at time zone s.timezone;
    _m := floor(extract(epoch from (_in - (new.attendance_date + s.office_start))) / 60);
    new.late_minutes := case when _m > s.grace_minutes then _m else 0 end;
  end if;
  if new.check_in_time is not null and new.check_out_time is not null then
    _out := new.check_out_time at time zone s.timezone;
    _m := floor(extract(epoch from ((new.attendance_date + s.office_end) - _out)) / 60);
    new.early_departure_minutes := case when _m > s.early_departure_grace_minutes then _m else 0 end;
    new.worked_minutes := floor(extract(epoch from (new.check_out_time - new.check_in_time)) / 60);
    _m := new.worked_minutes - (s.full_day_hours * 60)::int;
    new.overtime_minutes := case when s.overtime_enabled and _m >= s.overtime_after_minutes then _m else 0 end;
    new.day_status := case when new.worked_minutes >= s.full_day_hours * 60 then 'full_day'
      when new.worked_minutes >= s.half_day_hours * 60 then 'half_day' else 'short' end;
  end if;
  return new;
end; $$;
create trigger attendance_metrics before insert or update on public.attendance for each row execute function public.compute_attendance_metrics();

create or replace function public.calculate_salary(_employee uuid, _month date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s public.organization_settings; c public.employee_compensation; _loc uuid; _name text;
  _ms date := date_trunc('month', _month)::date; _me date; _working numeric; _divisor numeric;
  _unpaid numeric := 0; _paid numeric := 0; _hol int; _gross numeric; _daily numeric; _ded numeric; r record; _d numeric;
begin
  if not public.is_super_admin(auth.uid()) then raise exception 'NOT_ALLOWED'; end if;
  _me := (_ms + interval '1 month' - interval '1 day')::date;
  select * into s from public.organization_settings limit 1;
  select * into c from public.employee_compensation where employee_id = _employee;
  select location_id, full_name into _loc, _name from public.profiles where id = _employee;
  _working := public.working_day_count(_ms, _me, _loc);
  select count(*) into _hol from public.holidays h where h.active and h.mandatory and h.holiday_date between _ms and _me
    and (h.location_id is null or h.location_id = _loc)
    and extract(dow from h.holiday_date)::int = any(s.working_days);
  _divisor := case s.salary_divisor_mode when 'fixed' then s.salary_fixed_divisor
    when 'calendar' then extract(day from _me) else greatest(_working,1) end;
  for r in select l.start_date, l.end_date, l.half_day, p.is_paid from public.leave_requests l join public.leave_policies p on p.leave_type = l.leave_type
    where l.employee_id = _employee and l.status = 'APPROVED' and l.start_date <= _me and l.end_date >= _ms loop
    _d := case when r.half_day then 0.5 else public.working_day_count(greatest(r.start_date,_ms), least(r.end_date,_me), _loc) end;
    if r.is_paid then _paid := _paid + _d; else _unpaid := _unpaid + _d; end if;
  end loop;
  _gross := coalesce(c.basic_salary,0) + coalesce(c.allowances,0);
  _daily := round(_gross / _divisor, 2);
  _ded := round(_daily * _unpaid, 2);
  return jsonb_build_object('employee_id', _employee, 'full_name', _name, 'month', _ms,
    'basic_salary', coalesce(c.basic_salary,0), 'allowances', coalesce(c.allowances,0), 'gross_salary', _gross,
    'working_days', _working, 'holidays', _hol, 'divisor_mode', s.salary_divisor_mode, 'divisor', _divisor,
    'daily_salary', _daily, 'paid_leave_days', _paid, 'unpaid_leave_days', _unpaid,
    'unpaid_deduction', _ded, 'other_deductions', coalesce(c.deductions,0),
    'net_salary', round(_gross - _ded - coalesce(c.deductions,0), 2), 'currency', s.currency);
end; $$;

create or replace function public.calculate_payroll(_month date) returns setof jsonb
language plpgsql stable security definer set search_path = public as $$
declare p record;
begin
  if not public.is_super_admin(auth.uid()) then raise exception 'NOT_ALLOWED'; end if;
  for p in select id from public.profiles where status = 'active' order by full_name loop
    return next public.calculate_salary(p.id, _month);
  end loop;
end; $$;

create or replace function public.my_permissions()
returns table(module text, can_view boolean, can_create boolean, can_edit boolean, can_delete boolean, can_approve boolean)
language sql stable security definer set search_path = public as $$
  select rp.module, bool_or(rp.can_view), bool_or(rp.can_create), bool_or(rp.can_edit), bool_or(rp.can_delete), bool_or(rp.can_approve)
  from public.role_permissions rp join public.roles r on r.id = rp.role_id and r.active
  where r.base_role in (select role from public.user_roles where user_id = auth.uid())
     or r.id = (select custom_role_id from public.profiles where id = auth.uid())
  group by rp.module;
$$;

create or replace function public.guard_super_admin_role() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if ((tg_op <> 'DELETE' and new.role = 'super_admin') or (tg_op <> 'INSERT' and old.role = 'super_admin'))
     and auth.uid() is not null and not public.is_super_admin(auth.uid()) then
    raise exception 'ONLY_SUPER_ADMIN';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end; $$;
create trigger user_roles_super_admin_guard before insert or update or delete on public.user_roles
  for each row execute function public.guard_super_admin_role();

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare _is_first boolean;
begin
  select not exists (select 1 from public.profiles) into _is_first;
  insert into public.profiles (id, full_name, email, phone)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email,'@',1)), coalesce(new.email,''), new.raw_user_meta_data->>'phone');
  if _is_first then
    insert into public.user_roles (user_id, role) values (new.id,'super_admin'), (new.id,'admin');
  else
    insert into public.user_roles (user_id, role) values (new.id,'employee');
  end if;
  return new;
end; $$;


ALTER TABLE public.role_permissions DROP CONSTRAINT IF EXISTS role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module IN (
  'dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles',
  'employees','tasks','work_logs','documents','announcements','notifications','companies','business_activity','audit_logs'));

CREATE TABLE public.companies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  code text UNIQUE,
  description text,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.companies TO authenticated;
GRANT ALL ON public.companies TO service_role;
ALTER TABLE public.companies ENABLE ROW LEVEL SECURITY;
CREATE POLICY "companies super admin write" ON public.companies FOR ALL TO authenticated
  USING (public.is_super_admin(auth.uid())) WITH CHECK (public.is_super_admin(auth.uid()));

CREATE TABLE public.user_companies (
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, company_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_companies TO authenticated;
GRANT ALL ON public.user_companies TO service_role;
ALTER TABLE public.user_companies ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.is_in_hierarchy(_supervisor uuid, _employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  with recursive chain(id, depth) as (
    select manager_id, 1 from public.profiles where id = _employee
    union all
    select p.manager_id, c.depth + 1 from public.profiles p join chain c on p.id = c.id
    where c.depth < 10 and c.id is not null
  )
  select exists (select 1 from chain where id = _supervisor);
$$;

CREATE OR REPLACE FUNCTION public.shares_company(_a uuid, _b uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select exists (select 1 from public.user_companies x join public.user_companies y on x.company_id = y.company_id
    where x.user_id = _a and y.user_id = _b);
$$;

CREATE OR REPLACE FUNCTION public.in_company(_user uuid, _company uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select exists (select 1 from public.user_companies where user_id = _user and company_id = _company);
$$;

CREATE OR REPLACE FUNCTION public.has_permission(_user uuid, _module text, _action text DEFAULT 'view')
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_user) or exists (
    select 1 from public.role_permissions rp join public.roles r on r.id = rp.role_id and r.active
    where rp.module = _module
      and (r.base_role in (select role from public.user_roles where user_id = _user)
           or r.id = (select custom_role_id from public.profiles where id = _user))
      and case _action when 'view' then rp.can_view when 'create' then rp.can_create when 'edit' then rp.can_edit
        when 'delete' then rp.can_delete when 'approve' then rp.can_approve else false end);
$$;

CREATE OR REPLACE FUNCTION public.can_view_employee(_viewer uuid, _employee uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select _viewer = _employee
      or public.is_hr_or_admin(_viewer)
      or public.is_manager_of(_viewer, _employee)
      or public.is_in_hierarchy(_viewer, _employee);
$$;

CREATE POLICY "user_companies read" ON public.user_companies FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.can_view_employee(auth.uid(), user_id));

INSERT INTO public.roles (name, description, base_role, is_system, active) VALUES
  ('ADO', 'Area Development Officer — supervises assigned agents', 'ado', true, true),
  ('Agent', 'Field agent assigned to an ADO', 'agent', true, true)
ON CONFLICT DO NOTHING;

INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, m.module,
  CASE WHEN r.base_role IN ('super_admin','admin') THEN true
       WHEN r.base_role = 'hr' THEN m.module NOT IN ('companies','audit_logs')
       ELSE m.module IN ('tasks','work_logs','announcements','notifications','documents','business_activity') END,
  r.base_role IN ('super_admin','admin') OR (r.base_role IN ('hr','manager','ado') AND m.module IN ('tasks','announcements')) OR m.module = 'work_logs',
  r.base_role IN ('super_admin','admin') OR (r.base_role IN ('hr','manager','ado') AND m.module = 'tasks') OR m.module = 'work_logs',
  r.base_role IN ('super_admin','admin') AND m.module <> 'audit_logs',
  r.base_role IN ('super_admin','admin')
FROM public.roles r
CROSS JOIN (VALUES ('employees'),('tasks'),('work_logs'),('documents'),('announcements'),('notifications'),('companies'),('business_activity'),('audit_logs')) m(module)
WHERE r.base_role IS NOT NULL
ON CONFLICT (role_id, module) DO NOTHING;

INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, m.module, true, m.module IN ('attendance','leave'), false, false, false
FROM public.roles r CROSS JOIN (VALUES ('dashboard'),('attendance'),('leave')) m(module)
WHERE r.base_role IN ('ado','agent')
ON CONFLICT (role_id, module) DO NOTHING;

CREATE POLICY "companies read" ON public.companies FOR SELECT TO authenticated
  USING (public.is_hr_or_admin(auth.uid()) OR public.in_company(auth.uid(), id));
CREATE POLICY "user_companies admin write" ON public.user_companies FOR ALL TO authenticated
  USING (public.is_hr_or_admin(auth.uid()) AND user_id <> auth.uid() OR public.is_super_admin(auth.uid()))
  WITH CHECK (public.is_hr_or_admin(auth.uid()) AND user_id <> auth.uid() OR public.is_super_admin(auth.uid()));

ALTER TABLE public.employee_compensation
  ADD COLUMN IF NOT EXISTS paid_leave_allowance numeric,
  ADD COLUMN IF NOT EXISTS bond text,
  ADD COLUMN IF NOT EXISTS employment_description text;

CREATE TABLE public.employee_locations (
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  location_id uuid NOT NULL REFERENCES public.office_locations(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, location_id)
);
GRANT SELECT, INSERT, DELETE ON public.employee_locations TO authenticated;
GRANT ALL ON public.employee_locations TO service_role;
ALTER TABLE public.employee_locations ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.can_manage_locations(_actor uuid, _target uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_actor)
      or (_actor <> _target and public.has_role(_actor,'admin') and public.has_permission(_actor,'locations','edit'))
$$;

CREATE POLICY "View own or permitted employee locations" ON public.employee_locations
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.can_view_employee(auth.uid(), user_id));
CREATE POLICY "Authorized admins add employee locations" ON public.employee_locations
  FOR INSERT TO authenticated
  WITH CHECK (public.can_manage_locations(auth.uid(), user_id));
CREATE POLICY "Authorized admins remove employee locations" ON public.employee_locations
  FOR DELETE TO authenticated
  USING (public.can_manage_locations(auth.uid(), user_id));

ALTER TABLE public.organization_settings
  ADD COLUMN IF NOT EXISTS auto_mark_late boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS auto_mark_early_departure boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS require_gps boolean NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION public.compute_attendance_metrics()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare s public.organization_settings; _in timestamp; _out timestamp; _m int;
begin
  select * into s from public.organization_settings limit 1;
  if s.id is null then return new; end if;
  if new.check_in_time is not null then
    _in := new.check_in_time at time zone s.timezone;
    _m := floor(extract(epoch from (_in - (new.attendance_date + s.office_start))) / 60);
    new.late_minutes := case when s.auto_mark_late and _m > s.grace_minutes then _m else 0 end;
  end if;
  if new.check_in_time is not null and new.check_out_time is not null then
    _out := new.check_out_time at time zone s.timezone;
    _m := floor(extract(epoch from ((new.attendance_date + s.office_end) - _out)) / 60);
    new.early_departure_minutes := case when s.auto_mark_early_departure and _m > s.early_departure_grace_minutes then _m else 0 end;
    new.worked_minutes := floor(extract(epoch from (new.check_out_time - new.check_in_time)) / 60);
    _m := new.worked_minutes - (s.full_day_hours * 60)::int;
    new.overtime_minutes := case when s.overtime_enabled and _m >= s.overtime_after_minutes then _m else 0 end;
    new.day_status := case when new.worked_minutes >= s.full_day_hours * 60 then 'full_day'
      when new.worked_minutes >= s.half_day_hours * 60 then 'half_day' else 'short' end;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.authorized_office_for(_uid uuid, _lat double precision, _lon double precision)
RETURNS TABLE(office_id uuid, dist double precision)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
declare _gps boolean := coalesce((select require_gps from public.organization_settings limit 1), true);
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
  return query
    select o.id, public.distance_meters(_lat,_lon,o.latitude,o.longitude) d
    from public.employee_locations el join public.office_locations o on o.id = el.location_id
    where el.user_id = _uid and o.active and o.latitude is not null and o.longitude is not null
      and public.distance_meters(_lat,_lon,o.latitude,o.longitude) <= o.radius_meters
    order by d limit 1;
  if not found then raise exception 'OUTSIDE_OFFICE'; end if;
end; $$;
REVOKE EXECUTE ON FUNCTION public.authorized_office_for(uuid, double precision, double precision) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.check_in(_lat double precision, _lon double precision, _accuracy double precision)
 RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  _uid uuid := auth.uid();
  _office_id uuid;
  _dist double precision;
  _today date := (now() at time zone 'Asia/Kolkata')::date;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if not exists (select 1 from public.profiles where id = _uid and status = 'active') then
    raise exception 'INACTIVE_EMPLOYEE';
  end if;
  if _lat is not null and _accuracy is not null and _accuracy > 200 then raise exception 'POOR_ACCURACY'; end if;
  select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon);
  if exists (select 1 from public.attendance where employee_id=_uid and attendance_date=_today) then
    raise exception 'ALREADY_CHECKED_IN';
  end if;
  insert into public.attendance (employee_id, attendance_date, check_in_time, check_in_latitude, check_in_longitude, check_in_accuracy, status, office_location_id)
  values (_uid,_today, now(), _lat,_lon,_accuracy,'checked_in',_office_id)
  returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_IN','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id));
  return _row;
end; $function$;

CREATE OR REPLACE FUNCTION public.check_out(_lat double precision, _lon double precision, _accuracy double precision)
 RETURNS attendance LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  _uid uuid := auth.uid();
  _office_id uuid;
  _dist double precision;
  _today date := (now() at time zone 'Asia/Kolkata')::date;
  _row public.attendance;
begin
  if _uid is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if _lat is not null and _accuracy is not null and _accuracy > 200 then raise exception 'POOR_ACCURACY'; end if;
  select office_id, dist into _office_id, _dist from public.authorized_office_for(_uid, _lat, _lon);
  select * into _row from public.attendance where employee_id=_uid and attendance_date=_today;
  if _row.id is null then raise exception 'NOT_CHECKED_IN'; end if;
  if _row.status = 'checked_out' then raise exception 'ALREADY_CHECKED_OUT'; end if;
  update public.attendance set check_out_time = now(), check_out_latitude=_lat, check_out_longitude=_lon,
    check_out_accuracy=_accuracy, status='checked_out' where id=_row.id returning * into _row;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (_uid,'ATTENDANCE_CHECK_OUT','attendance',_row.id, jsonb_build_object('distance_m', round(_dist::numeric,1), 'location_id', _office_id));
  return _row;
end; $function$;

CREATE TABLE public.leave_policy_sets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  description text,
  working_days smallint[] NOT NULL DEFAULT '{1,2,3,4,5,6}',
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.leave_policy_types (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_id uuid NOT NULL REFERENCES public.leave_policy_sets(id) ON DELETE CASCADE,
  name text NOT NULL,
  base_type leave_type,
  days_per_year numeric NOT NULL DEFAULT 0,
  is_paid boolean NOT NULL DEFAULT true,
  allow_half_day boolean NOT NULL DEFAULT true,
  min_notice_days integer NOT NULL DEFAULT 0,
  carry_forward boolean NOT NULL DEFAULT false,
  max_carry_forward numeric NOT NULL DEFAULT 0,
  requires_approval boolean NOT NULL DEFAULT true,
  approver text NOT NULL DEFAULT 'manager',
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (policy_id, name)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.leave_policy_sets TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.leave_policy_types TO authenticated;
GRANT ALL ON public.leave_policy_sets TO service_role;
GRANT ALL ON public.leave_policy_types TO service_role;
ALTER TABLE public.leave_policy_sets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leave_policy_types ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.can_manage_leave_policies(_actor uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_actor) or (public.has_role(_actor,'admin') and public.has_permission(_actor,'leave','edit'))
$$;
CREATE OR REPLACE FUNCTION public.can_assign_leave_policy(_actor uuid, _target uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_actor) or (
    _actor <> _target and public.has_role(_actor,'admin') and public.has_permission(_actor,'leave','edit')
    and (public.shares_company(_actor,_target) or not exists (select 1 from public.user_companies where user_id = _target))
  )
$$;

CREATE POLICY "read leave policy sets" ON public.leave_policy_sets FOR SELECT TO authenticated USING (true);
CREATE POLICY "manage leave policy sets" ON public.leave_policy_sets FOR ALL TO authenticated
  USING (public.can_manage_leave_policies(auth.uid())) WITH CHECK (public.can_manage_leave_policies(auth.uid()));
CREATE POLICY "read leave policy types" ON public.leave_policy_types FOR SELECT TO authenticated USING (true);
CREATE POLICY "manage leave policy types" ON public.leave_policy_types FOR ALL TO authenticated
  USING (public.can_manage_leave_policies(auth.uid())) WITH CHECK (public.can_manage_leave_policies(auth.uid()));
CREATE TRIGGER leave_policy_sets_updated BEFORE UPDATE ON public.leave_policy_sets FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS leave_policy_id uuid REFERENCES public.leave_policy_sets(id) ON DELETE SET NULL;

INSERT INTO public.leave_policy_sets (name, description, working_days)
SELECT 'Default Policy', 'Migrated from the original leave settings',
  coalesce((select array(select unnest(working_days)::smallint) from public.organization_settings limit 1), '{1,2,3,4,5,6}');
INSERT INTO public.leave_policy_types (policy_id, name, base_type, days_per_year, is_paid, allow_half_day, min_notice_days, carry_forward, max_carry_forward, requires_approval, approver, active)
SELECT s.id, lp.label, lp.leave_type, lp.days_per_year, lp.is_paid, lp.allow_half_day, lp.min_notice_days, lp.carry_forward, lp.max_carry_forward, lp.requires_approval, lp.approver, lp.active
FROM public.leave_policies lp CROSS JOIN public.leave_policy_sets s WHERE s.name = 'Default Policy';
COMMENT ON TABLE public.leave_policies IS 'LEGACY: still read by current leave request validation; per-employee rules now live in leave_policy_sets/leave_policy_types.';

CREATE OR REPLACE FUNCTION public.guard_profile_update()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
begin
  if not public.is_hr_or_admin(auth.uid()) then
    new.status := old.status; new.manager_id := old.manager_id; new.department_id := old.department_id;
    new.designation := old.designation; new.employee_code := old.employee_code; new.joining_date := old.joining_date;
    new.location_id := old.location_id; new.employment_type := old.employment_type; new.custom_role_id := old.custom_role_id;
  elsif not public.is_super_admin(auth.uid()) then
    new.custom_role_id := old.custom_role_id;
  end if;
  if new.leave_policy_id is distinct from old.leave_policy_id and auth.uid() is not null
     and not public.can_assign_leave_policy(auth.uid(), new.id) then
    raise exception 'NOT_ALLOWED_LEAVE_POLICY';
  end if;
  return new;
end; $function$;


CREATE TABLE public.payroll_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  month date NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','finalized')),
  gross_salary numeric NOT NULL DEFAULT 0,
  total_deductions numeric NOT NULL DEFAULT 0,
  net_salary numeric NOT NULL DEFAULT 0,
  breakdown jsonb NOT NULL DEFAULT '{}'::jsonb,
  generated_by uuid REFERENCES public.profiles(id),
  generated_at timestamptz NOT NULL DEFAULT now(),
  finalized_by uuid REFERENCES public.profiles(id),
  finalized_at timestamptz,
  UNIQUE (employee_id, month)
);
GRANT SELECT ON public.payroll_records TO authenticated;
GRANT ALL ON public.payroll_records TO service_role;
ALTER TABLE public.payroll_records ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.in_company_scope(_actor uuid, _emp uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.shares_company(_actor,_emp) or not exists (select 1 from public.user_companies where user_id = _emp)
$$;
CREATE OR REPLACE FUNCTION public.can_view_payroll(_actor uuid, _emp uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_actor) or (
    public.has_permission(_actor,'payroll','view') and (
      _actor = _emp or (public.can_view_employee(_actor,_emp) and public.in_company_scope(_actor,_emp))))
$$;
CREATE OR REPLACE FUNCTION public.can_manage_payroll(_actor uuid, _emp uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  select public.is_super_admin(_actor) or (
    _actor <> _emp and public.has_permission(_actor,'payroll','edit')
    and public.can_view_employee(_actor,_emp) and public.in_company_scope(_actor,_emp))
$$;

CREATE POLICY "view permitted payroll" ON public.payroll_records FOR SELECT TO authenticated
  USING (public.can_view_payroll(auth.uid(), employee_id));

CREATE POLICY "payroll viewers read compensation" ON public.employee_compensation FOR SELECT TO authenticated
  USING (public.can_view_payroll(auth.uid(), employee_id));

CREATE OR REPLACE FUNCTION public.compute_payroll(_emp uuid, _month date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
declare
  s public.organization_settings; c public.employee_compensation; p public.profiles;
  _wd int[]; _ms date := date_trunc('month', _month)::date; _me date; _ps date; _today date := (now() at time zone 'Asia/Kolkata')::date;
  _month_working int := 0; _applicable int := 0; _worked numeric := 0; _paid numeric := 0; _unpaid numeric := 0;
  _absent numeric := 0; _hol int := 0; _future int := 0; _excess numeric := 0; _prior_paid numeric := 0; _allow numeric;
  _divisor numeric; _gross numeric; _daily numeric; _base numeric; _ded_unpaid numeric; _other numeric; _net numeric;
  d date; _is_hol boolean; _lv record; _att record; _units numeric;
begin
  _me := (_ms + interval '1 month' - interval '1 day')::date;
  select * into s from public.organization_settings limit 1;
  select * into p from public.profiles where id = _emp;
  if p.id is null then raise exception 'EMPLOYEE_NOT_FOUND'; end if;
  select * into c from public.employee_compensation where employee_id = _emp;
  select array(select unnest(working_days)::int) into _wd from public.leave_policy_sets where id = p.leave_policy_id;
  if _wd is null then _wd := array(select case when x = 0 then 7 else x end from unnest(s.working_days) x); end if;
  _ps := greatest(_ms, coalesce(p.joining_date, _ms));
  _gross := coalesce(c.basic_salary,0) + coalesce(c.allowances,0);
  _allow := c.paid_leave_allowance;

  for d in select g::date from generate_series(_ms, _me, interval '1 day') g loop
    _is_hol := exists (select 1 from public.holidays h where h.active and h.mandatory and h.holiday_date = d
                 and (h.location_id is null or h.location_id = p.location_id));
    if not (extract(isodow from d)::int = any(_wd)) then continue; end if;
    if _is_hol then _hol := _hol + 1; continue; end if;
    _month_working := _month_working + 1;
    if d < _ps then continue; end if;
    _applicable := _applicable + 1;

    select l.id, l.half_day, coalesce(t.is_paid, lp.is_paid, true) is_paid into _lv
      from public.leave_requests l
      left join public.leave_policy_types t on t.policy_id = p.leave_policy_id and t.base_type = l.leave_type
      left join public.leave_policies lp on lp.leave_type = l.leave_type
      where l.employee_id = _emp and l.status = 'APPROVED' and d between l.start_date and l.end_date limit 1;
    select a.id, a.day_status into _att from public.attendance a where a.employee_id = _emp and a.attendance_date = d;

    if _lv.id is not null then
      _units := case when _lv.half_day then 0.5 else 1 end;
      if _lv.is_paid then _paid := _paid + _units; else _unpaid := _unpaid + _units; end if;
      if _units = 0.5 then
        if _att.id is not null then _worked := _worked + 0.5; elsif d < _today then _absent := _absent + 0.5; end if;
      end if;
    elsif _att.id is not null then
      if _att.day_status = 'half_day' then _worked := _worked + 0.5; _absent := _absent + 0.5;
      else _worked := _worked + 1; end if;
    elsif d < _today then _absent := _absent + 1;
    else _future := _future + 1;
    end if;
  end loop;

  if _allow is not null and _paid > 0 then
    select coalesce(sum(case when l.half_day then 0.5 else
      (select count(*) from generate_series(greatest(l.start_date, date_trunc('year',_ms)::date), least(l.end_date, _ms - 1), interval '1 day') g
        where extract(isodow from g)::int = any(_wd)) end),0) into _prior_paid
    from public.leave_requests l
    left join public.leave_policy_types t on t.policy_id = p.leave_policy_id and t.base_type = l.leave_type
    left join public.leave_policies lp on lp.leave_type = l.leave_type
    where l.employee_id = _emp and l.status = 'APPROVED' and coalesce(t.is_paid, lp.is_paid, true)
      and l.start_date < _ms and l.end_date >= date_trunc('year',_ms)::date;
    _excess := greatest(0, _paid - greatest(0, _allow - _prior_paid));
    _paid := _paid - _excess; _unpaid := _unpaid + _excess;
  end if;

  _divisor := case s.salary_divisor_mode when 'fixed' then s.salary_fixed_divisor
    when 'calendar' then extract(day from _me) else greatest(_month_working,1) end;
  _daily := round(_gross / nullif(_divisor,0), 2);
  if _ps > _me then _base := 0;
  elsif _ps = _ms then _base := _gross;
  else _base := least(_gross, round(_daily * case when s.salary_divisor_mode = 'calendar' then (_me - _ps + 1) else _applicable end, 2));
  end if;
  _ded_unpaid := round(coalesce(_daily,0) * (_unpaid + _absent), 2);
  _other := case when _base = 0 then 0 else coalesce(c.deductions,0) end;
  _net := greatest(0, round(_base - _ded_unpaid - _other, 2));

  return jsonb_build_object(
    'employee_id', _emp, 'full_name', p.full_name, 'month', _ms, 'period_start', _ps, 'period_end', _me,
    'joining_date', p.joining_date, 'leave_policy_id', p.leave_policy_id, 'working_weekdays', _wd,
    'basic_salary', coalesce(c.basic_salary,0), 'allowances', coalesce(c.allowances,0), 'gross_salary', _gross,
    'month_working_days', _month_working, 'applicable_working_days', _applicable, 'holidays', _hol,
    'days_worked', _worked, 'paid_leave_days', _paid, 'unpaid_leave_days', _unpaid, 'paid_leave_over_allowance', _excess,
    'absent_days', _absent, 'upcoming_days', _future, 'paid_leave_allowance', _allow, 'paid_leave_used_before', _prior_paid,
    'divisor_mode', s.salary_divisor_mode, 'divisor', _divisor, 'daily_salary', coalesce(_daily,0),
    'prorated_base', _base, 'unpaid_deduction', _ded_unpaid, 'other_deductions', _other,
    'total_deductions', _ded_unpaid + _other, 'net_salary', _net, 'currency', s.currency,
    'has_salary', c.employee_id is not null);
end; $$;
REVOKE EXECUTE ON FUNCTION public.compute_payroll(uuid, date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.generate_payroll(_emp uuid, _month date)
RETURNS public.payroll_records LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
declare b jsonb; r public.payroll_records; _ms date := date_trunc('month', _month)::date;
begin
  if not public.can_manage_payroll(auth.uid(), _emp) then raise exception 'NOT_ALLOWED'; end if;
  if exists (select 1 from public.payroll_records where employee_id = _emp and month = _ms and status = 'finalized') then
    raise exception 'PAYROLL_FINALIZED';
  end if;
  b := public.compute_payroll(_emp, _ms);
  insert into public.payroll_records (employee_id, month, status, gross_salary, total_deductions, net_salary, breakdown, generated_by, generated_at)
  values (_emp, _ms, 'draft', (b->>'prorated_base')::numeric, (b->>'total_deductions')::numeric, (b->>'net_salary')::numeric, b, auth.uid(), now())
  on conflict (employee_id, month) do update set gross_salary = excluded.gross_salary, total_deductions = excluded.total_deductions,
    net_salary = excluded.net_salary, breakdown = excluded.breakdown, generated_by = excluded.generated_by, generated_at = now()
  returning * into r;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (auth.uid(), 'PAYROLL_GENERATED', 'payroll_records', r.id, jsonb_build_object('employee_id', _emp, 'month', _ms));
  return r;
end; $$;

CREATE OR REPLACE FUNCTION public.set_payroll_status(_id uuid, _status text)
RETURNS public.payroll_records LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
declare r public.payroll_records;
begin
  select * into r from public.payroll_records where id = _id;
  if r.id is null or not public.can_manage_payroll(auth.uid(), r.employee_id) then raise exception 'NOT_ALLOWED'; end if;
  if _status not in ('draft','finalized') then raise exception 'INVALID_STATUS'; end if;
  if _status = 'draft' and not public.is_super_admin(auth.uid()) then raise exception 'NOT_ALLOWED'; end if;
  update public.payroll_records set status = _status,
    finalized_by = case when _status = 'finalized' then auth.uid() end,
    finalized_at = case when _status = 'finalized' then now() end
  where id = _id returning * into r;
  insert into public.audit_logs (actor_id, action, entity, entity_id, details)
  values (auth.uid(), 'PAYROLL_' || upper(_status), 'payroll_records', r.id, null);
  return r;
end; $$;
REVOKE EXECUTE ON FUNCTION public.generate_payroll(uuid, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.set_payroll_status(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.generate_payroll(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_payroll_status(uuid, text) TO authenticated;

