-- PART A: customer personal details and family -------------------------------------------------
ALTER TABLE public.customers
  ADD COLUMN date_of_birth date,
  ADD COLUMN gender text,
  ADD COLUMN marital_status text,
  ADD COLUMN wedding_anniversary date,
  ADD COLUMN occupation text,
  ADD COLUMN address text,
  ADD COLUMN family_id uuid;
CREATE INDEX customers_family_id_idx ON public.customers (family_id);

CREATE TABLE public.customer_family_links (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id uuid NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  member_id uuid NOT NULL REFERENCES public.customers(id) ON DELETE CASCADE,
  relationship text NOT NULL,
  created_by uuid DEFAULT auth.uid() REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (customer_id, member_id)
);
CREATE INDEX customer_family_links_member_id_idx ON public.customer_family_links (member_id);
CREATE INDEX customer_family_links_created_by_idx ON public.customer_family_links (created_by);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_family_links TO authenticated;
GRANT ALL ON public.customer_family_links TO service_role;
ALTER TABLE public.customer_family_links ENABLE ROW LEVEL SECURITY;

CREATE POLICY "family links view" ON public.customer_family_links FOR SELECT TO authenticated
  USING (public.has_permission((select auth.uid()), 'customer_family', 'view')
    AND public.can_access_customer((select auth.uid()), customer_id, 'view'));
CREATE POLICY "family links create" ON public.customer_family_links FOR INSERT TO authenticated
  WITH CHECK (public.has_permission((select auth.uid()), 'customer_family', 'create')
    AND public.can_access_customer((select auth.uid()), customer_id, 'view'));
CREATE POLICY "family links edit" ON public.customer_family_links FOR UPDATE TO authenticated
  USING (public.has_permission((select auth.uid()), 'customer_family', 'edit')
    AND public.can_access_customer((select auth.uid()), customer_id, 'view'))
  WITH CHECK (public.has_permission((select auth.uid()), 'customer_family', 'edit')
    AND public.can_access_customer((select auth.uid()), customer_id, 'view'));
CREATE POLICY "family links delete" ON public.customer_family_links FOR DELETE TO authenticated
  USING (public.has_permission((select auth.uid()), 'customer_family', 'delete')
    AND public.can_access_customer((select auth.uid()), customer_id, 'view'));

-- Adding a member puts both people in one family; a member who already had a family brings it along.
CREATE FUNCTION public.wifs_family_link_added() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _family uuid;
  _member_family uuid;
BEGIN
  SELECT family_id INTO _family FROM public.customers WHERE id = NEW.customer_id;
  IF _family IS NULL THEN
    _family := gen_random_uuid();
    UPDATE public.customers SET family_id = _family WHERE id = NEW.customer_id;
  END IF;
  SELECT family_id INTO _member_family FROM public.customers WHERE id = NEW.member_id;
  IF _member_family IS NULL THEN
    UPDATE public.customers SET family_id = _family WHERE id = NEW.member_id;
  ELSIF _member_family <> _family THEN
    UPDATE public.customers SET family_id = _family WHERE family_id = _member_family;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER customer_family_links_added AFTER INSERT ON public.customer_family_links
  FOR EACH ROW EXECUTE FUNCTION public.wifs_family_link_added();

-- Removing a link takes out of the family whoever is no longer connected to it. Customers are never deleted.
CREATE FUNCTION public.wifs_family_link_removed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  _main uuid[];
  _rest uuid[];
  _split uuid := gen_random_uuid();
BEGIN
  WITH RECURSIVE linked(id) AS (
    SELECT OLD.customer_id
    UNION
    SELECT CASE WHEN l.customer_id = linked.id THEN l.member_id ELSE l.customer_id END
    FROM linked JOIN public.customer_family_links l ON linked.id IN (l.customer_id, l.member_id)
  ) SELECT array_agg(id) INTO _main FROM linked;
  IF cardinality(_main) = 1 THEN
    UPDATE public.customers SET family_id = NULL WHERE id = OLD.customer_id;
  END IF;
  IF OLD.member_id = ANY (_main) THEN RETURN OLD; END IF;
  WITH RECURSIVE linked(id) AS (
    SELECT OLD.member_id
    UNION
    SELECT CASE WHEN l.customer_id = linked.id THEN l.member_id ELSE l.customer_id END
    FROM linked JOIN public.customer_family_links l ON linked.id IN (l.customer_id, l.member_id)
  ) SELECT array_agg(id) INTO _rest FROM linked;
  IF cardinality(_rest) = 1 THEN
    UPDATE public.customers SET family_id = NULL WHERE id = OLD.member_id;
  ELSIF cardinality(_main) > 1 THEN
    -- Both sides are still families of their own: the member's side gets a new family.
    UPDATE public.customers SET family_id = _split WHERE id = ANY (_rest);
  END IF;
  RETURN OLD;
END $$;
CREATE TRIGGER customer_family_links_removed AFTER DELETE ON public.customer_family_links
  FOR EACH ROW EXECUTE FUNCTION public.wifs_family_link_removed();
REVOKE ALL ON FUNCTION public.wifs_family_link_added(), public.wifs_family_link_removed() FROM public, anon, authenticated;

-- Existing customer save, now also storing personal details when the caller's role has Customer Family access,
-- and accepting a duplicate mobile automatically while a family member is being added.
CREATE OR REPLACE FUNCTION public.wifs_save_customer(_payload jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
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
  _personal jsonb;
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
  IF _changed AND coalesce(current_setting('wifs.family_member', true), '') = 'true' THEN
    PERFORM set_config('wifs.customer_duplicate_confirmed', 'true', true);
  ELSIF _changed THEN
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

  _personal := _payload->'personal';
  IF jsonb_typeof(_personal) = 'object' AND public.has_permission(auth.uid(), 'customer_family', _action) THEN
    UPDATE public.customers
    SET date_of_birth = nullif(_personal->>'date_of_birth', '')::date,
      gender = nullif(trim(_personal->>'gender'), ''),
      marital_status = nullif(trim(_personal->>'marital_status'), ''),
      wedding_anniversary = nullif(_personal->>'wedding_anniversary', '')::date,
      occupation = nullif(trim(_personal->>'occupation'), ''),
      address = nullif(trim(_personal->>'address'), '')
    WHERE id = _id;
  END IF;
  RETURN _id;
END;
$function$;

-- Adds a family member in one step: creates the member through the existing customer save (or takes an
-- existing customer) and links them. Runs as the caller, so the customer and family rules above apply.
CREATE FUNCTION public.wifs_add_family_member(_payload jsonb) RETURNS uuid
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  _customer uuid := (_payload->>'customer_id')::uuid;
  _member uuid := nullif(_payload->>'member_id', '')::uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_permission(auth.uid(), 'customer_family', 'create') THEN
    RAISE EXCEPTION 'NOT_ALLOWED';
  END IF;
  IF _member IS NULL THEN
    PERFORM set_config('wifs.family_member', 'true', true);
    _member := public.wifs_save_customer(jsonb_build_object(
      'full_name', _payload->>'full_name', 'primary_mobile', _payload->>'primary_mobile',
      'personal', jsonb_build_object('date_of_birth', coalesce(_payload->>'date_of_birth', ''), 'gender', coalesce(_payload->>'gender', ''))));
    PERFORM set_config('wifs.family_member', '', true);
  END IF;
  IF _member = _customer THEN RAISE EXCEPTION 'INVALID_FAMILY_MEMBER'; END IF;
  INSERT INTO public.customer_family_links(customer_id, member_id, relationship)
  VALUES (_customer, _member, trim(_payload->>'relationship'));
  RETURN _member;
END $$;
REVOKE ALL ON FUNCTION public.wifs_add_family_member(jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_add_family_member(jsonb) TO authenticated;

-- Let the permission matrix store the new module.
ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY[
  'dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs',
  'documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links',
  'tutorials','meetings','targets','agent_leads','customer_family']));

-- Defaults: Super Admin = everything. Admin = view, create, edit, delete. HR = view.
-- WIFS Manager, ADO, Agent, Employee = view, create, edit. Company Manager = none.
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, 'customer_family',
  true,
  r.base_role <> 'hr',
  r.base_role <> 'hr',
  r.base_role IN ('super_admin', 'admin'),
  r.base_role = 'super_admin'
FROM public.roles r
WHERE r.is_system AND r.base_role IN ('super_admin', 'admin', 'hr', 'manager', 'ado', 'agent', 'employee')
ON CONFLICT (role_id, module) DO NOTHING;

-- PART B: document visibility by role and company ------------------------------------------------
ALTER TABLE public.document_folders
  ADD COLUMN all_roles boolean NOT NULL DEFAULT true,
  ADD COLUMN target_roles public.app_role[] NOT NULL DEFAULT '{}',
  ADD COLUMN all_companies boolean NOT NULL DEFAULT true,
  ADD COLUMN company_ids uuid[] NOT NULL DEFAULT '{}';
ALTER TABLE public.documents
  ADD COLUMN all_roles boolean NOT NULL DEFAULT true,
  ADD COLUMN target_roles public.app_role[] NOT NULL DEFAULT '{}',
  ADD COLUMN all_companies boolean NOT NULL DEFAULT true,
  ADD COLUMN company_ids uuid[] NOT NULL DEFAULT '{}';
UPDATE public.document_folders SET all_companies = false, company_ids = ARRAY[company_id] WHERE company_id IS NOT NULL;
UPDATE public.documents SET all_companies = false, company_ids = ARRAY[company_id] WHERE company_id IS NOT NULL;

ALTER POLICY "folders view" ON public.document_folders
  USING (public.has_permission(auth.uid(), 'documents', 'edit')
    OR (public.has_permission(auth.uid(), 'documents', 'view') AND public.can_access_company(auth.uid(), company_id)
      AND public.wifs_audience_ok(all_roles, target_roles, all_companies, company_ids)));
-- Only the general-documents branch changes; the personal-document branch is the existing rule, unchanged.
ALTER POLICY "documents view" ON public.documents
  USING (CASE
    WHEN employee_id IS NULL THEN (public.has_permission(auth.uid(), 'documents', 'edit')
      OR (public.has_permission(auth.uid(), 'documents', 'view') AND public.can_access_company(auth.uid(), company_id)
        AND public.wifs_audience_ok(all_roles, target_roles, all_companies, company_ids)))
    ELSE (employee_id = auth.uid() OR (public.has_permission(auth.uid(), 'documents', 'view')
      AND public.can_view_employee(auth.uid(), employee_id) AND public.in_company_scope(auth.uid(), employee_id)))
  END);
