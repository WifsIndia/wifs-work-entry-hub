-- Phase 9: personal targets (matrix module "personal_targets").
-- Rules for targets set for other people are kept exactly as they were, under wifs_can_set_team_target.
-- Target progress and conversion counting are not touched.

-- The earlier wifs_can_set_target body, unchanged: who may set a target for someone else.
CREATE OR REPLACE FUNCTION public.wifs_can_set_team_target(_actor uuid, _emp uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _actor IS NOT NULL
    AND NOT public.has_role(_actor, 'company_manager')
    AND EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _emp AND role::text IN ('agent','ado','employee','manager'))
    AND (public.is_admin(_actor) OR public.is_super_admin(_actor)
      OR (public.has_role(_actor, 'manager') AND _actor <> _emp AND public.is_in_hierarchy(_actor, _emp))
      OR (public.has_role(_actor, 'ado') AND _actor <> _emp AND public.has_role(_emp, 'agent') AND public.wifs_is_ado_of(_actor, _emp)));
$$;
REVOKE EXECUTE ON FUNCTION public.wifs_can_set_team_target(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_can_set_team_target(uuid, uuid) TO authenticated, service_role;

-- Now also true for a person's own target when the matrix gives them Personal Targets create or edit
-- (Admin and Super Admin included). Company Managers stay excluded.
CREATE OR REPLACE FUNCTION public.wifs_can_set_target(_actor uuid, _emp uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _actor IS NOT NULL
    AND NOT public.has_role(_actor, 'company_manager')
    AND (public.wifs_can_set_team_target(_actor, _emp)
      OR (_actor = _emp AND (public.has_permission(_actor, 'personal_targets', 'create')
                          OR public.has_permission(_actor, 'personal_targets', 'edit'))));
$$;

-- "can_set" keeps its earlier meaning (may set this person's target under the team rules).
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
    public.wifs_can_set_team_target(_uid, p.id)
  FROM public.profiles p
  WHERE p.deleted_at IS NULL AND (p.id = _uid OR public.wifs_can_set_team_target(_uid, p.id))
  ORDER BY p.full_name;
END $$;

-- Create: the earlier team rule, or a target for yourself with Personal Targets create.
ALTER POLICY "Targets created by allowed setters" ON public.sales_targets
  WITH CHECK (
    (public.wifs_can_set_team_target(auth.uid(), employee_id) AND public.has_permission(auth.uid(), 'targets', 'create'))
    OR (employee_id = auth.uid() AND public.wifs_can_set_target(auth.uid(), employee_id)
        AND public.has_permission(auth.uid(), 'personal_targets', 'create'))
  );

-- Edit: the earlier team rule, or a target you created for yourself with Personal Targets edit.
ALTER POLICY "Targets edited by allowed setters" ON public.sales_targets
  USING (
    public.wifs_can_set_team_target(auth.uid(), employee_id)
    OR (employee_id = auth.uid() AND set_by = auth.uid() AND public.wifs_can_set_target(auth.uid(), employee_id)
        AND public.has_permission(auth.uid(), 'personal_targets', 'edit'))
  )
  WITH CHECK (
    (public.wifs_can_set_team_target(auth.uid(), employee_id) AND public.has_permission(auth.uid(), 'targets', 'edit'))
    OR (employee_id = auth.uid() AND set_by = auth.uid() AND public.wifs_can_set_target(auth.uid(), employee_id)
        AND public.has_permission(auth.uid(), 'personal_targets', 'edit'))
  );

-- Let the permission matrix store the new module.
ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY[
  'dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs',
  'documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links',
  'tutorials','meetings','targets','agent_leads','customer_family','personal_targets']));

-- Defaults: Super Admin = everything. Admin, HR, WIFS Manager, ADO, Agent, Employee = view, create, edit.
-- Company Manager = none.
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, 'personal_targets', true, true, true, r.base_role = 'super_admin', r.base_role = 'super_admin'
FROM public.roles r
WHERE r.is_system AND r.base_role IN ('super_admin', 'admin', 'hr', 'manager', 'ado', 'agent', 'employee')
ON CONFLICT (role_id, module) DO NOTHING;
