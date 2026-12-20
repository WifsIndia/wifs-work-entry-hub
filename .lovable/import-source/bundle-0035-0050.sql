-- ===== Companies: internal vs partner =====
ALTER TABLE public.companies ADD COLUMN kind text NOT NULL DEFAULT 'internal', ADD COLUMN partner_type text;
ALTER TABLE public.companies ADD CONSTRAINT companies_kind_check CHECK (kind IN ('internal','partner'));
ALTER TABLE public.companies ADD CONSTRAINT companies_partner_type_check CHECK (partner_type IS NULL OR partner_type IN ('INSURER','MUTUAL_FUND_HOUSE','BANK','NBFC'));
UPDATE public.companies SET kind='partner', partner_type='INSURER' WHERE name IN ('Bajaj Life','Care Health','ManipalCigna','IndusInd','LIC');
UPDATE public.companies SET kind='partner', partner_type='MUTUAL_FUND_HOUSE' WHERE name='NJ';
UPDATE public.companies SET name='IndusInd General' WHERE name='IndusInd';
UPDATE public.companies SET name='LIC of India' WHERE name='LIC';
UPDATE public.companies SET name='NJ Mutual Fund' WHERE name='NJ';
CREATE POLICY "partner companies readable" ON public.companies FOR SELECT TO authenticated USING (kind = 'partner');
CREATE POLICY "admins manage partner companies" ON public.companies FOR ALL TO authenticated
  USING (public.is_admin(auth.uid()) AND kind = 'partner') WITH CHECK (public.is_admin(auth.uid()) AND kind = 'partner');

-- ===== Helper role checks =====
CREATE OR REPLACE FUNCTION public.wifs_is_cm(_u uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$ SELECT _u IS NOT NULL AND public.has_role(_u, 'company_manager') AND NOT public.is_admin(_u) $$;
CREATE OR REPLACE FUNCTION public.wifs_uses_hierarchy(_u uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$ SELECT NOT (public.has_role(_u,'ado') OR public.has_role(_u,'agent')) OR public.has_role(_u,'manager') OR public.has_role(_u,'hr') $$;

-- ===== Categories / products =====
CREATE TABLE public.product_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE CHECK (code ~ '^[A-Z][A-Z0-9_]{1,40}$'),
  name text NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 80),
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.partner_company_categories (
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  category_id uuid NOT NULL REFERENCES public.product_categories(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (company_id, category_id)
);
CREATE INDEX partner_company_categories_category_idx ON public.partner_company_categories(category_id);
CREATE TABLE public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category_id uuid NOT NULL REFERENCES public.product_categories(id) ON DELETE RESTRICT,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 120),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX products_unique_name ON public.products(company_id, category_id, lower(name));
CREATE INDEX products_category_idx ON public.products(category_id);
GRANT SELECT ON public.product_categories, public.partner_company_categories, public.products TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.product_categories, public.partner_company_categories, public.products TO authenticated;
GRANT ALL ON public.product_categories, public.partner_company_categories, public.products TO service_role;
ALTER TABLE public.product_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.partner_company_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
CREATE POLICY "read categories" ON public.product_categories FOR SELECT TO authenticated USING (true);
CREATE POLICY "admins manage categories" ON public.product_categories FOR ALL TO authenticated USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
CREATE POLICY "read partner categories" ON public.partner_company_categories FOR SELECT TO authenticated USING (true);
CREATE POLICY "admins manage partner categories" ON public.partner_company_categories FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()) AND EXISTS (SELECT 1 FROM public.companies c WHERE c.id = company_id AND c.kind = 'partner'));
CREATE POLICY "read products" ON public.products FOR SELECT TO authenticated USING (true);
CREATE POLICY "admins manage products" ON public.products FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()) AND EXISTS (SELECT 1 FROM public.companies c WHERE c.id = company_id AND c.kind = 'partner'));
CREATE TRIGGER products_updated_at BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

INSERT INTO public.product_categories (code, name, sort_order) VALUES
  ('HEALTH_INSURANCE','Health Insurance',1), ('LIFE_INSURANCE','Life Insurance',2),
  ('GENERAL_INSURANCE','General Insurance',3), ('MUTUAL_FUNDS','Mutual Funds',4), ('LOANS','Loans',5);
INSERT INTO public.partner_company_categories (company_id, category_id)
SELECT c.id, pc.id FROM public.companies c JOIN public.product_categories pc ON
  (c.name IN ('Care Health','ManipalCigna') AND pc.code='HEALTH_INSURANCE') OR
  (c.name IN ('Bajaj Life','LIC of India') AND pc.code='LIFE_INSURANCE') OR
  (c.name = 'IndusInd General' AND pc.code='GENERAL_INSURANCE') OR
  (c.name = 'NJ Mutual Fund' AND pc.code='MUTUAL_FUNDS')
WHERE c.kind = 'partner';

-- ===== Company Manager links (separate from staff company links) =====
CREATE TABLE public.company_manager_companies (
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, company_id)
);
CREATE INDEX company_manager_companies_company_idx ON public.company_manager_companies(company_id);
GRANT SELECT, INSERT, DELETE ON public.company_manager_companies TO authenticated;
GRANT ALL ON public.company_manager_companies TO service_role;
ALTER TABLE public.company_manager_companies ENABLE ROW LEVEL SECURITY;
CREATE POLICY "read cm links" ON public.company_manager_companies FOR SELECT TO authenticated USING (public.is_admin(auth.uid()) OR user_id = auth.uid());
CREATE POLICY "admins add cm links" ON public.company_manager_companies FOR INSERT TO authenticated
  WITH CHECK (public.is_admin(auth.uid()) AND EXISTS (SELECT 1 FROM public.companies c WHERE c.id = company_id AND c.kind = 'partner'));
CREATE POLICY "admins remove cm links" ON public.company_manager_companies FOR DELETE TO authenticated USING (public.is_admin(auth.uid()));

CREATE OR REPLACE FUNCTION public.wifs_cm_company(_u uuid, _company uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$ SELECT public.wifs_is_cm(_u) AND EXISTS (SELECT 1 FROM public.company_manager_companies m WHERE m.user_id = _u AND m.company_id = _company) $$;

-- ===== Partner codes =====
CREATE TABLE public.partner_codes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE RESTRICT,
  agent_code text NOT NULL CHECK (char_length(trim(agent_code)) BETWEEN 1 AND 60),
  status text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','INACTIVE','PENDING')),
  ado_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  start_date date NOT NULL DEFAULT current_date,
  end_date date,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ado_id IS NULL OR ado_id <> user_id),
  CHECK (end_date IS NULL OR end_date >= start_date)
);
CREATE UNIQUE INDEX partner_codes_code_unique ON public.partner_codes(company_id, lower(trim(agent_code))) WHERE end_date IS NULL;
CREATE UNIQUE INDEX partner_codes_current_unique ON public.partner_codes(user_id, company_id) WHERE end_date IS NULL;
CREATE INDEX partner_codes_ado_idx ON public.partner_codes(ado_id);
CREATE INDEX partner_codes_company_idx ON public.partner_codes(company_id);
GRANT SELECT ON public.partner_codes TO authenticated;
GRANT ALL ON public.partner_codes TO service_role;
ALTER TABLE public.partner_codes ENABLE ROW LEVEL SECURITY;
CREATE POLICY "read partner codes" ON public.partner_codes FOR SELECT TO authenticated
  USING (public.is_admin(auth.uid()) OR user_id = auth.uid() OR ado_id = auth.uid() OR public.wifs_cm_company(auth.uid(), company_id));
CREATE TRIGGER partner_codes_updated_at BEFORE UPDATE ON public.partner_codes FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.wifs_save_partner_code(_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE
  _uid uuid := auth.uid(); _id uuid := nullif(_payload->>'id','')::uuid; _old public.partner_codes;
  _user uuid := nullif(_payload->>'user_id','')::uuid; _company uuid := nullif(_payload->>'company_id','')::uuid;
  _code text := trim(coalesce(_payload->>'agent_code','')); _status text := upper(coalesce(nullif(_payload->>'status',''),'ACTIVE'));
  _ado uuid := nullif(_payload->>'ado_id','')::uuid; _new uuid; _warning text := NULL;
BEGIN
  IF _uid IS NULL OR NOT public.is_admin(_uid) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _id IS NOT NULL THEN
    SELECT * INTO _old FROM public.partner_codes WHERE id = _id AND end_date IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'CODE_NOT_FOUND'; END IF;
    _user := _old.user_id; _company := _old.company_id;
  END IF;
  IF _user IS NULL OR _company IS NULL OR _code = '' THEN RAISE EXCEPTION 'CODE_REQUIRED'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.companies WHERE id = _company AND kind = 'partner') THEN RAISE EXCEPTION 'NOT_PARTNER'; END IF;
  IF _status NOT IN ('ACTIVE','INACTIVE','PENDING') THEN RAISE EXCEPTION 'CODE_REQUIRED'; END IF;
  IF _ado IS NOT NULL THEN
    IF _ado = _user THEN RAISE EXCEPTION 'ADO_SELF'; END IF;
    IF NOT public.has_role(_ado, 'ado') THEN RAISE EXCEPTION 'ADO_ROLE_REQUIRED'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.partner_codes WHERE user_id = _ado AND company_id = _company AND end_date IS NULL AND status = 'ACTIVE') THEN
      _warning := 'ADO_HAS_NO_CODE';
    END IF;
  END IF;
  BEGIN
    IF _id IS NULL THEN
      IF EXISTS (SELECT 1 FROM public.partner_codes WHERE user_id = _user AND company_id = _company AND end_date IS NULL) THEN RAISE EXCEPTION 'CODE_EXISTS'; END IF;
      INSERT INTO public.partner_codes(user_id, company_id, agent_code, status, ado_id, created_by)
      VALUES (_user, _company, _code, _status, _ado, _uid) RETURNING id INTO _new;
    ELSIF _old.ado_id IS DISTINCT FROM _ado THEN
      -- ADO change: keep the old row as history with an end date.
      UPDATE public.partner_codes SET end_date = greatest(current_date, start_date) WHERE id = _id;
      INSERT INTO public.partner_codes(user_id, company_id, agent_code, status, ado_id, created_by, start_date)
      VALUES (_user, _company, _code, _status, _ado, _uid, greatest(current_date, _old.start_date)) RETURNING id INTO _new;
    ELSE
      UPDATE public.partner_codes SET agent_code = _code, status = _status WHERE id = _id;
      _new := _id;
    END IF;
  EXCEPTION WHEN unique_violation THEN RAISE EXCEPTION 'DUPLICATE_AGENT_CODE';
  END;
  INSERT INTO public.audit_logs(actor_id, action, entity, entity_id, details)
  VALUES (_uid, CASE WHEN _id IS NULL THEN 'partner_code.create' ELSE 'partner_code.update' END, 'partner_codes', _new,
    jsonb_build_object('user_id', _user, 'company_id', _company, 'agent_code', _code, 'status', _status, 'ado_id', _ado, 'previous_ado_id', _old.ado_id));
  RETURN jsonb_build_object('id', _new, 'warning', _warning);
END; $$;

CREATE OR REPLACE FUNCTION public.wifs_end_partner_code(_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin(auth.uid()) THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  UPDATE public.partner_codes SET end_date = greatest(current_date, start_date), status = 'INACTIVE' WHERE id = _id AND end_date IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'CODE_NOT_FOUND'; END IF;
  INSERT INTO public.audit_logs(actor_id, action, entity, entity_id) VALUES (auth.uid(), 'partner_code.end', 'partner_codes', _id);
END; $$;

-- ===== Leads: category / company / product =====
ALTER TABLE public.leads ADD COLUMN category_id uuid REFERENCES public.product_categories(id) ON DELETE RESTRICT,
  ADD COLUMN partner_company_id uuid REFERENCES public.companies(id) ON DELETE RESTRICT,
  ADD COLUMN product_id uuid REFERENCES public.products(id) ON DELETE RESTRICT;
CREATE INDEX leads_category_idx ON public.leads(category_id);
CREATE INDEX leads_partner_company_idx ON public.leads(partner_company_id);
CREATE INDEX leads_product_idx ON public.leads(product_id);
UPDATE public.leads l SET category_id = pc.id FROM public.product_categories pc WHERE pc.code = l.product_interest AND l.category_id IS NULL;
ALTER TABLE public.leads DROP CONSTRAINT leads_product_interest_valid;
COMMENT ON COLUMN public.leads.product_interest IS 'DEPRECATED: replaced by category_id; kept in sync automatically from the category code';

CREATE OR REPLACE FUNCTION public.wifs_lead_product_sync() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE _cat public.product_categories; _prod public.products;
BEGIN
  IF NEW.category_id IS NULL AND NEW.product_interest IS NOT NULL THEN
    SELECT id INTO NEW.category_id FROM public.product_categories WHERE code = NEW.product_interest;
  END IF;
  SELECT * INTO _cat FROM public.product_categories WHERE id = NEW.category_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'CATEGORY_REQUIRED'; END IF;
  IF NOT _cat.active AND (TG_OP = 'INSERT' OR NEW.category_id IS DISTINCT FROM OLD.category_id) THEN RAISE EXCEPTION 'INACTIVE_CHOICE'; END IF;
  NEW.product_interest := _cat.code;
  IF NEW.partner_company_id IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.partner_company_id IS DISTINCT FROM OLD.partner_company_id OR NEW.category_id IS DISTINCT FROM OLD.category_id) THEN
    IF NOT EXISTS (SELECT 1 FROM public.companies c JOIN public.partner_company_categories x ON x.company_id = c.id
                   WHERE c.id = NEW.partner_company_id AND c.kind = 'partner' AND c.active AND x.category_id = NEW.category_id) THEN
      RAISE EXCEPTION 'INVALID_PRODUCT_CHOICE';
    END IF;
  END IF;
  IF NEW.product_id IS NOT NULL THEN
    IF NEW.partner_company_id IS NULL THEN RAISE EXCEPTION 'INVALID_PRODUCT_CHOICE'; END IF;
    SELECT * INTO _prod FROM public.products WHERE id = NEW.product_id;
    IF _prod.category_id <> NEW.category_id OR _prod.company_id <> NEW.partner_company_id THEN RAISE EXCEPTION 'INVALID_PRODUCT_CHOICE'; END IF;
    IF NOT _prod.active AND (TG_OP = 'INSERT' OR NEW.product_id IS DISTINCT FROM OLD.product_id) THEN RAISE EXCEPTION 'INACTIVE_CHOICE'; END IF;
  END IF;
  RETURN NEW;
END; $$;
CREATE TRIGGER leads_product_sync BEFORE INSERT OR UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.wifs_lead_product_sync();

-- create lead: store category / company / product
CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
DECLARE _customer uuid := nullif(_payload->>'customer_id','')::uuid; _lead uuid := gen_random_uuid(); _assignees uuid[];
BEGIN
 IF auth.uid() IS NULL OR public.wifs_is_cm(auth.uid()) OR NOT public.has_permission(auth.uid(),'leads','view') OR NOT public.has_permission(auth.uid(),'leads','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
 IF _customer IS NOT NULL AND _payload->'customer' IS NOT NULL AND _payload->'customer'<>'null'::jsonb THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 IF _customer IS NULL THEN IF _payload->'customer' IS NULL OR _payload->'customer'='null'::jsonb THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
 IF nullif(_payload->'customer'->>'id','') IS NOT NULL THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
 _customer := public.wifs_save_customer(_payload->'customer'); END IF;
 INSERT INTO public.leads(id,customer_id,product_interest,category_id,partner_company_id,product_id,status,owner_id,referral_id,lead_source,next_follow_up,next_action,notes,created_by)
 VALUES(_lead,_customer,nullif(_payload->>'product_interest',''),nullif(_payload->>'category_id','')::uuid,nullif(_payload->>'partner_company_id','')::uuid,nullif(_payload->>'product_id','')::uuid,
   coalesce(_payload->>'status','NEW'),(_payload->>'owner_id')::uuid,nullif(_payload->>'referral_id','')::uuid,nullif(_payload->>'lead_source',''),nullif(_payload->>'next_follow_up','')::date,nullif(trim(coalesce(_payload->>'next_action','')),''),nullif(_payload->>'notes',''),auth.uid());
 SELECT coalesce(array_agg(x.value::uuid), '{}'::uuid[]) INTO _assignees FROM jsonb_array_elements_text(coalesce(_payload->'assignee_ids','[]'::jsonb)) x(value);
 IF cardinality(_assignees) > 0 THEN
   PERFORM public.wifs_set_lead_assignees(_lead, array_prepend((_payload->>'owner_id')::uuid, _assignees));
 END IF;
 RETURN _lead;
END; $function$;

-- ===== Visibility =====
CREATE OR REPLACE FUNCTION public.wifs_lead_visible(_viewer uuid, _lead uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL AND (
    public.is_admin(_viewer)
    OR (public.wifs_is_cm(_viewer) AND EXISTS (
      SELECT 1 FROM public.leads l JOIN public.company_manager_companies m ON m.company_id = l.partner_company_id AND m.user_id = _viewer
      WHERE l.id = _lead))
    OR (NOT public.wifs_is_cm(_viewer) AND EXISTS (
      SELECT 1 FROM (
        SELECT l.owner_id AS uid FROM public.leads l WHERE l.id = _lead
        UNION
        SELECT a.user_id FROM public.lead_assignees a WHERE a.lead_id = _lead
      ) x
      WHERE x.uid = _viewer
        OR (public.wifs_uses_hierarchy(_viewer) AND public.is_in_hierarchy(_viewer, x.uid))
        OR EXISTS (SELECT 1 FROM public.partner_codes pc JOIN public.leads l ON l.id = _lead
                   WHERE pc.user_id = x.uid AND pc.ado_id = _viewer AND pc.end_date IS NULL AND pc.status = 'ACTIVE'
                     AND (l.partner_company_id IS NULL OR pc.company_id = l.partner_company_id))
    ))
  );
$function$;

CREATE OR REPLACE FUNCTION public.wifs_customer_visible(_viewer uuid, _customer uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _viewer IS NOT NULL AND NOT public.wifs_is_cm(_viewer) AND (
    public.is_admin(_viewer)
    OR EXISTS (SELECT 1 FROM public.customers c WHERE c.id = _customer
      AND (c.created_by = _viewer OR (c.created_by IS NOT NULL AND public.wifs_uses_hierarchy(_viewer) AND public.is_in_hierarchy(_viewer, c.created_by))))
    OR EXISTS (SELECT 1 FROM public.leads l WHERE l.customer_id = _customer AND public.wifs_lead_visible(_viewer, l.id))
  );
$function$;

-- Company Manager: only name, mobile, city of customers on their visible leads
CREATE OR REPLACE FUNCTION public.wifs_cm_customers()
 RETURNS TABLE(id uuid, customer_code text, full_name text, primary_mobile text, city text)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT c.id, c.customer_code, c.full_name, c.primary_mobile, c.city FROM public.customers c
  WHERE public.wifs_is_cm(auth.uid()) AND public.has_permission(auth.uid(), 'leads', 'view')
    AND EXISTS (SELECT 1 FROM public.leads l WHERE l.customer_id = c.id AND public.wifs_lead_visible(auth.uid(), l.id));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_cm_customers() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_cm_customers() TO authenticated;

-- Company Managers never own leads and cannot assign
CREATE OR REPLACE FUNCTION public.wifs_can_own_lead(_actor uuid, _owner uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT _actor IS NOT NULL AND NOT public.wifs_is_cm(_actor) AND NOT public.wifs_is_cm(_owner) AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = _owner AND p.status = 'active' AND p.deleted_at IS NULL
      AND public.has_permission(p.id, 'leads', 'view')
      AND (p.id = _actor OR public.is_super_admin(_actor)
        OR (public.can_view_employee(_actor, p.id) AND public.in_company_scope(_actor, p.id))));
$function$;

CREATE OR REPLACE FUNCTION public.wifs_business_people()
 RETURNS TABLE(id uuid, full_name text, status employee_status, assignable boolean, referrable boolean, employee_code text, designation text, department text, manager_name text, can_follow_up boolean)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT p.id, p.full_name, p.status,
    public.wifs_can_own_lead(auth.uid(), p.id),
    NOT public.wifs_is_cm(auth.uid()) AND public.wifs_can_refer(auth.uid(), p.id),
    CASE WHEN public.wifs_is_cm(auth.uid()) THEN NULL ELSE p.employee_code END,
    CASE WHEN public.wifs_is_cm(auth.uid()) THEN NULL ELSE p.designation END,
    CASE WHEN public.wifs_is_cm(auth.uid()) THEN NULL ELSE d.name END,
    CASE WHEN public.wifs_is_cm(auth.uid()) THEN NULL ELSE m.full_name END,
    public.has_permission(p.id, 'leads', 'create') AND public.has_permission(p.id, 'leads', 'edit')
  FROM public.profiles p
  LEFT JOIN public.departments d ON d.id = p.department_id
  LEFT JOIN public.profiles m ON m.id = p.manager_id
  WHERE auth.uid() IS NOT NULL
    AND public.has_permission(auth.uid(), 'leads', 'view')
    AND p.deleted_at IS NULL
    AND CASE WHEN public.wifs_is_cm(auth.uid()) THEN
      p.id = auth.uid()
      OR EXISTS (SELECT 1 FROM public.partner_codes pc WHERE (pc.user_id = p.id OR pc.ado_id = p.id) AND pc.end_date IS NULL AND public.wifs_cm_company(auth.uid(), pc.company_id))
      OR EXISTS (SELECT 1 FROM public.leads l WHERE l.owner_id = p.id AND public.wifs_lead_visible(auth.uid(), l.id))
      OR EXISTS (SELECT 1 FROM public.lead_assignees a WHERE a.user_id = p.id AND public.wifs_lead_visible(auth.uid(), a.lead_id))
    ELSE
      (p.id = auth.uid() OR public.is_super_admin(auth.uid())
        OR (public.can_view_employee(auth.uid(), p.id) AND public.in_company_scope(auth.uid(), p.id))
        OR public.wifs_can_refer(auth.uid(), p.id))
    END;
$function$;

-- Partner-code directory for Company Managers / ADOs / admins (no phone or email)
CREATE OR REPLACE FUNCTION public.wifs_partner_people()
 RETURNS TABLE(code_id uuid, user_id uuid, full_name text, company_id uuid, company_name text, agent_code text, status text, ado_id uuid, ado_name text, start_date date, end_date date)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT pc.id, pc.user_id, p.full_name, pc.company_id, c.name, pc.agent_code, pc.status, pc.ado_id, a.full_name, pc.start_date, pc.end_date
  FROM public.partner_codes pc
  JOIN public.profiles p ON p.id = pc.user_id
  JOIN public.companies c ON c.id = pc.company_id
  LEFT JOIN public.profiles a ON a.id = pc.ado_id
  WHERE auth.uid() IS NOT NULL AND p.deleted_at IS NULL
    AND (public.is_admin(auth.uid()) OR pc.user_id = auth.uid() OR pc.ado_id = auth.uid() OR public.wifs_cm_company(auth.uid(), pc.company_id));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_partner_people() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_partner_people() TO authenticated;

-- Follow-up actions for Company Managers
CREATE OR REPLACE FUNCTION public.wifs_business_access()
 RETURNS TABLE(record_kind text, id uuid, can_edit boolean, can_delete boolean, can_assign boolean, can_follow_up boolean)
 LANGUAGE sql STABLE SET search_path TO 'public'
AS $function$
  SELECT 'customer'::text, c.id,
    public.can_access_customer(auth.uid(), c.id, 'edit'),
    public.can_access_customer(auth.uid(), c.id, 'delete'), false, false
  FROM public.customers c
  UNION ALL
  SELECT 'lead'::text, l.id,
    public.can_access_lead(auth.uid(), l.id, 'edit'),
    public.can_access_lead(auth.uid(), l.id, 'delete'),
    public.can_access_lead(auth.uid(), l.id, 'approve') AND public.can_access_lead(auth.uid(), l.id, 'edit'),
    (public.has_permission(auth.uid(), 'leads', 'create') AND public.can_access_lead(auth.uid(), l.id, 'edit'))
      OR (public.wifs_is_cm(auth.uid()) AND public.can_access_lead(auth.uid(), l.id, 'view'))
  FROM public.leads l;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_cm_record_follow_up(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE _lead_id uuid := nullif(_payload->>'lead_id','')::uuid; _lead public.leads; _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
BEGIN
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.wifs_is_cm(auth.uid()) OR NOT public.can_access_lead(auth.uid(), _lead_id, 'view') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _outcome <> 'IN_PROGRESS' THEN RAISE EXCEPTION 'CM_OUTCOME_NOT_ALLOWED'; END IF;
  SELECT * INTO _lead FROM public.leads WHERE id = _lead_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _lead.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _type NOT IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER') OR length(_notes) = 0 OR length(_notes) > 5000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  IF _at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'FUTURE_INTERACTION'; END IF;
  IF _next_action IS NULL OR _next IS NULL THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
  IF _next < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
  PERFORM set_config('wifs.lead_event', 'FOLLOW_UP', true);
  INSERT INTO public.lead_activities(lead_id, interaction_type, summary, created_by, interaction_at, outcome, next_action, next_follow_up, closing_notes)
  VALUES (_lead_id, _type, _notes, auth.uid(), _at, 'IN_PROGRESS', _next_action, _next, NULL) RETURNING id INTO _id;
  PERFORM set_config('wifs.lead_activity', _id::text, true);
  UPDATE public.leads SET status = 'IN_PROGRESS', next_action = _next_action, next_follow_up = _next WHERE id = _lead_id;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_activity', '', true);
  RETURN _id;
END; $function$;
REVOKE EXECUTE ON FUNCTION public.wifs_cm_record_follow_up(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_cm_record_follow_up(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.wifs_record_follow_up(_payload jsonb)
 RETURNS uuid LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
DECLARE _lead_id uuid := nullif(_payload->>'lead_id','')::uuid; _lead public.leads; _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
  _closing text := nullif(trim(coalesce(_payload->>'closing_notes','')),'');
BEGIN
  IF public.wifs_is_cm(auth.uid()) THEN RETURN public.wifs_cm_record_follow_up(_payload); END IF;
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.has_permission(auth.uid(),'leads','create') OR NOT public.can_access_lead(auth.uid(), _lead_id, 'edit') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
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
END; $function$;

-- ===== Keep Company Managers out of staff content =====
CREATE OR REPLACE FUNCTION public.wifs_audience_ok(_all_roles boolean, _roles app_role[], _all_companies boolean, _companies uuid[])
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  select auth.uid() is not null and not public.wifs_is_cm(auth.uid()) and (public.is_super_admin(auth.uid()) or (
    (_all_roles or exists (select 1 from public.user_roles where user_id = auth.uid() and role = any(coalesce(_roles,'{}'))))
    and (_all_companies or exists (select 1 from public.user_companies where user_id = auth.uid() and company_id = any(coalesce(_companies,'{}'))))));
$function$;
CREATE OR REPLACE FUNCTION public.can_access_company(_actor uuid, _company uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  select not public.wifs_is_cm(_actor) and (_company is null or public.is_hr_or_admin(_actor) or public.in_company(_actor, _company))
$function$;
CREATE OR REPLACE FUNCTION public.notify_announcement()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
begin
  if new.active and (tg_op = 'INSERT' or not old.active) then
    insert into public.notifications (user_id, title, body, link)
    select p.id, 'New announcement', new.title, '/announcements' from public.profiles p
    where p.status = 'active' and p.deleted_at is null and not public.wifs_is_cm(p.id)
      and (public.is_super_admin(p.id) or (
        (new.all_roles or exists (select 1 from public.user_roles r where r.user_id = p.id and r.role = any(new.target_roles)))
        and (new.all_companies or exists (select 1 from public.user_companies c where c.user_id = p.id and c.company_id = any(new.company_ids)))));
  end if;
  return new;
end; $function$;
CREATE OR REPLACE FUNCTION public.meeting_employee_directory()
 RETURNS TABLE(id uuid, full_name text, email text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT p.id, p.full_name, p.email FROM public.profiles p
  WHERE p.status = 'active' AND p.deleted_at IS NULL AND auth.uid() IS NOT NULL AND NOT public.wifs_is_cm(auth.uid())
  ORDER BY p.full_name, p.email;
$function$;

-- ===== Roles & permissions =====
INSERT INTO public.roles (name, description, base_role, is_system, active)
SELECT 'Company Manager', 'Partner company staff — sees only their company''s leads', 'company_manager', true, true
WHERE NOT EXISTS (SELECT 1 FROM public.roles WHERE base_role = 'company_manager');
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, m.module, true, false, false, false, false FROM public.roles r CROSS JOIN (VALUES ('dashboard'),('notifications'),('leads')) m(module)
WHERE r.base_role = 'company_manager' ON CONFLICT DO NOTHING;
UPDATE public.role_permissions rp SET can_view = true, can_create = true, can_edit = true
FROM public.roles r WHERE r.id = rp.role_id AND r.base_role IN ('agent','ado','manager','employee') AND rp.module IN ('leads','customers');
UPDATE public.role_permissions rp SET can_approve = true
FROM public.roles r WHERE r.id = rp.role_id AND r.base_role = 'manager' AND rp.module = 'leads';
UPDATE public.role_permissions rp SET can_view = true, can_create = true
FROM public.roles r WHERE r.id = rp.role_id AND r.base_role = 'employee' AND rp.module = 'leave';

REVOKE EXECUTE ON FUNCTION public.wifs_save_partner_code(jsonb), public.wifs_end_partner_code(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_save_partner_code(jsonb), public.wifs_end_partner_code(uuid) TO authenticated;

CREATE TABLE public.lead_sources (
  code text PRIMARY KEY,
  label text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE ON public.lead_sources TO authenticated;
GRANT ALL ON public.lead_sources TO service_role;
ALTER TABLE public.lead_sources ENABLE ROW LEVEL SECURITY;
CREATE POLICY lead_sources_read ON public.lead_sources FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'leads', 'view'));
CREATE POLICY lead_sources_admin_manage ON public.lead_sources FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
INSERT INTO public.lead_sources(code, label, sort_order) VALUES
  ('WEBSITE','Website',10),('WHATSAPP','WhatsApp',20),('FACEBOOK','Facebook',30),('INSTAGRAM','Instagram',40),
  ('GOOGLE_ADS','Google Ads',50),('TELEPHONE','Telephone',60),('WALK_IN','Walk-in',70),
  ('AGENT_REFERENCE','Agent Reference',80),('ADO_REFERENCE','ADO Reference',90),
  ('EMPLOYEE_REFERENCE','Employee Reference',100),('EXISTING_CUSTOMER_REFERENCE','Existing Customer Reference',110),
  ('COMPANY_REFERENCE','Company Reference',120),('OTHER','Other',990);
CREATE TABLE public.lead_lost_reasons (
  code text PRIMARY KEY,
  label text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE ON public.lead_lost_reasons TO authenticated;
GRANT ALL ON public.lead_lost_reasons TO service_role;
ALTER TABLE public.lead_lost_reasons ENABLE ROW LEVEL SECURITY;
CREATE POLICY lead_lost_reasons_read ON public.lead_lost_reasons FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'leads', 'view'));
CREATE POLICY lead_lost_reasons_admin_manage ON public.lead_lost_reasons FOR ALL TO authenticated
  USING (public.is_admin(auth.uid())) WITH CHECK (public.is_admin(auth.uid()));
INSERT INTO public.lead_lost_reasons(code, label, sort_order) VALUES
  ('NOT_INTERESTED','Not interested',10),('TOO_EXPENSIVE','Too expensive',20),
  ('ALREADY_INSURED','Already insured',30),('NOT_REACHABLE','Not reachable',40),
  ('WENT_TO_COMPETITOR','Went to competitor',50),('OTHER','Other',990);
ALTER TABLE public.leads
  ADD COLUMN expected_amount numeric(14,2),
  ADD COLUMN requirement text,
  ADD COLUMN lost_reason text,
  ADD COLUMN lost_reason_note text,
  ADD COLUMN converted_amount numeric(14,2),
  ADD COLUMN converted_date date;
ALTER TABLE public.leads ADD CONSTRAINT leads_expected_amount_nonnegative CHECK (expected_amount IS NULL OR expected_amount >= 0);
ALTER TABLE public.leads ADD CONSTRAINT leads_converted_amount_positive CHECK (converted_amount IS NULL OR converted_amount > 0);
ALTER TABLE public.leads ADD CONSTRAINT leads_requirement_length CHECK (requirement IS NULL OR char_length(requirement) <= 1000);
ALTER TABLE public.leads ADD CONSTRAINT leads_lost_reason_note_length CHECK (lost_reason_note IS NULL OR char_length(lost_reason_note) <= 5000);
UPDATE public.leads l SET lead_source = s.code
FROM public.lead_sources s
WHERE l.lead_source IS NOT NULL
  AND (upper(btrim(l.lead_source)) = s.code OR lower(btrim(l.lead_source)) = lower(s.label));
UPDATE public.leads l
SET notes = concat_ws(E'\n', nullif(l.notes, ''), 'Original lead source: ' || btrim(l.lead_source)),
    lead_source = 'OTHER'
WHERE l.lead_source IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM public.lead_sources s WHERE s.code = l.lead_source);
ALTER TABLE public.leads ADD CONSTRAINT leads_source_fk FOREIGN KEY (lead_source) REFERENCES public.lead_sources(code);
ALTER TABLE public.leads ADD CONSTRAINT leads_lost_reason_fk FOREIGN KEY (lost_reason) REFERENCES public.lead_lost_reasons(code);
ALTER TABLE public.leads DROP CONSTRAINT leads_status_check;
UPDATE public.leads SET status = 'FOLLOW_UP' WHERE status = 'IN_PROGRESS';
ALTER TABLE public.leads ADD CONSTRAINT leads_status_check CHECK (status = ANY (ARRAY[
  'NEW','CONTACTED','REQUIREMENT_IDENTIFIED','QUOTATION_SHARED','FOLLOW_UP','NEGOTIATION','CONVERTED','LOST'
]::text[]));
COMMENT ON COLUMN public.leads.product_interest IS 'DEPRECATED: derived automatically from category_id; retained for compatibility.';

CREATE OR REPLACE FUNCTION public.wifs_lead_business_rules()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $function$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status <> 'NEW' THEN
    RAISE EXCEPTION 'NEW_LEAD_STAGE_REQUIRED';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status AND coalesce(current_setting('wifs.lead_event', true), '') <> 'FOLLOW_UP' THEN
    RAISE EXCEPTION 'STAGE_FOLLOW_UP_REQUIRED';
  END IF;
  IF NEW.lead_source IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.lead_source IS DISTINCT FROM OLD.lead_source) THEN
    IF NOT EXISTS (SELECT 1 FROM public.lead_sources s WHERE s.code = NEW.lead_source AND s.active) THEN
      RAISE EXCEPTION 'INVALID_LEAD_SOURCE';
    END IF;
  END IF;
  IF NEW.status = 'CONVERTED' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'CONVERTED') THEN
    IF NEW.partner_company_id IS NULL OR NEW.category_id IS NULL OR NEW.converted_amount IS NULL OR NEW.converted_amount <= 0 OR NEW.converted_date IS NULL THEN
      RAISE EXCEPTION 'CONVERSION_DETAILS_REQUIRED';
    END IF;
  END IF;
  IF NEW.status = 'LOST' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'LOST') THEN
    IF NEW.lost_reason IS NULL THEN RAISE EXCEPTION 'LOST_REASON_REQUIRED'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.lead_lost_reasons r WHERE r.code = NEW.lost_reason AND r.active) THEN
      RAISE EXCEPTION 'INVALID_LOST_REASON';
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'CONVERTED' THEN
    NEW.converted_amount := OLD.converted_amount; NEW.converted_date := OLD.converted_date;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'LOST' THEN
    NEW.lost_reason := OLD.lost_reason; NEW.lost_reason_note := OLD.lost_reason_note;
  END IF;
  IF NEW.status <> 'CONVERTED' THEN NEW.converted_amount := NULL; NEW.converted_date := NULL; END IF;
  IF NEW.status <> 'LOST' THEN NEW.lost_reason := NULL; NEW.lost_reason_note := NULL; END IF;
  RETURN NEW;
END;
$function$;
CREATE TRIGGER leads_business_rules BEFORE INSERT OR UPDATE ON public.leads
FOR EACH ROW EXECUTE FUNCTION public.wifs_lead_business_rules();

CREATE OR REPLACE FUNCTION public.wifs_create_lead(_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SET search_path = public AS $function$
DECLARE
  _customer uuid := nullif(_payload->>'customer_id','')::uuid;
  _lead uuid := gen_random_uuid();
  _assignees uuid[];
BEGIN
  IF auth.uid() IS NULL OR public.wifs_is_cm(auth.uid()) OR NOT public.has_permission(auth.uid(),'leads','view') OR NOT public.has_permission(auth.uid(),'leads','create') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _customer IS NOT NULL AND _payload->'customer' IS NOT NULL AND _payload->'customer'<>'null'::jsonb THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
  IF _customer IS NULL THEN
    IF _payload->'customer' IS NULL OR _payload->'customer'='null'::jsonb THEN RAISE EXCEPTION 'CUSTOMER_REQUIRED'; END IF;
    IF nullif(_payload->'customer'->>'id','') IS NOT NULL THEN RAISE EXCEPTION 'CHOOSE_ONE_CUSTOMER'; END IF;
    _customer := public.wifs_save_customer(_payload->'customer');
  END IF;
  INSERT INTO public.leads(id,customer_id,product_interest,category_id,partner_company_id,product_id,status,owner_id,referral_id,lead_source,next_follow_up,next_action,notes,created_by,expected_amount,requirement)
  VALUES(
    _lead,
    _customer,
    nullif(_payload->>'product_interest',''),
    nullif(_payload->>'category_id','')::uuid,
    nullif(_payload->>'partner_company_id','')::uuid,
    nullif(_payload->>'product_id','')::uuid,
    'NEW',
    (_payload->>'owner_id')::uuid,
    nullif(_payload->>'referral_id','')::uuid,
    nullif(_payload->>'lead_source',''),
    nullif(_payload->>'next_follow_up','')::date,
    nullif(_payload->>'next_action',''),
    nullif(_payload->>'notes',''),
    auth.uid(),
    nullif(_payload->>'expected_amount','')::numeric,
    nullif(_payload->>'requirement','')
  );
  SELECT coalesce(array_agg(x.value::uuid), '{}'::uuid[]) INTO _assignees FROM jsonb_array_elements_text(coalesce(_payload->'assignee_ids','[]'::jsonb)) x(value);
  IF cardinality(_assignees) > 0 THEN
    PERFORM public.wifs_set_lead_assignees(_lead, array_prepend((_payload->>'owner_id')::uuid, _assignees));
  END IF;
  RETURN _lead;
END;
$function$;
GRANT EXECUTE ON FUNCTION public.wifs_create_lead(jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wifs_cm_record_follow_up(_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $function$
DECLARE
  _lead_id uuid := nullif(_payload->>'lead_id','')::uuid;
  _lead public.leads;
  _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
BEGIN
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.wifs_is_cm(auth.uid()) OR NOT public.can_access_lead(auth.uid(), _lead_id, 'view') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _outcome IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'CM_OUTCOME_NOT_ALLOWED'; END IF;
  IF _outcome NOT IN ('NEW','CONTACTED','REQUIREMENT_IDENTIFIED','QUOTATION_SHARED','FOLLOW_UP','NEGOTIATION') THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  SELECT * INTO _lead FROM public.leads WHERE id = _lead_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _lead.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _type NOT IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER') OR length(_notes) = 0 OR length(_notes) > 5000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  IF _at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'FUTURE_INTERACTION'; END IF;
  IF _next_action IS NULL OR _next IS NULL THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
  IF _next < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
  PERFORM set_config('wifs.lead_event', 'FOLLOW_UP', true);
  INSERT INTO public.lead_activities(lead_id, interaction_type, summary, created_by, interaction_at, outcome, next_action, next_follow_up, closing_notes)
  VALUES (_lead_id, _type, _notes, auth.uid(), _at, _outcome, _next_action, _next, NULL) RETURNING id INTO _id;
  PERFORM set_config('wifs.lead_activity', _id::text, true);
  UPDATE public.leads SET status = _outcome, next_action = _next_action, next_follow_up = _next WHERE id = _lead_id;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_activity', '', true);
  RETURN _id;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.wifs_cm_record_follow_up(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_cm_record_follow_up(jsonb) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wifs_record_follow_up(_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SET search_path = public AS $function$
DECLARE
  _lead_id uuid := nullif(_payload->>'lead_id','')::uuid;
  _lead public.leads;
  _id uuid;
  _type text := upper(coalesce(_payload->>'interaction_type',''));
  _outcome text := upper(coalesce(_payload->>'outcome',''));
  _at timestamptz := coalesce(nullif(_payload->>'interaction_at','')::timestamptz, now());
  _notes text := trim(coalesce(_payload->>'summary',''));
  _next_action text := nullif(trim(coalesce(_payload->>'next_action','')),'');
  _next date := nullif(_payload->>'next_follow_up','')::date;
  _closing text := nullif(trim(coalesce(_payload->>'closing_notes','')),'');
  _company uuid := nullif(_payload->>'partner_company_id','')::uuid;
  _converted_amount numeric := nullif(_payload->>'converted_amount','')::numeric;
  _converted_date date := nullif(_payload->>'converted_date','')::date;
  _lost_reason text := nullif(_payload->>'lost_reason','');
  _lost_note text := nullif(trim(coalesce(_payload->>'lost_reason_note','')),'');
BEGIN
  IF public.wifs_is_cm(auth.uid()) THEN RETURN public.wifs_cm_record_follow_up(_payload); END IF;
  IF auth.uid() IS NULL OR _lead_id IS NULL OR NOT public.has_permission(auth.uid(),'leads','create') OR NOT public.can_access_lead(auth.uid(), _lead_id, 'edit') THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT * INTO _lead FROM public.leads WHERE id = _lead_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  IF _lead.status IN ('CONVERTED','LOST') THEN RAISE EXCEPTION 'LEAD_CLOSED'; END IF;
  IF _type NOT IN ('CALL','MEETING','WHATSAPP','EMAIL','OTHER') OR _outcome NOT IN ('NEW','CONTACTED','REQUIREMENT_IDENTIFIED','QUOTATION_SHARED','FOLLOW_UP','NEGOTIATION','CONVERTED','LOST') OR length(_notes) = 0 OR length(_notes) > 5000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  IF _at > now() + interval '5 minutes' THEN RAISE EXCEPTION 'FUTURE_INTERACTION'; END IF;
  IF _outcome NOT IN ('CONVERTED','LOST') THEN
    IF _next_action IS NULL OR _next IS NULL THEN RAISE EXCEPTION 'NEXT_FOLLOW_UP_REQUIRED'; END IF;
    IF _next < public.wifs_business_today() THEN RAISE EXCEPTION 'PAST_FOLLOW_UP'; END IF;
    _closing := NULL;
  ELSE
    _next := NULL;
    _next_action := NULL;
  END IF;
  IF _outcome = 'CONVERTED' THEN
    _company := coalesce(_company, _lead.partner_company_id);
    IF _company IS NULL OR _lead.category_id IS NULL OR _converted_amount IS NULL OR _converted_amount <= 0 OR _converted_date IS NULL THEN RAISE EXCEPTION 'CONVERSION_DETAILS_REQUIRED'; END IF;
    _lost_reason := NULL;
    _lost_note := NULL;
  ELSIF _outcome = 'LOST' THEN
    IF _lost_reason IS NULL THEN RAISE EXCEPTION 'LOST_REASON_REQUIRED'; END IF;
    _converted_amount := NULL;
    _converted_date := NULL;
  ELSE
    _converted_amount := NULL;
    _converted_date := NULL;
    _lost_reason := NULL;
    _lost_note := NULL;
  END IF;
  PERFORM set_config('wifs.lead_event', 'FOLLOW_UP', true);
  INSERT INTO public.lead_activities(lead_id, interaction_type, summary, created_by, interaction_at, outcome, next_action, next_follow_up, closing_notes)
  VALUES (_lead_id, _type, _notes, auth.uid(), _at, _outcome, _next_action, _next, coalesce(_lost_note, _closing)) RETURNING id INTO _id;
  PERFORM set_config('wifs.lead_activity', _id::text, true);
  UPDATE public.leads SET
    status = _outcome,
    next_action = _next_action,
    next_follow_up = _next,
    partner_company_id = CASE WHEN _outcome = 'CONVERTED' THEN _company ELSE partner_company_id END,
    converted_amount = _converted_amount,
    converted_date = _converted_date,
    lost_reason = _lost_reason,
    lost_reason_note = _lost_note
  WHERE id = _lead_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_activity', '', true);
  RETURN _id;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.wifs_record_follow_up(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_record_follow_up(jsonb) TO authenticated, service_role;

ALTER TABLE public.leads ADD COLUMN IF NOT EXISTS converted_owner_id uuid REFERENCES public.profiles(id);
UPDATE public.leads SET converted_owner_id = owner_id WHERE status = 'CONVERTED' AND converted_owner_id IS NULL;

CREATE OR REPLACE FUNCTION public.set_lead_converted_owner() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.status = 'CONVERTED' AND (TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM 'CONVERTED') THEN
    NEW.converted_owner_id := NEW.owner_id;
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.converted_owner_id := CASE WHEN NEW.status = 'CONVERTED' THEN OLD.converted_owner_id ELSE NULL END;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER zz_leads_converted_owner BEFORE INSERT OR UPDATE ON public.leads
FOR EACH ROW EXECUTE FUNCTION public.set_lead_converted_owner();

ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY['dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs','documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links','tutorials','meetings','targets']));
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT id, 'targets', true, base_role::text IN ('super_admin','admin','manager','ado'), base_role::text IN ('super_admin','admin','manager','ado'), false, false
FROM public.roles WHERE base_role IS NOT NULL AND base_role::text <> 'company_manager'
ON CONFLICT DO NOTHING;

CREATE TABLE public.sales_targets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid NOT NULL REFERENCES public.profiles(id),
  period_type text NOT NULL CHECK (period_type IN ('MONTHLY','QUARTERLY','HALF_YEARLY','YEARLY')),
  start_date date NOT NULL,
  end_date date NOT NULL,
  target_conversions integer CHECK (target_conversions IS NULL OR target_conversions >= 0),
  target_amount numeric CHECK (target_amount IS NULL OR target_amount >= 0),
  partner_company_id uuid REFERENCES public.companies(id),
  category_id uuid REFERENCES public.product_categories(id),
  include_team boolean NOT NULL DEFAULT false,
  set_by uuid REFERENCES public.profiles(id),
  notes text,
  status text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','CLOSED')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (end_date >= start_date),
  CHECK (coalesce(target_conversions,0) > 0 OR coalesce(target_amount,0) > 0)
);
CREATE INDEX sales_targets_employee_idx ON public.sales_targets(employee_id, status);
CREATE TABLE public.sales_target_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  target_id uuid NOT NULL REFERENCES public.sales_targets(id),
  actor_id uuid REFERENCES public.profiles(id),
  event text NOT NULL,
  before jsonb,
  after jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX sales_target_history_target_idx ON public.sales_target_history(target_id);
GRANT SELECT, INSERT, UPDATE ON public.sales_targets TO authenticated;
GRANT ALL ON public.sales_targets TO service_role;
GRANT SELECT ON public.sales_target_history TO authenticated;
GRANT ALL ON public.sales_target_history TO service_role;
ALTER TABLE public.sales_targets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_target_history ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.wifs_is_ado_of(_ado uuid, _agent uuid, _company uuid DEFAULT NULL) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.partner_codes pc WHERE pc.ado_id = _ado AND pc.user_id = _agent
    AND pc.status = 'ACTIVE' AND pc.end_date IS NULL AND (_company IS NULL OR pc.company_id = _company));
$$;

CREATE OR REPLACE FUNCTION public.wifs_can_set_target(_actor uuid, _emp uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _actor IS NOT NULL
    AND NOT public.has_role(_actor, 'company_manager')
    AND EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _emp AND role::text IN ('agent','ado','employee','manager'))
    AND (public.is_admin(_actor) OR public.is_super_admin(_actor)
      OR (public.has_role(_actor, 'manager') AND _actor <> _emp AND public.is_in_hierarchy(_actor, _emp))
      OR (public.has_role(_actor, 'ado') AND _actor <> _emp AND public.has_role(_emp, 'agent') AND public.wifs_is_ado_of(_actor, _emp)));
$$;

CREATE OR REPLACE FUNCTION public.wifs_target_visible(_actor uuid, _emp uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _actor IS NOT NULL AND NOT public.has_role(_actor, 'company_manager')
    AND (_actor = _emp OR public.wifs_can_set_target(_actor, _emp));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_is_ado_of(uuid, uuid, uuid) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_can_set_target(uuid, uuid) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_target_visible(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_is_ado_of(uuid, uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_can_set_target(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_target_visible(uuid, uuid) TO authenticated, service_role;

CREATE POLICY "Targets visible to owner and setters" ON public.sales_targets FOR SELECT TO authenticated
  USING (public.wifs_target_visible(auth.uid(), employee_id));
CREATE POLICY "Targets created by allowed setters" ON public.sales_targets FOR INSERT TO authenticated
  WITH CHECK (public.wifs_can_set_target(auth.uid(), employee_id) AND public.has_permission(auth.uid(), 'targets', 'create'));
CREATE POLICY "Targets edited by allowed setters" ON public.sales_targets FOR UPDATE TO authenticated
  USING (public.wifs_can_set_target(auth.uid(), employee_id))
  WITH CHECK (public.wifs_can_set_target(auth.uid(), employee_id) AND public.has_permission(auth.uid(), 'targets', 'edit'));
CREATE POLICY "Target history follows target" ON public.sales_target_history FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.sales_targets t WHERE t.id = target_id AND public.wifs_target_visible(auth.uid(), t.employee_id)));

CREATE OR REPLACE FUNCTION public.guard_sales_target() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.set_by := coalesce(auth.uid(), NEW.set_by);
    NEW.created_at := now();
  ELSE
    NEW.set_by := OLD.set_by; NEW.created_at := OLD.created_at;
  END IF;
  NEW.updated_at := now();
  IF NEW.include_team AND NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = NEW.employee_id AND role::text IN ('ado','manager')) THEN
    NEW.include_team := false;
  END IF;
  IF NEW.partner_company_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.companies WHERE id = NEW.partner_company_id AND kind = 'partner') THEN
    RAISE EXCEPTION 'Choose a partner company';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER sales_targets_guard BEFORE INSERT OR UPDATE ON public.sales_targets FOR EACH ROW EXECUTE FUNCTION public.guard_sales_target();

CREATE OR REPLACE FUNCTION public.log_sales_target_history() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.sales_target_history(target_id, actor_id, event, before, after)
  VALUES (NEW.id, auth.uid(),
    CASE WHEN TG_OP = 'INSERT' THEN 'CREATED'
         WHEN OLD.status <> NEW.status AND NEW.status = 'CLOSED' THEN 'CLOSED'
         WHEN OLD.status <> NEW.status THEN 'REOPENED' ELSE 'EDITED' END,
    CASE WHEN TG_OP = 'UPDATE' THEN to_jsonb(OLD) END, to_jsonb(NEW));
  RETURN NEW;
END $$;
CREATE TRIGGER sales_targets_history AFTER INSERT OR UPDATE ON public.sales_targets FOR EACH ROW EXECUTE FUNCTION public.log_sales_target_history();

CREATE OR REPLACE FUNCTION public.wifs_target_progress()
RETURNS TABLE(target_id uuid, achieved_conversions integer, achieved_amount numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
  IF public.has_role(_uid, 'company_manager') THEN RETURN; END IF;
  RETURN QUERY
  SELECT t.id,
    count(l.id)::integer,
    coalesce(sum(l.converted_amount), 0)::numeric
  FROM public.sales_targets t
  LEFT JOIN public.leads l
    ON l.status = 'CONVERTED'
   AND l.converted_date BETWEEN t.start_date AND t.end_date
   AND (t.partner_company_id IS NULL OR l.partner_company_id = t.partner_company_id)
   AND (t.category_id IS NULL OR l.category_id = t.category_id)
   AND (
     coalesce(l.converted_owner_id, l.owner_id) = t.employee_id
     OR (t.include_team AND (
       (public.has_role(t.employee_id, 'manager') AND public.is_in_hierarchy(t.employee_id, coalesce(l.converted_owner_id, l.owner_id)))
       OR (public.has_role(t.employee_id, 'ado') AND public.wifs_is_ado_of(t.employee_id, coalesce(l.converted_owner_id, l.owner_id), l.partner_company_id))
     ))
   )
  WHERE public.wifs_target_visible(_uid, t.employee_id)
  GROUP BY t.id;
END $$;
REVOKE EXECUTE ON FUNCTION public.wifs_target_progress() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_target_progress() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wifs_target_people()
RETURNS TABLE(id uuid, full_name text, role text, can_set boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
  IF public.has_role(_uid, 'company_manager') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, p.full_name,
    (SELECT ur.role::text FROM public.user_roles ur WHERE ur.user_id = p.id AND ur.role::text IN ('manager','ado','agent','employee')
      ORDER BY array_position(ARRAY['manager','ado','agent','employee'], ur.role::text) LIMIT 1),
    public.wifs_can_set_target(_uid, p.id)
  FROM public.profiles p
  WHERE p.deleted_at IS NULL AND (p.id = _uid OR public.wifs_can_set_target(_uid, p.id))
  ORDER BY p.full_name;
END $$;
REVOKE EXECUTE ON FUNCTION public.wifs_target_people() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_target_people() TO authenticated, service_role;

-- Enforce duplicate-mobile checks even when the customers table is written directly.
-- The normal save RPC may explicitly confirm a visible match; direct table writes cannot.
CREATE OR REPLACE FUNCTION public.guard_customer_mobiles()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  _mobile text := regexp_replace(coalesce(NEW.primary_mobile, ''), '[^0-9]', '', 'g');
  _alternate text := regexp_replace(coalesce(NEW.alternate_mobile, ''), '[^0-9]', '', 'g');
  _number text;
  _duplicate uuid;
BEGIN
  IF TG_OP = 'UPDATE'
    AND _mobile = coalesce(OLD.primary_mobile_normalized, regexp_replace(OLD.primary_mobile, '[^0-9]', '', 'g'))
    AND _alternate = regexp_replace(coalesce(OLD.alternate_mobile, ''), '[^0-9]', '', 'g') THEN
    RETURN NEW;
  END IF;

  FOR _number IN
    SELECT DISTINCT n FROM unnest(ARRAY[_mobile, _alternate]) n WHERE n <> '' ORDER BY n
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(_number, 0));
  END LOOP;

  SELECT c.id INTO _duplicate
  FROM public.customers c
  WHERE (TG_OP = 'INSERT' OR c.id <> OLD.id)
    AND (c.primary_mobile_normalized IN (_mobile, nullif(_alternate, ''))
      OR nullif(regexp_replace(coalesce(c.alternate_mobile, ''), '[^0-9]', '', 'g'), '') IN (_mobile, nullif(_alternate, '')))
  LIMIT 1;

  IF _duplicate IS NOT NULL
    AND coalesce(current_setting('wifs.customer_duplicate_confirmed', true), '') <> 'true' THEN
    RAISE EXCEPTION 'DUPLICATE_MOBILE';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.guard_customer_mobiles() FROM public, anon, authenticated;
CREATE TRIGGER customers_guard_mobiles
BEFORE INSERT OR UPDATE ON public.customers
FOR EACH ROW EXECUTE FUNCTION public.guard_customer_mobiles();

-- Read-only customer audit history, populated only by the trigger below.
CREATE TABLE public.customer_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid NOT NULL,
  customer_code text NOT NULL,
  actor_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  actor_name text,
  action text NOT NULL CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
  old_values jsonb,
  new_values jsonb,
  changed_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.customer_history TO authenticated;
GRANT ALL ON public.customer_history TO service_role;
ALTER TABLE public.customer_history ENABLE ROW LEVEL SECURITY;
CREATE POLICY customer_history_scoped_read ON public.customer_history
FOR SELECT TO authenticated
USING (
  public.is_admin(auth.uid())
  OR (public.has_role(auth.uid(), 'manager') AND public.can_access_customer(auth.uid(), customer_id, 'view'))
);
CREATE INDEX customer_history_customer_idx ON public.customer_history(customer_id, changed_at DESC, id);

CREATE OR REPLACE FUNCTION public.log_customer_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  _old_all jsonb;
  _new_all jsonb;
  _old_changes jsonb;
  _new_changes jsonb;
  _actor_name text;
BEGIN
  SELECT p.full_name INTO _actor_name FROM public.profiles p WHERE p.id = auth.uid();

  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.customer_history(customer_id, customer_code, actor_id, actor_name, action, old_values, new_values)
    VALUES (NEW.id, NEW.customer_code, auth.uid(), _actor_name, 'INSERT', NULL, to_jsonb(NEW) - 'updated_at');
    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    INSERT INTO public.customer_history(customer_id, customer_code, actor_id, actor_name, action, old_values, new_values)
    VALUES (OLD.id, OLD.customer_code, auth.uid(), _actor_name, 'DELETE', to_jsonb(OLD) - 'updated_at', NULL);
    RETURN OLD;
  END IF;

  _old_all := to_jsonb(OLD) - 'updated_at';
  _new_all := to_jsonb(NEW) - 'updated_at';
  SELECT
    coalesce(jsonb_object_agg(o.key, o.value), '{}'::jsonb),
    coalesce(jsonb_object_agg(n.key, n.value), '{}'::jsonb)
  INTO _old_changes, _new_changes
  FROM jsonb_each(_old_all) o
  JOIN jsonb_each(_new_all) n ON n.key = o.key
  WHERE o.value IS DISTINCT FROM n.value;

  IF _old_changes = '{}'::jsonb AND _new_changes = '{}'::jsonb THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.customer_history(customer_id, customer_code, actor_id, actor_name, action, old_values, new_values)
  VALUES (NEW.id, NEW.customer_code, auth.uid(), _actor_name, 'UPDATE', _old_changes, _new_changes);
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.log_customer_history() FROM public, anon, authenticated;
CREATE TRIGGER customers_log_history
AFTER INSERT OR UPDATE OR DELETE ON public.customers
FOR EACH ROW EXECUTE FUNCTION public.log_customer_history();

-- Preserve the existing visible-match warning/confirmation while allowing the
-- trigger to distinguish that reviewed save from an unreviewed direct write.
CREATE OR REPLACE FUNCTION public.wifs_save_customer(_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = public
AS $function$
DECLARE
  _id uuid := nullif(_payload->>'id', '')::uuid;
  _mobile text := regexp_replace(coalesce(_payload->>'primary_mobile', ''), '[^0-9]', '', 'g');
  _alternate text := regexp_replace(coalesce(_payload->>'alternate_mobile', ''), '[^0-9]', '', 'g');
  _action text;
  _number text;
  _dup text;
  _changed boolean := true;
  _old public.customers;
BEGIN
  _action := CASE WHEN _id IS NULL THEN 'create' ELSE 'edit' END;
  IF auth.uid() IS NULL
    OR NOT public.has_permission(auth.uid(), 'customers', 'view')
    OR NOT public.has_permission(auth.uid(), 'customers', _action) THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
  IF length(trim(coalesce(_payload->>'full_name', ''))) = 0
    OR length(_mobile) NOT BETWEEN 6 AND 20
    OR (_alternate <> '' AND length(_alternate) NOT BETWEEN 6 AND 20) THEN
    RAISE EXCEPTION 'INVALID_CUSTOMER';
  END IF;
  FOR _number IN
    SELECT DISTINCT n FROM unnest(ARRAY[_mobile, _alternate]) n WHERE n <> '' ORDER BY n
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended(_number, 0));
  END LOOP;
  IF _id IS NOT NULL THEN
    SELECT * INTO _old FROM public.customers WHERE id = _id;
    IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
    _changed := coalesce(_old.primary_mobile_normalized, regexp_replace(_old.primary_mobile, '[^0-9]', '', 'g')) IS DISTINCT FROM _mobile
      OR regexp_replace(coalesce(_old.alternate_mobile, ''), '[^0-9]', '', 'g') IS DISTINCT FROM _alternate;
  END IF;
  IF _changed THEN
    _dup := public.wifs_mobile_duplicate_state(_mobile, _alternate, _id);
    IF _dup = 'restricted' THEN RAISE EXCEPTION 'DUPLICATE_MOBILE_RESTRICTED'; END IF;
    IF _dup = 'visible' AND NOT coalesce((_payload->>'allow_duplicate')::boolean, false) THEN
      RAISE EXCEPTION 'DUPLICATE_MOBILE';
    END IF;
    IF _dup = 'visible' AND coalesce((_payload->>'allow_duplicate')::boolean, false) THEN
      PERFORM set_config('wifs.customer_duplicate_confirmed', 'true', true);
    END IF;
  END IF;

  IF _id IS NULL THEN
    INSERT INTO public.customers(full_name, primary_mobile, alternate_mobile, email, city, created_by)
    VALUES (
      trim(_payload->>'full_name'), trim(_payload->>'primary_mobile'),
      nullif(trim(_payload->>'alternate_mobile'), ''), nullif(trim(_payload->>'email'), ''),
      nullif(trim(_payload->>'city'), ''), auth.uid()
    ) RETURNING id INTO _id;
  ELSE
    UPDATE public.customers
    SET full_name = trim(_payload->>'full_name'), primary_mobile = trim(_payload->>'primary_mobile'),
      alternate_mobile = nullif(trim(_payload->>'alternate_mobile'), ''),
      email = nullif(trim(_payload->>'email'), ''), city = nullif(trim(_payload->>'city'), '')
    WHERE id = _id;
    IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  END IF;
  PERFORM set_config('wifs.customer_duplicate_confirmed', '', true);
  RETURN _id;
END;
$function$;

-- This is the exact current-record form of the leads UPDATE policy's checks.
CREATE OR REPLACE FUNCTION public.wifs_can_edit_lead(_viewer uuid, _lead uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
  SELECT _viewer IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.leads l
    WHERE l.id = _lead
      AND public.can_access_lead(_viewer, l.id, 'edit')
      AND public.can_access_customer(_viewer, l.customer_id, 'view')
      AND (
        l.owner_id = _viewer
        OR public.is_super_admin(_viewer)
        OR (public.can_view_employee(_viewer, l.owner_id) AND public.in_company_scope(_viewer, l.owner_id))
      )
  );
$function$;
REVOKE EXECUTE ON FUNCTION public.wifs_can_edit_lead(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_can_edit_lead(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wifs_business_access()
RETURNS TABLE(record_kind text, id uuid, can_edit boolean, can_delete boolean, can_assign boolean, can_follow_up boolean)
LANGUAGE sql
STABLE
SET search_path = public
AS $function$
  SELECT 'customer'::text, c.id,
    public.can_access_customer(auth.uid(), c.id, 'edit'),
    public.can_access_customer(auth.uid(), c.id, 'delete'), false, false
  FROM public.customers c
  UNION ALL
  SELECT 'lead'::text, l.id,
    public.wifs_can_edit_lead(auth.uid(), l.id),
    public.can_access_lead(auth.uid(), l.id, 'delete'),
    public.can_access_lead(auth.uid(), l.id, 'approve') AND public.wifs_can_edit_lead(auth.uid(), l.id),
    (public.has_permission(auth.uid(), 'leads', 'create') AND public.can_access_lead(auth.uid(), l.id, 'edit'))
      OR (public.wifs_is_cm(auth.uid()) AND public.can_access_lead(auth.uid(), l.id, 'view'))
  FROM public.leads l;
$function$;

-- Owner changes require a reason supplied by the reassignment RPC, regardless
-- of whether the attempted update came from the app or the table API.
CREATE OR REPLACE FUNCTION public.guard_lead_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
  IF NEW.owner_id IS DISTINCT FROM OLD.owner_id
    AND length(trim(coalesce(current_setting('wifs.lead_reason', true), ''))) = 0 THEN
    RAISE EXCEPTION 'REASSIGN_REASON_REQUIRED';
  END IF;
  NEW.id := OLD.id;
  NEW.lead_code := OLD.lead_code;
  NEW.created_by := OLD.created_by;
  NEW.created_at := OLD.created_at;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.wifs_reassign_lead(_lead uuid, _owner uuid, _reason text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $function$
DECLARE
  _row public.leads;
  _why text := nullif(trim(coalesce(_reason, '')), '');
BEGIN
  IF auth.uid() IS NULL
    OR NOT public.can_access_lead(auth.uid(), _lead, 'approve')
    OR NOT public.wifs_can_edit_lead(auth.uid(), _lead) THEN
    RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED';
  END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'REASSIGN_REASON_REQUIRED'; END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'INVALID_FOLLOW_UP'; END IF;
  SELECT * INTO _row FROM public.leads WHERE id = _lead FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  IF _row.owner_id = _owner THEN RAISE EXCEPTION 'SAME_OWNER'; END IF;
  PERFORM set_config('wifs.lead_event', 'REASSIGN', true);
  PERFORM set_config('wifs.lead_reason', _why, true);
  UPDATE public.leads SET owner_id = _owner WHERE id = _lead;
  IF NOT FOUND THEN RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED'; END IF;
  PERFORM set_config('wifs.lead_event', '', true);
  PERFORM set_config('wifs.lead_reason', '', true);
  RETURN jsonb_build_object('lead_id', _lead, 'notified', _owner <> auth.uid());
END;
$function$;

-- Assigned-user edits preserve the owner. Ownership changes must use the
-- reassignment RPC above, which supplies the required reason and notification.
CREATE OR REPLACE FUNCTION public.wifs_set_lead_assignees(_lead uuid, _users uuid[])
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  _uid uuid := auth.uid();
  _row public.leads;
  _old uuid[];
  _new uuid[];
  _added uuid[];
  _removed uuid[];
  _u uuid;
  _is_new boolean;
  _first uuid;
  _customer text;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}'::uuid[]) INTO _new
  FROM unnest(coalesce(_users, '{}'::uuid[])) x WHERE x IS NOT NULL;
  IF cardinality(_new) = 0 THEN RAISE EXCEPTION 'ASSIGNEE_REQUIRED'; END IF;
  IF cardinality(_new) > 50 THEN RAISE EXCEPTION 'TOO_MANY_ASSIGNEES'; END IF;
  SELECT * INTO _row FROM public.leads WHERE id = _lead FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'NOT_ALLOWED'; END IF;
  SELECT coalesce(array_agg(user_id), '{}'::uuid[]) INTO _old FROM public.lead_assignees WHERE lead_id = _lead;
  _is_new := _row.created_by = _uid AND _row.created_at = now() AND _old <@ ARRAY[_row.owner_id];
  IF NOT _is_new
    AND NOT (public.wifs_can_edit_lead(_uid, _lead) AND public.can_access_lead(_uid, _lead, 'approve')) THEN
    RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED';
  END IF;
  IF NOT _row.owner_id = ANY(_new) THEN RAISE EXCEPTION 'REASSIGN_REASON_REQUIRED'; END IF;
  _first := _row.owner_id;

  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO _added FROM unnest(_new) x WHERE NOT x = ANY(_old);
  SELECT coalesce(array_agg(x), '{}'::uuid[]) INTO _removed FROM unnest(_old) x WHERE NOT x = ANY(_new);
  FOREACH _u IN ARRAY _added LOOP
    IF NOT public.wifs_can_own_lead(_uid, _u) THEN RAISE EXCEPTION 'INVALID_LEAD_OWNER'; END IF;
    IF _u <> _uid AND NOT public.has_permission(_uid, 'business_activity', 'approve') THEN
      RAISE EXCEPTION 'ASSIGN_NOT_ALLOWED';
    END IF;
  END LOOP;

  DELETE FROM public.lead_assignees WHERE lead_id = _lead AND user_id = ANY(_removed) AND user_id <> _first;
  INSERT INTO public.lead_assignees(lead_id, user_id, assigned_by)
  SELECT _lead, x, _uid FROM unnest(_added) x ON CONFLICT DO NOTHING;

  SELECT c.full_name INTO _customer FROM public.customers c WHERE c.id = _row.customer_id;
  INSERT INTO public.notifications(user_id, title, body, link)
  SELECT x, 'Lead assigned to you: ' || _row.lead_code,
    concat_ws(' · ', 'Customer: ' || coalesce(_customer, 'Unavailable'),
      'Product: ' || initcap(replace(lower(_row.product_interest), '_', ' ')),
      'Next action: ' || coalesce(_row.next_action, 'Not set'),
      'Next follow-up: ' || coalesce(to_char(_row.next_follow_up, 'DD Mon YYYY'), 'Not scheduled')),
    '/leads/' || _lead
  FROM unnest(_added) x
  WHERE x <> _uid AND x <> _first;

  RETURN jsonb_build_object('lead_id', _lead, 'owner_id', _first, 'added', to_jsonb(_added), 'removed', to_jsonb(_removed));
END;
$function$;


REVOKE ALL ON TABLE public.customer_history FROM public, anon, authenticated;
GRANT SELECT ON public.customer_history TO authenticated;
GRANT ALL ON public.customer_history TO service_role;
CREATE INDEX customer_history_actor_idx ON public.customer_history(actor_id);


CREATE TABLE public.reporting_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  manager_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  is_primary boolean NOT NULL,
  start_date date NOT NULL DEFAULT current_date,
  end_date date,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  reason text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT reporting_history_reason_not_blank CHECK (length(btrim(reason)) > 0),
  CONSTRAINT reporting_history_dates_valid CHECK (end_date IS NULL OR end_date >= start_date)
);
REVOKE ALL ON TABLE public.reporting_history FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.reporting_history TO authenticated;
GRANT ALL ON TABLE public.reporting_history TO service_role;
ALTER TABLE public.reporting_history ENABLE ROW LEVEL SECURITY;
CREATE POLICY reporting_history_scoped_read ON public.reporting_history
  FOR SELECT TO authenticated
  USING (
    (select public.is_admin((select auth.uid())))
    OR (select public.can_view_employee((select auth.uid()), employee_id))
  );
CREATE INDEX reporting_history_employee_start_idx ON public.reporting_history(employee_id, start_date DESC, created_at DESC);
CREATE INDEX reporting_history_manager_idx ON public.reporting_history(manager_id);
CREATE INDEX reporting_history_actor_idx ON public.reporting_history(created_by);
INSERT INTO public.reporting_history(employee_id, manager_id, is_primary, start_date, created_by, reason)
SELECT source.employee_id, source.manager_id, source.is_primary, source.start_date, NULL,
       'Backfilled from existing reporting relationship'
FROM (
  SELECT em.employee_id, em.manager_id,
         coalesce(p.manager_id = em.manager_id, false) AS is_primary,
         coalesce(em.created_at::date, p.created_at::date, current_date) AS start_date
  FROM public.employee_managers em
  JOIN public.profiles p ON p.id = em.employee_id
  WHERE em.employee_id <> em.manager_id
  UNION ALL
  SELECT p.id, p.manager_id, true, coalesce(p.created_at::date, current_date)
  FROM public.profiles p
  WHERE p.manager_id IS NOT NULL AND p.id <> p.manager_id
    AND NOT EXISTS (SELECT 1 FROM public.employee_managers em WHERE em.employee_id = p.id AND em.manager_id = p.manager_id)
) source;
CREATE UNIQUE INDEX reporting_history_one_active_link_idx
  ON public.reporting_history(employee_id, manager_id) WHERE end_date IS NULL;

CREATE OR REPLACE FUNCTION public.wifs_reporting_role(_user uuid)
RETURNS public.app_role
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT ur.role FROM public.user_roles ur WHERE ur.user_id = _user
  ORDER BY CASE ur.role
    WHEN 'super_admin' THEN 1 WHEN 'admin' THEN 2 WHEN 'hr' THEN 3 WHEN 'manager' THEN 4
    WHEN 'ado' THEN 5 WHEN 'agent' THEN 6 WHEN 'employee' THEN 7 WHEN 'company_manager' THEN 8
  END
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION public.wifs_reporting_role(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wifs_reporting_role_allowed(_employee_role public.app_role, _manager_role public.app_role)
RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path TO 'public' AS $$
  SELECT coalesce(CASE _employee_role
    WHEN 'admin' THEN _manager_role = 'super_admin'
    WHEN 'manager' THEN _manager_role IN ('admin', 'super_admin')
    WHEN 'company_manager' THEN _manager_role IN ('admin', 'super_admin')
    WHEN 'ado' THEN _manager_role IN ('admin', 'super_admin')
    WHEN 'agent' THEN _manager_role = 'ado'
    WHEN 'hr' THEN _manager_role IN ('admin', 'super_admin')
    WHEN 'employee' THEN _manager_role IN ('manager', 'admin')
    ELSE false
  END, false);
$$;
REVOKE ALL ON FUNCTION public.wifs_reporting_role_allowed(public.app_role, public.app_role) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wifs_reporting_would_cycle(_employee uuid, _manager uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  WITH RECURSIVE ancestors(id) AS (
    SELECT _manager
    UNION
    SELECT links.manager_id
    FROM ancestors a
    JOIN (
      SELECT em.employee_id, em.manager_id FROM public.employee_managers em
      UNION
      SELECT p.id, p.manager_id FROM public.profiles p WHERE p.manager_id IS NOT NULL
    ) links ON links.employee_id = a.id
    WHERE links.employee_id <> _employee
  )
  SELECT _employee IS NOT NULL AND _manager IS NOT NULL
    AND EXISTS (SELECT 1 FROM ancestors WHERE id = _employee);
$$;
REVOKE ALL ON FUNCTION public.wifs_reporting_would_cycle(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wifs_reporting_role_after_change(_user uuid, _remove_role public.app_role, _add_role public.app_role)
RETURNS public.app_role
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT candidates.role FROM (
    SELECT ur.role FROM public.user_roles ur
    WHERE ur.user_id = _user AND (_remove_role IS NULL OR ur.role IS DISTINCT FROM _remove_role)
    UNION ALL SELECT _add_role WHERE _add_role IS NOT NULL
  ) candidates
  ORDER BY CASE candidates.role
    WHEN 'super_admin' THEN 1 WHEN 'admin' THEN 2 WHEN 'hr' THEN 3 WHEN 'manager' THEN 4
    WHEN 'ado' THEN 5 WHEN 'agent' THEN 6 WHEN 'employee' THEN 7 WHEN 'company_manager' THEN 8
  END
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION public.wifs_reporting_role_after_change(uuid, public.app_role, public.app_role) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.wifs_guard_reporting_role_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  _user uuid;
  _remove public.app_role;
  _add public.app_role;
  _new_role public.app_role;
BEGIN
  IF coalesce(current_setting('wifs.reporting_role_change', true), '') = 'true'
     AND auth.uid() IS NOT NULL AND public.is_admin(auth.uid()) THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  _user := CASE WHEN TG_OP = 'DELETE' THEN OLD.user_id ELSE NEW.user_id END;
  IF TG_OP IN ('UPDATE', 'DELETE') THEN _remove := OLD.role; END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN _add := NEW.role; END IF;
  _new_role := public.wifs_reporting_role_after_change(_user, _remove, _add);

  IF EXISTS (
    SELECT 1 FROM (
      SELECT em.manager_id FROM public.employee_managers em WHERE em.employee_id = _user
      UNION SELECT p.manager_id FROM public.profiles p WHERE p.id = _user AND p.manager_id IS NOT NULL
    ) links
    WHERE NOT public.wifs_reporting_role_allowed(_new_role, public.wifs_reporting_role(links.manager_id))
  ) OR EXISTS (
    SELECT 1 FROM (
      SELECT em.employee_id FROM public.employee_managers em WHERE em.manager_id = _user
      UNION SELECT p.id FROM public.profiles p WHERE p.manager_id = _user
    ) reports
    WHERE NOT public.wifs_reporting_role_allowed(public.wifs_reporting_role(reports.employee_id), _new_role)
  ) THEN
    RAISE EXCEPTION 'REPORTING_ROLE_CHANGE_CONFLICT';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.wifs_guard_reporting_role_change() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER user_roles_guard_reporting BEFORE INSERT OR UPDATE OR DELETE ON public.user_roles
  FOR EACH ROW EXECUTE FUNCTION public.wifs_guard_reporting_role_change();

CREATE OR REPLACE FUNCTION public.wifs_guard_reporting_profile_manager()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  _actor uuid := auth.uid();
  _reason text := nullif(btrim(coalesce(current_setting('wifs.reporting_change_reason', true), '')), '');
  _employee_role public.app_role;
  _manager_role public.app_role;
BEGIN
  IF NEW.manager_id IS NOT DISTINCT FROM OLD.manager_id THEN RETURN NEW; END IF;
  IF _reason IS NULL THEN RAISE EXCEPTION 'REPORTING_REASON_REQUIRED'; END IF;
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
$$;
REVOKE ALL ON FUNCTION public.wifs_guard_reporting_profile_manager() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER profiles_guard_reporting_manager BEFORE UPDATE OF manager_id ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.wifs_guard_reporting_profile_manager();

CREATE OR REPLACE FUNCTION public.wifs_guard_reporting_link_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  _actor uuid := auth.uid();
  _reason text := nullif(btrim(coalesce(current_setting('wifs.reporting_change_reason', true), '')), '');
  _employee_role public.app_role;
  _manager_role public.app_role;
BEGIN
  IF _reason IS NULL THEN RAISE EXCEPTION 'REPORTING_REASON_REQUIRED'; END IF;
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
$$;
REVOKE ALL ON FUNCTION public.wifs_guard_reporting_link_change() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER employee_managers_guard_reporting BEFORE INSERT OR DELETE ON public.employee_managers
  FOR EACH ROW EXECUTE FUNCTION public.wifs_guard_reporting_link_change();

DROP POLICY IF EXISTS "admins add manager links" ON public.employee_managers;
DROP POLICY IF EXISTS "admins remove manager links" ON public.employee_managers;
REVOKE ALL ON TABLE public.employee_managers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.employee_managers TO authenticated;
GRANT ALL ON TABLE public.employee_managers TO service_role;

CREATE OR REPLACE FUNCTION public.wifs_update_user_reporting(
  _employee uuid,
  _manager_ids uuid[],
  _reason text,
  _new_role public.app_role DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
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
  IF _reporting_changed AND _why IS NULL THEN RAISE EXCEPTION 'REPORTING_REASON_REQUIRED'; END IF;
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
  IF _reporting_changed THEN PERFORM set_config('wifs.reporting_change_reason', _why, true); END IF;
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
$$;
REVOKE ALL ON FUNCTION public.wifs_update_user_reporting(uuid, uuid[], text, public.app_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_update_user_reporting(uuid, uuid[], text, public.app_role) TO authenticated;

CREATE TABLE public.support_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subject_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  helper_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  is_primary boolean NOT NULL DEFAULT false,
  start_date date NOT NULL DEFAULT current_date,
  end_date date,
  created_by uuid NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT support_assignments_not_self CHECK (subject_id <> helper_id),
  CONSTRAINT support_assignments_reason_not_blank CHECK (length(btrim(reason)) > 0),
  CONSTRAINT support_assignments_dates_valid CHECK (end_date IS NULL OR end_date >= start_date)
);
GRANT SELECT, INSERT, UPDATE ON TABLE public.support_assignments TO authenticated;
GRANT ALL ON TABLE public.support_assignments TO service_role;
ALTER TABLE public.support_assignments ENABLE ROW LEVEL SECURITY;
CREATE POLICY support_assignments_scoped_read ON public.support_assignments
  FOR SELECT TO authenticated
  USING (
    (select public.is_admin((select auth.uid())))
    OR subject_id = (select auth.uid())
    OR helper_id = (select auth.uid())
    OR (select public.can_view_employee((select auth.uid()), subject_id))
    OR (select public.can_view_employee((select auth.uid()), helper_id))
    OR EXISTS (
      SELECT 1 FROM public.partner_codes pc
      WHERE pc.ado_id = (select auth.uid())
        AND pc.user_id = support_assignments.subject_id
        AND pc.status = 'ACTIVE'
        AND (pc.end_date IS NULL OR pc.end_date >= current_date)
    )
    OR (
      (select public.wifs_is_cm((select auth.uid())))
      AND EXISTS (
        SELECT 1
        FROM public.company_manager_companies cmc
        JOIN public.partner_codes pc ON pc.company_id = cmc.company_id
        WHERE cmc.user_id = (select auth.uid())
          AND (pc.user_id = support_assignments.subject_id OR pc.ado_id = support_assignments.subject_id)
          AND pc.status = 'ACTIVE'
          AND (pc.end_date IS NULL OR pc.end_date >= current_date)
      )
    )
  );
CREATE POLICY support_assignments_admin_insert ON public.support_assignments
  FOR INSERT TO authenticated
  WITH CHECK ((select public.is_admin((select auth.uid()))));
CREATE POLICY support_assignments_admin_update ON public.support_assignments
  FOR UPDATE TO authenticated
  USING ((select public.is_admin((select auth.uid()))))
  WITH CHECK ((select public.is_admin((select auth.uid()))));
CREATE INDEX support_assignments_subject_history_idx ON public.support_assignments(subject_id, start_date DESC, created_at DESC);
CREATE INDEX support_assignments_helper_history_idx ON public.support_assignments(helper_id, start_date DESC, created_at DESC);
CREATE INDEX support_assignments_created_by_idx ON public.support_assignments(created_by);
CREATE UNIQUE INDEX support_assignments_one_active_pair_idx
  ON public.support_assignments(subject_id, helper_id)
  WHERE end_date IS NULL;
CREATE UNIQUE INDEX support_assignments_one_active_primary_idx
  ON public.support_assignments(subject_id)
  WHERE end_date IS NULL AND is_primary;
CREATE OR REPLACE FUNCTION public.wifs_guard_support_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.is_admin((select auth.uid())) THEN
    RAISE EXCEPTION 'Only Admin or Super Admin may manage support assignments.' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Support assignments are history records and cannot be deleted.' USING ERRCODE = '42501';
  ELSIF TG_OP = 'INSERT' THEN
    IF NEW.created_by IS DISTINCT FROM (select auth.uid()) THEN
      RAISE EXCEPTION 'The assignment creator must be the signed-in Admin.' USING ERRCODE = '42501';
    END IF;
    IF NEW.subject_id = NEW.helper_id THEN
      RAISE EXCEPTION 'A user cannot be assigned as their own helper.' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.subject_id
        AND ur.role IN ('ado', 'agent', 'company_manager')
    ) THEN
      RAISE EXCEPTION 'The assignment subject must be an ADO, Agent, or Company Manager.' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = NEW.helper_id
        AND ur.role IN ('employee', 'manager', 'company_manager')
    ) THEN
      RAISE EXCEPTION 'The assignment helper must be an Employee, WIFS Manager, or Company Manager.' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    IF OLD.end_date IS NOT NULL OR NEW.end_date IS NULL THEN
      RAISE EXCEPTION 'An active assignment may only be closed once; closed history cannot be reopened.' USING ERRCODE = '42501';
    END IF;
    IF (to_jsonb(NEW) - 'end_date') IS DISTINCT FROM (to_jsonb(OLD) - 'end_date') THEN
      RAISE EXCEPTION 'Assignment history is immutable except for setting its end date.' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Unsupported support assignment operation.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.wifs_guard_support_assignment() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER support_assignments_guard_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.support_assignments
  FOR EACH ROW EXECUTE FUNCTION public.wifs_guard_support_assignment();

REVOKE ALL ON TABLE public.support_assignments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.support_assignments TO authenticated;
GRANT ALL ON TABLE public.support_assignments TO service_role;

ALTER TABLE public.support_assignments
  ADD COLUMN end_reason text,
  ADD COLUMN ended_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  ADD CONSTRAINT support_assignments_reason_length CHECK (length(reason) <= 1000),
  ADD CONSTRAINT support_assignments_end_reason_not_blank CHECK (end_reason IS NULL OR length(btrim(end_reason)) > 0),
  ADD CONSTRAINT support_assignments_end_reason_length CHECK (end_reason IS NULL OR length(end_reason) <= 1000),
  ADD CONSTRAINT support_assignments_close_metadata CHECK (
    (end_date IS NULL AND end_reason IS NULL AND ended_by IS NULL)
    OR (end_date IS NOT NULL AND end_reason IS NOT NULL AND ended_by IS NOT NULL)
  );
CREATE INDEX support_assignments_ended_by_idx ON public.support_assignments(ended_by);
CREATE OR REPLACE FUNCTION public.wifs_guard_support_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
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
    IF NEW.ended_by IS DISTINCT FROM _actor OR nullif(btrim(coalesce(NEW.end_reason, '')), '') IS NULL THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CLOSE_REASON_REQUIRED' USING ERRCODE = '23514';
    END IF;
    IF (to_jsonb(NEW) - ARRAY['end_date', 'end_reason', 'ended_by'])
       IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['end_date', 'end_reason', 'ended_by']) THEN
      RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_HISTORY_IS_IMMUTABLE' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_OPERATION_NOT_SUPPORTED' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.wifs_guard_support_assignment() FROM PUBLIC, anon, authenticated, service_role;
CREATE OR REPLACE FUNCTION public.wifs_support_active_helpers(_subject uuid)
RETURNS SETOF public.support_assignments
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path TO 'public'
AS $$
  SELECT sa.*
  FROM public.support_assignments sa
  WHERE auth.uid() IS NOT NULL
    AND sa.subject_id = _subject
    AND sa.end_date IS NULL
  ORDER BY sa.is_primary DESC, sa.start_date DESC, sa.created_at DESC;
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_active_subjects(_helper uuid)
RETURNS SETOF public.support_assignments
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path TO 'public'
AS $$
  SELECT sa.*
  FROM public.support_assignments sa
  WHERE auth.uid() IS NOT NULL
    AND sa.helper_id = _helper
    AND sa.end_date IS NULL
  ORDER BY sa.start_date DESC, sa.created_at DESC;
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_assignment_history(
  _subject uuid DEFAULT NULL,
  _helper uuid DEFAULT NULL,
  _limit integer DEFAULT 100,
  _offset integer DEFAULT 0
)
RETURNS SETOF public.support_assignments
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_READ_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL AND _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_HISTORY_SCOPE_REQUIRED'; END IF;
  IF _limit IS NULL OR _limit < 1 OR _limit > 500 OR _offset IS NULL OR _offset < 0 THEN
    RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_HISTORY_PAGE_INVALID';
  END IF;
  RETURN QUERY
    SELECT sa.*
    FROM public.support_assignments sa
    WHERE (_subject IS NOT NULL AND sa.subject_id = _subject)
       OR (_helper IS NOT NULL AND sa.helper_id = _helper)
    ORDER BY sa.start_date DESC, sa.created_at DESC
    LIMIT _limit OFFSET _offset;
END;
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_add_helper(
  _subject uuid,
  _helper uuid,
  _reason text,
  _is_primary boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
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
      WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary;
  END IF;
  INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
    VALUES (_subject, _helper, coalesce(_is_primary, false), _actor, _why)
    RETURNING id INTO _new_id;
  RETURN _new_id;
END;
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_remove_helper(
  _subject uuid,
  _helper uuid,
  _reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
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
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_transfer_helper(
  _subject uuid,
  _old_helper uuid,
  _new_helper uuid,
  _reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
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
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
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
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_change_primary(
  _subject uuid,
  _helper uuid,
  _reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
  IF length(_why) > 1000 THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_INVALID'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0));
  PERFORM 1 FROM public.profiles p WHERE p.id = _subject FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_SUBJECT_NOT_FOUND'; END IF;
  SELECT sa.* INTO _assignment FROM public.support_assignments sa
    WHERE sa.subject_id = _subject AND sa.helper_id = _helper AND sa.end_date IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SUPPORT_HELPER_NOT_ACTIVE'; END IF;
  IF _assignment.is_primary THEN RETURN _assignment.id; END IF;
  UPDATE public.support_assignments sa
    SET end_date = current_date, end_reason = _why, ended_by = _actor
    WHERE sa.subject_id = _subject AND sa.end_date IS NULL
      AND (sa.is_primary OR sa.id = _assignment.id);
  INSERT INTO public.support_assignments(subject_id, helper_id, is_primary, created_by, reason)
    VALUES (_subject, _helper, true, _actor, _why)
    RETURNING id INTO _new_id;
  RETURN _new_id;
END;
$$;
REVOKE ALL ON FUNCTION public.wifs_support_active_helpers(uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_active_subjects(uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_assignment_history(uuid, uuid, integer, integer) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_add_helper(uuid, uuid, text, boolean) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_remove_helper(uuid, uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_transfer_helper(uuid, uuid, uuid, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.wifs_support_change_primary(uuid, uuid, text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_support_active_helpers(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_active_subjects(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_assignment_history(uuid, uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_add_helper(uuid, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_remove_helper(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_transfer_helper(uuid, uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wifs_support_change_primary(uuid, uuid, text) TO authenticated;

DO $support_assignment_test$
DECLARE
  _actor uuid;
  _subject uuid;
  _helper_one uuid;
  _helper_two uuid;
  _assignment_id uuid;
  _row_count integer;
  _primary_count integer;
BEGIN
  SELECT p.id INTO _actor
  FROM public.profiles p
  JOIN public.user_roles ur ON ur.user_id = p.id
  WHERE ur.role IN ('super_admin', 'admin')
  ORDER BY CASE ur.role WHEN 'super_admin' THEN 1 ELSE 2 END, p.id
  LIMIT 1;

  SELECT p.id INTO _subject
  FROM public.profiles p
  JOIN public.user_roles ur ON ur.user_id = p.id
  WHERE ur.role IN ('ado', 'agent', 'company_manager')
    AND p.id IS DISTINCT FROM _actor
    AND NOT EXISTS (SELECT 1 FROM public.support_assignments sa WHERE sa.subject_id = p.id)
  ORDER BY ur.role::text, p.id
  LIMIT 1;

  SELECT p.id INTO _helper_one
  FROM public.profiles p
  JOIN public.user_roles ur ON ur.user_id = p.id
  WHERE ur.role = 'employee'
    AND p.id IS DISTINCT FROM _actor
    AND p.id IS DISTINCT FROM _subject
  ORDER BY p.id
  LIMIT 1;

  SELECT p.id INTO _helper_two
  FROM public.profiles p
  JOIN public.user_roles ur ON ur.user_id = p.id
  WHERE ur.role = 'manager'
    AND p.id IS DISTINCT FROM _actor
    AND p.id IS DISTINCT FROM _subject
    AND p.id IS DISTINCT FROM _helper_one
  ORDER BY p.id
  LIMIT 1;

  IF _actor IS NULL OR _subject IS NULL OR _helper_one IS NULL OR _helper_two IS NULL THEN
    RAISE NOTICE 'Support assignment RPC smoke test skipped: representative existing role profiles are unavailable.';
    RETURN;
  END IF;

  BEGIN
    PERFORM set_config('request.jwt.claim.sub', _actor::text, true);
    IF auth.uid() IS DISTINCT FROM _actor OR NOT public.is_admin(auth.uid()) THEN
      RAISE EXCEPTION 'SMOKE_TEST_ADMIN_CONTEXT_FAILED';
    END IF;

    BEGIN
      PERFORM public.wifs_support_add_helper(_subject, _helper_one, ' ');
      RAISE EXCEPTION 'SMOKE_TEST_MISSING_REASON_WAS_ACCEPTED';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM <> 'SUPPORT_ASSIGNMENT_REASON_REQUIRED' THEN RAISE; END IF;
    END;

    SELECT public.wifs_support_add_helper(_subject, _helper_one, 'Smoke test: initial helper') INTO _assignment_id;
    SELECT count(*) INTO _row_count FROM public.wifs_support_active_helpers(_subject);
    IF _row_count <> 1 THEN RAISE EXCEPTION 'SMOKE_TEST_ACTIVE_HELPERS_FAILED'; END IF;
    SELECT count(*) INTO _row_count FROM public.wifs_support_active_subjects(_helper_one);
    IF _row_count <> 1 THEN RAISE EXCEPTION 'SMOKE_TEST_ACTIVE_SUBJECTS_FAILED'; END IF;

    SELECT public.wifs_support_add_helper(_subject, _helper_two, 'Smoke test: primary helper', true) INTO _assignment_id;
    SELECT count(*) INTO _primary_count FROM public.support_assignments sa
      WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary AND sa.helper_id = _helper_two;
    IF _primary_count <> 1 THEN RAISE EXCEPTION 'SMOKE_TEST_PRIMARY_ADD_FAILED'; END IF;

    SELECT public.wifs_support_change_primary(_subject, _helper_one, 'Smoke test: change primary') INTO _assignment_id;
    SELECT count(*) INTO _primary_count FROM public.support_assignments sa
      WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary AND sa.helper_id = _helper_one;
    IF _primary_count <> 1 THEN RAISE EXCEPTION 'SMOKE_TEST_PRIMARY_CHANGE_FAILED'; END IF;

    SELECT public.wifs_support_transfer_helper(_subject, _helper_one, _helper_two, 'Smoke test: transfer helper') INTO _assignment_id;
    SELECT count(*) INTO _primary_count FROM public.support_assignments sa
      WHERE sa.subject_id = _subject AND sa.end_date IS NULL AND sa.is_primary AND sa.helper_id = _helper_two;
    IF _primary_count <> 1 THEN RAISE EXCEPTION 'SMOKE_TEST_TRANSFER_FAILED'; END IF;

    PERFORM public.wifs_support_remove_helper(_subject, _helper_two, 'Smoke test: remove helper');
    SELECT count(*) INTO _row_count FROM public.wifs_support_active_helpers(_subject);
    IF _row_count <> 0 THEN RAISE EXCEPTION 'SMOKE_TEST_REMOVE_FAILED'; END IF;
    SELECT count(*) INTO _row_count FROM public.wifs_support_assignment_history(_subject, NULL, 50, 0);
    IF _row_count <> 4 THEN RAISE EXCEPTION 'SMOKE_TEST_HISTORY_COUNT_FAILED'; END IF;
    IF EXISTS (
      SELECT 1 FROM public.support_assignments sa
      WHERE sa.subject_id = _subject
        AND (sa.end_date IS NULL OR sa.ended_by IS DISTINCT FROM _actor OR sa.end_reason IS NULL OR sa.reason IS NULL)
    ) THEN
      RAISE EXCEPTION 'SMOKE_TEST_HISTORY_METADATA_FAILED';
    END IF;

    RAISE EXCEPTION '__SUPPORT_ASSIGNMENT_TEST_ROLLBACK__' USING ERRCODE = 'P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> '__SUPPORT_ASSIGNMENT_TEST_ROLLBACK__' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'Support assignment RPC smoke test passed; all temporary assignment rows were rolled back.';
END;
$support_assignment_test$;

CREATE OR REPLACE FUNCTION public.wifs_support_add_helper(
  _subject uuid,
  _helper uuid,
  _reason text,
  _is_primary boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _old_primary uuid;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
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
$$;
CREATE OR REPLACE FUNCTION public.wifs_support_change_primary(
  _subject uuid,
  _helper uuid,
  _reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
DECLARE
  _actor uuid := auth.uid();
  _why text := nullif(btrim(coalesce(_reason, '')), '');
  _assignment public.support_assignments%ROWTYPE;
  _old_primary public.support_assignments%ROWTYPE;
  _new_id uuid;
BEGIN
  IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_CHANGE_NOT_ALLOWED' USING ERRCODE = '42501'; END IF;
  IF _subject IS NULL OR _helper IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_USER_REQUIRED'; END IF;
  IF _why IS NULL THEN RAISE EXCEPTION 'SUPPORT_ASSIGNMENT_REASON_REQUIRED'; END IF;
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
$$;
DO $support_primary_test$
DECLARE
  _actor uuid;
  _subject uuid;
  _helper_one uuid;
  _helper_two uuid;
  _row_count integer;
  _primary_count integer;
BEGIN
  SELECT p.id INTO _actor FROM public.profiles p JOIN public.user_roles ur ON ur.user_id=p.id
    WHERE ur.role IN ('super_admin','admin') ORDER BY CASE ur.role WHEN 'super_admin' THEN 1 ELSE 2 END, p.id LIMIT 1;
  SELECT p.id INTO _subject FROM public.profiles p JOIN public.user_roles ur ON ur.user_id=p.id
    WHERE ur.role IN ('ado','agent','company_manager') AND p.id IS DISTINCT FROM _actor
      AND NOT EXISTS (SELECT 1 FROM public.support_assignments sa WHERE sa.subject_id=p.id)
    ORDER BY ur.role::text,p.id LIMIT 1;
  SELECT p.id INTO _helper_one FROM public.profiles p JOIN public.user_roles ur ON ur.user_id=p.id
    WHERE ur.role='employee' AND p.id IS DISTINCT FROM _actor AND p.id IS DISTINCT FROM _subject ORDER BY p.id LIMIT 1;
  SELECT p.id INTO _helper_two FROM public.profiles p JOIN public.user_roles ur ON ur.user_id=p.id
    WHERE ur.role='manager' AND p.id IS DISTINCT FROM _actor AND p.id IS DISTINCT FROM _subject AND p.id IS DISTINCT FROM _helper_one ORDER BY p.id LIMIT 1;
  IF _actor IS NULL OR _subject IS NULL OR _helper_one IS NULL OR _helper_two IS NULL THEN
    RAISE NOTICE 'Primary-helper smoke test skipped: representative existing role profiles are unavailable.';
    RETURN;
  END IF;
  BEGIN
    PERFORM set_config('request.jwt.claim.sub', _actor::text, true);
    PERFORM public.wifs_support_add_helper(_subject, _helper_one, 'Smoke test: original primary', true);
    PERFORM public.wifs_support_add_helper(_subject, _helper_two, 'Smoke test: second helper', false);
    PERFORM public.wifs_support_change_primary(_subject, _helper_two, 'Smoke test: switch primary');
    SELECT count(*) INTO _row_count FROM public.support_assignments sa WHERE sa.subject_id=_subject AND sa.end_date IS NULL;
    IF _row_count <> 2 THEN RAISE EXCEPTION 'SUPPORT_PRIMARY_TEST_DROPPED_HELPER'; END IF;
    SELECT count(*) INTO _primary_count FROM public.support_assignments sa
      WHERE sa.subject_id=_subject AND sa.end_date IS NULL AND sa.is_primary AND sa.helper_id=_helper_two;
    IF _primary_count <> 1 THEN RAISE EXCEPTION 'SUPPORT_PRIMARY_TEST_NEW_PRIMARY_MISSING'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.support_assignments sa
      WHERE sa.subject_id=_subject AND sa.end_date IS NULL AND NOT sa.is_primary AND sa.helper_id=_helper_one) THEN
      RAISE EXCEPTION 'SUPPORT_PRIMARY_TEST_OLD_PRIMARY_NOT_RETAINED';
    END IF;
    RAISE EXCEPTION '__SUPPORT_PRIMARY_TEST_ROLLBACK__' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> '__SUPPORT_PRIMARY_TEST_ROLLBACK__' THEN RAISE; END IF;
  END;
  RAISE NOTICE 'Primary-helper transition passed; all temporary assignment rows were rolled back.';
END;
$support_primary_test$;
