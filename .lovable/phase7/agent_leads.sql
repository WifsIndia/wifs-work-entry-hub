-- Agent Leads: people who could become agents.
CREATE TABLE public.agent_leads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  full_name text NOT NULL,
  mobile text NOT NULL,
  email text,
  city text,
  current_occupation text,
  experience text,
  company_id uuid REFERENCES public.companies(id) ON DELETE SET NULL,
  lead_source text,
  notes text,
  next_follow_up date,
  status text NOT NULL DEFAULT 'new',
  created_by uuid DEFAULT auth.uid() REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX agent_leads_created_by_idx ON public.agent_leads (created_by);
CREATE INDEX agent_leads_company_id_idx ON public.agent_leads (company_id);
CREATE TRIGGER agent_leads_set_updated_at BEFORE UPDATE ON public.agent_leads
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

GRANT SELECT, INSERT, UPDATE, DELETE ON public.agent_leads TO authenticated;
GRANT ALL ON public.agent_leads TO service_role;
ALTER TABLE public.agent_leads ENABLE ROW LEVEL SECURITY;

-- Rows a user may reach: their own; Admin and Super Admin all; a manager those created by people they can view.
CREATE POLICY "agent leads view" ON public.agent_leads FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'agent_leads', 'view')
    AND (created_by = auth.uid() OR public.is_admin(auth.uid())
      OR (public.has_role(auth.uid(), 'manager') AND public.can_view_employee(auth.uid(), created_by))));
CREATE POLICY "agent leads create" ON public.agent_leads FOR INSERT TO authenticated
  WITH CHECK (public.has_permission(auth.uid(), 'agent_leads', 'create') AND created_by = auth.uid());
CREATE POLICY "agent leads edit" ON public.agent_leads FOR UPDATE TO authenticated
  USING (public.has_permission(auth.uid(), 'agent_leads', 'edit')
    AND (created_by = auth.uid() OR public.is_admin(auth.uid())
      OR (public.has_role(auth.uid(), 'manager') AND public.can_view_employee(auth.uid(), created_by))))
  WITH CHECK (public.has_permission(auth.uid(), 'agent_leads', 'edit')
    AND (created_by = auth.uid() OR public.is_admin(auth.uid())
      OR (public.has_role(auth.uid(), 'manager') AND public.can_view_employee(auth.uid(), created_by))));
CREATE POLICY "agent leads delete" ON public.agent_leads FOR DELETE TO authenticated
  USING (public.has_permission(auth.uid(), 'agent_leads', 'delete')
    AND (created_by = auth.uid() OR public.is_admin(auth.uid())
      OR (public.has_role(auth.uid(), 'manager') AND public.can_view_employee(auth.uid(), created_by))));

-- Let the permission matrix store the new module.
ALTER TABLE public.role_permissions DROP CONSTRAINT role_permissions_module_check;
ALTER TABLE public.role_permissions ADD CONSTRAINT role_permissions_module_check CHECK (module = ANY (ARRAY[
  'dashboard','staff','attendance','leave','payroll','locations','reports','settings','roles','employees','tasks','work_logs',
  'documents','announcements','notifications','companies','business_activity','customers','leads','audit_logs','useful_links',
  'tutorials','meetings','targets','agent_leads']));

-- Defaults: ADO = view, create, edit. Admin = everything. WIFS Manager = view. Every other role = no access.
INSERT INTO public.role_permissions (role_id, module, can_view, can_create, can_edit, can_delete, can_approve)
SELECT r.id, 'agent_leads',
  r.base_role IN ('admin', 'ado', 'manager'),
  r.base_role IN ('admin', 'ado'),
  r.base_role IN ('admin', 'ado'),
  r.base_role = 'admin',
  r.base_role = 'admin'
FROM public.roles r
WHERE r.is_system AND r.base_role IN ('admin', 'ado', 'manager')
ON CONFLICT (role_id, module) DO NOTHING;
