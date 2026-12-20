-- Phase 4: task permissions that follow active support assignments.
-- Reporting-based rules are kept exactly as they were; every change below only ADDS a support-based
-- branch, or (for co-assignees) narrows what that new branch may do. No rows are changed.
-- Scope always comes from direct, active rows in support_assignments (end_date IS NULL) for the
-- signed-in user. It is never chained through other support or reporting links.

-- May the signed-in user assign and manage tasks for _target because of a support relationship?
--   A. A WIFS Manager or Company Manager who is an active helper of an ADO: that ADO's other active helpers.
--   B. A Company Manager: their own active helpers (backend staff).
CREATE OR REPLACE FUNCTION public.wifs_task_support_can_assign(_target uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT (SELECT auth.uid()) IS NOT NULL
    AND _target IS NOT NULL
    AND _target <> (SELECT auth.uid())
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = _target AND p.status = 'active' AND p.deleted_at IS NULL
    )
    AND (
      (
        (public.has_role((SELECT auth.uid()), 'manager') OR public.has_role((SELECT auth.uid()), 'company_manager'))
        AND EXISTS (
          SELECT 1
          FROM public.support_assignments mine
          JOIN public.support_assignments theirs
            ON theirs.subject_id = mine.subject_id AND theirs.end_date IS NULL
          WHERE mine.helper_id = (SELECT auth.uid())
            AND mine.end_date IS NULL
            AND theirs.helper_id = _target
            AND public.has_role(mine.subject_id, 'ado')
        )
      )
      OR (
        public.has_role((SELECT auth.uid()), 'company_manager')
        AND EXISTS (
          SELECT 1 FROM public.support_assignments sa
          WHERE sa.subject_id = (SELECT auth.uid())
            AND sa.helper_id = _target
            AND sa.end_date IS NULL
        )
      )
    );
$$;

-- May the signed-in user see a task because they are an active helper of someone the task is assigned to?
CREATE OR REPLACE FUNCTION public.wifs_task_support_can_view(_task uuid, _assignee uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT (SELECT auth.uid()) IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.support_assignments sa
    WHERE sa.helper_id = (SELECT auth.uid())
      AND sa.end_date IS NULL
      AND (
        sa.subject_id = _assignee
        OR EXISTS (SELECT 1 FROM public.task_assignees ta WHERE ta.task_id = _task AND ta.user_id = sa.subject_id)
      )
  );
$$;

-- Extra check when adding a co-assignee. It returns true in every case that was allowed before this
-- change; only a task the user manages purely through a support relationship is limited to people
-- inside that support scope (or the user's own direct reports).
CREATE OR REPLACE FUNCTION public.wifs_task_coassignee_allowed(_task uuid, _user uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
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
    );
$$;

-- People the Tasks page needs because of support relationships: who the signed-in user may assign
-- tasks to, and the subjects they support (so their names can be shown on tasks they can now see).
CREATE OR REPLACE FUNCTION public.wifs_task_support_people()
RETURNS TABLE(id uuid, full_name text, employee_code text, assignable boolean)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  WITH related AS (
    SELECT mine.subject_id AS person_id
    FROM public.support_assignments mine
    WHERE mine.helper_id = (SELECT auth.uid()) AND mine.end_date IS NULL
    UNION
    SELECT theirs.helper_id
    FROM public.support_assignments mine
    JOIN public.support_assignments theirs
      ON theirs.subject_id = mine.subject_id AND theirs.end_date IS NULL
    WHERE mine.helper_id = (SELECT auth.uid()) AND mine.end_date IS NULL
    UNION
    SELECT sa.helper_id
    FROM public.support_assignments sa
    WHERE sa.subject_id = (SELECT auth.uid()) AND sa.end_date IS NULL
  )
  SELECT p.id, p.full_name,
    CASE WHEN public.wifs_is_cm((SELECT auth.uid())) THEN NULL ELSE p.employee_code END,
    public.has_permission((SELECT auth.uid()), 'tasks', 'create')
      AND public.in_company_scope((SELECT auth.uid()), p.id)
      AND public.wifs_task_support_can_assign(p.id)
  FROM related r
  JOIN public.profiles p ON p.id = r.person_id
  WHERE (SELECT auth.uid()) IS NOT NULL
    AND p.id <> (SELECT auth.uid())
    AND p.deleted_at IS NULL
    AND public.has_permission((SELECT auth.uid()), 'tasks', 'view')
    AND (
      public.wifs_task_support_can_assign(p.id)
      OR EXISTS (
        SELECT 1 FROM public.support_assignments sa
        WHERE sa.helper_id = (SELECT auth.uid()) AND sa.subject_id = p.id AND sa.end_date IS NULL
      )
    );
$$;

REVOKE EXECUTE ON FUNCTION public.wifs_task_support_can_assign(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_task_support_can_view(uuid, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_task_coassignee_allowed(uuid, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.wifs_task_support_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wifs_task_support_can_assign(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_task_support_can_view(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_task_coassignee_allowed(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wifs_task_support_people() TO authenticated, service_role;

-- View: unchanged rules, plus helpers with Tasks > View see tasks assigned to a subject they support.
ALTER POLICY "view permitted tasks" ON public.tasks
USING (
  is_super_admin(auth.uid()) OR (assignee_id = auth.uid()) OR (created_by = auth.uid()) OR is_task_assignee(id, auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'view'::text) AND can_view_employee(auth.uid(), assignee_id) AND in_company_scope(auth.uid(), assignee_id))
  OR (has_permission(auth.uid(), 'tasks'::text, 'view'::text) AND wifs_task_support_can_view(id, assignee_id))
);

-- Create: unchanged rules, plus creating a task for someone in the user's support scope.
ALTER POLICY "managers create tasks" ON public.tasks
WITH CHECK (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR (has_role(auth.uid(), 'manager'::app_role) AND is_manager_of(auth.uid(), assignee_id))))
  OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
);

-- Edit: unchanged rules, plus editing a task the user created while its assignee stays in their support scope.
ALTER POLICY "managers manage tasks" ON public.tasks
USING (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR is_manager_of(auth.uid(), assignee_id)))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
)
WITH CHECK (
  is_super_admin(auth.uid())
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (is_admin(auth.uid()) OR is_manager_of(auth.uid(), assignee_id)))
  OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id)
      AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))
);

-- Co-assignees: the existing rule stays, with the extra limit for support-scoped tasks.
ALTER POLICY "managers add task assignees" ON public.task_assignees
WITH CHECK (
  can_manage_task(task_id) AND (is_super_admin(auth.uid()) OR in_company_scope(auth.uid(), user_id))
  AND wifs_task_coassignee_allowed(task_id, user_id)
);

-- The update guard keeps title, assignee and dates locked for everyone who is not an Admin or the
-- assignee's reporting manager; a support-scoped creator with Tasks > Edit is now also let through.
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
         and public.wifs_task_support_can_assign(old.assignee_id)) then
    return new;
  end if;
  new.title := old.title; new.description := old.description; new.project_id := old.project_id;
  new.assignee_id := old.assignee_id; new.created_by := old.created_by; new.priority := old.priority;
  new.start_date := old.start_date; new.due_date := old.due_date;
  if new.progress < 0 then new.progress := 0; end if;
  if new.progress > 100 then new.progress := 100; end if;
  return new;
end; $function$;
