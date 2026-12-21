-- Phase 10: assigning targets to several people (matrix module "target_assignment").
-- Who may set a target for whom is unchanged: wifs_can_set_team_target already lets Admin and Super Admin
-- (is_admin covers both) set targets for anyone who is an Agent, ADO, Employee or WIFS Manager, whatever the
-- reporting line or company, and keeps WIFS Managers and ADOs to their own team.
-- Target progress and conversion counting are not touched. Personal targets are not touched.

-- Let the permission matrix store the new module.
ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY[
  'dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs',
  'documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links',
  'tutorials','meetings','targets','agent_leads','customer_family','personal_targets','target_assignment']));

-- Defaults: Super Admin = everything. Admin = view, create, edit, delete. WIFS Manager and ADO = view, create, edit.
-- Every other role = none.
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, 'target_assignment', true, true, true, r.base_role IN ('super_admin', 'admin'), r.base_role = 'super_admin'
FROM public.roles r
WHERE r.is_system AND r.base_role IN ('super_admin', 'admin', 'manager', 'ado')
ON CONFLICT (role_id, module) DO NOTHING;

-- Active people the signed-in user may set a target for (the existing team rule), with the companies each is
-- attached to, for the "Assign to" choices. Company Managers get nothing.
CREATE OR REPLACE FUNCTION public.wifs_target_assignees()
RETURNS TABLE(id uuid, company_ids uuid[])
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE _uid uuid := auth.uid();
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
  IF public.has_role(_uid, 'company_manager') THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, coalesce((SELECT array_agg(uc.company_id) FROM public.user_companies uc WHERE uc.user_id = p.id), '{}'::uuid[])
  FROM public.profiles p
  WHERE p.deleted_at IS NULL AND p.status = 'active' AND public.wifs_can_set_team_target(_uid, p.id);
END $$;
REVOKE EXECUTE ON FUNCTION public.wifs_target_assignees() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.wifs_target_assignees() TO authenticated, service_role;

-- Delete: Assign Targets > Delete (Admin and Super Admin by default), for people the user may set targets for.
GRANT DELETE ON public.sales_targets TO authenticated;
CREATE POLICY "Targets deleted by allowed setters" ON public.sales_targets FOR DELETE TO authenticated
  USING (public.wifs_can_set_team_target(auth.uid(), employee_id)
         AND public.has_permission(auth.uid(), 'target_assignment', 'delete'));

-- A deleted target takes its own change history with it.
ALTER TABLE public.sales_target_history DROP CONSTRAINT sales_target_history_target_id_fkey;
ALTER TABLE public.sales_target_history ADD CONSTRAINT sales_target_history_target_id_fkey
  FOREIGN KEY (target_id) REFERENCES public.sales_targets(id) ON DELETE CASCADE;
