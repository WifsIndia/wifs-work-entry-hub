-- Self-assignment for every role with Tasks > Create. Existing admin, reporting-manager
-- and support-helper branches remain unchanged; the new branches only cover a task
-- created by the signed-in user and assigned to that same user.

ALTER POLICY "managers create tasks" ON public.tasks
WITH CHECK (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR (has_role(auth.uid(), 'manager'::app_role) AND is_manager_of(auth.uid(), assignee_id))))
  OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
  OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text)
      AND created_by = auth.uid() AND assignee_id = auth.uid())
);

ALTER POLICY "managers manage tasks" ON public.tasks
USING (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR is_manager_of(auth.uid(), assignee_id)))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text)
      AND created_by = auth.uid() AND assignee_id = auth.uid())
)
WITH CHECK (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR is_manager_of(auth.uid(), assignee_id)))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text)
      AND created_by = auth.uid() AND assignee_id = auth.uid())
);

CREATE OR REPLACE FUNCTION public.guard_task_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), old.assignee_id)
     or (old.created_by = auth.uid()
         and public.has_permission(auth.uid(), 'tasks', 'edit')
         and public.wifs_task_support_can_assign(old.assignee_id))
     or (old.created_by = auth.uid() and old.assignee_id = auth.uid()
         and new.assignee_id = auth.uid()
         and public.has_permission(auth.uid(), 'tasks', 'edit')) then
    return new;
  end if;
  new.title := old.title; new.description := old.description; new.project_id := old.project_id;
  new.assignee_id := old.assignee_id; new.created_by := old.created_by; new.priority := old.priority;
  new.start_date := old.start_date; new.due_date := old.due_date;
  if new.progress < 0 then new.progress := 0; end if;
  if new.progress > 100 then new.progress := 100; end if;
  return new;
end; $function$;

-- On a self-created, self-assigned task, additional assignees must already be inside
-- the creator's reporting or support scope. All other tasks keep the Phase 4 rule.
CREATE OR REPLACE FUNCTION public.wifs_task_coassignee_allowed(_task uuid, _user uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT public.is_super_admin((SELECT auth.uid()))
    OR public.is_admin((SELECT auth.uid()))
    OR EXISTS (
      SELECT 1 FROM public.tasks t
      WHERE t.id = _task
        AND (
          public.is_manager_of((SELECT auth.uid()), t.assignee_id)
          OR NOT public.wifs_task_support_can_assign(t.assignee_id)
          OR public.is_manager_of((SELECT auth.uid()), _user)
          OR public.wifs_task_support_can_assign(_user)
        )
        AND (
          _user = (SELECT auth.uid())
          OR t.created_by <> (SELECT auth.uid())
          OR t.assignee_id <> (SELECT auth.uid())
          OR public.is_manager_of((SELECT auth.uid()), _user)
          OR public.wifs_task_support_can_assign(_user)
        )
    );
$function$;
