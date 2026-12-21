-- Partner company / category links: readable only by people whose role may view a business module that uses them.
ALTER POLICY "read partner categories" ON public.partner_company_categories
  USING (
    public.has_permission((select auth.uid()), 'leads', 'view')
    OR public.has_permission((select auth.uid()), 'customers', 'view')
    OR public.has_permission((select auth.uid()), 'agent_leads', 'view')
    OR public.has_permission((select auth.uid()), 'companies', 'view')
    OR public.has_permission((select auth.uid()), 'business_activity', 'view')
    OR public.has_permission((select auth.uid()), 'targets', 'view')
  );