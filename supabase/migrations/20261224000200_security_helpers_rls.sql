-- Access helpers, Row Level Security, grants and the audit log.
-- Rule of thumb: people can READ what their role and scope allow. Almost every WRITE goes through
-- the functions in the next migration (or the server's service_role), never through direct table access.

-- ---------- Helper functions (SECURITY DEFINER so they can read memberships without recursion) ----------
create function public.is_owner(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.business_memberships
                 where business_id = b and user_id = auth.uid() and role = 'owner' and is_active);
$$;

create function public.is_manager(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.business_memberships
                 where business_id = b and user_id = auth.uid() and role = 'manager' and is_active);
$$;

create function public.is_overall_manager(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.business_memberships
                 where business_id = b and user_id = auth.uid() and role = 'manager'
                   and manager_scope = 'overall' and is_active);
$$;

create function public.is_business_member(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.business_memberships
                 where business_id = b and user_id = auth.uid() and is_active);
$$;

-- Owner, overall manager, or a branch manager assigned to this branch.
create function public.can_oversee_branch(b uuid, br uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select public.is_owner(b)
      or public.is_overall_manager(b)
      or exists (select 1
                 from public.business_memberships m
                 join public.branch_memberships x on x.business_id = m.business_id and x.user_id = m.user_id
                 where m.business_id = b and m.user_id = auth.uid() and m.role = 'manager'
                   and m.manager_scope = 'branch' and m.is_active and x.branch_id = br);
$$;

-- Owner or any manager, for business-wide records (not tied to one branch).
create function public.can_oversee_business(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select public.is_owner(b) or public.is_manager(b);
$$;

create function public.is_branch_staff(b uuid, br uuid, r public.app_role) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1
                 from public.business_memberships m
                 join public.branch_memberships x on x.business_id = m.business_id and x.user_id = m.user_id
                 where m.business_id = b and m.user_id = auth.uid() and m.role = r
                   and m.is_active and x.branch_id = br);
$$;

create function public.can_access_branch(b uuid, br uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select public.can_oversee_branch(b, br)
      or exists (select 1
                 from public.business_memberships m
                 join public.branch_memberships x on x.business_id = m.business_id and x.user_id = m.user_id
                 where m.business_id = b and m.user_id = auth.uid() and m.is_active and x.branch_id = br);
$$;

create function public.profile_visible(target uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select target = auth.uid()
      or exists (select 1
                 from public.business_memberships me
                 join public.business_memberships them on them.business_id = me.business_id
                 where me.user_id = auth.uid() and me.is_active and them.user_id = target
                   and me.role in ('owner', 'manager', 'receptionist'));
$$;

create function public.is_branch_member_technician(b uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.business_memberships
                 where business_id = b and user_id = auth.uid() and role = 'technician' and is_active);
$$;

-- ---------- Enable RLS on every table ----------
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- ---------- Grants: start from nothing, then add what is needed ----------
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on
  public.profiles, public.businesses, public.business_settings, public.branches,
  public.business_memberships, public.branch_memberships, public.services, public.commission_rules,
  public.clients, public.jobs, public.job_assignments, public.job_status_history,
  public.payments, public.mpesa_transactions, public.payment_events, public.commissions,
  public.platform_fees, public.cash_drawers, public.cash_transactions, public.technician_sessions,
  public.audit_logs, public.reconciliations, public.discrepancies, public.investigation_history,
  public.notifications, public.retention_records, public.portfolio_images
to authenticated;

-- Direct writes allowed (and still restricted by policies below).
grant update (full_name, phone) on public.profiles to authenticated;
grant update (name, timezone, management) on public.businesses to authenticated;
grant update on public.business_settings to authenticated;
grant insert, update on public.branches to authenticated;
grant insert, update on public.business_memberships to authenticated;
grant insert, delete on public.branch_memberships to authenticated;
grant insert, update on public.services to authenticated;
grant insert on public.commission_rules to authenticated;
grant update (read_at) on public.notifications to authenticated;
grant insert, delete on public.portfolio_images to authenticated;
-- Everything else (jobs, payments, commissions, cash, audit, discrepancies...) is written only by functions.

-- ---------- Policies: identity and structure ----------
create policy profiles_read on public.profiles for select to authenticated
  using (public.profile_visible(id));
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy businesses_read on public.businesses for select to authenticated
  using (public.is_business_member(id));
create policy businesses_owner_update on public.businesses for update to authenticated
  using (public.is_owner(id)) with check (public.is_owner(id));

create policy settings_read on public.business_settings for select to authenticated
  using (public.can_oversee_business(business_id));
create policy settings_owner_update on public.business_settings for update to authenticated
  using (public.is_owner(business_id)) with check (public.is_owner(business_id));

create policy branches_read on public.branches for select to authenticated
  using (public.can_access_branch(business_id, id));
create policy branches_owner_insert on public.branches for insert to authenticated
  with check (public.is_owner(business_id));
create policy branches_owner_update on public.branches for update to authenticated
  using (public.is_owner(business_id)) with check (public.is_owner(business_id));

create policy memberships_read on public.business_memberships for select to authenticated
  using (
    user_id = auth.uid()
    or public.is_owner(business_id)
    or public.is_overall_manager(business_id)
    or exists (select 1 from public.branch_memberships x
               where x.business_id = business_memberships.business_id
                 and x.user_id = business_memberships.user_id
                 and public.can_oversee_branch(x.business_id, x.branch_id))
    or (role = 'technician' and exists (select 1 from public.branch_memberships x
               where x.business_id = business_memberships.business_id
                 and x.user_id = business_memberships.user_id
                 and public.is_branch_staff(x.business_id, x.branch_id, 'receptionist')))
  );
create policy memberships_owner_insert on public.business_memberships for insert to authenticated
  with check (public.is_owner(business_id) and role <> 'owner');
create policy memberships_owner_update on public.business_memberships for update to authenticated
  using (public.is_owner(business_id)) with check (public.is_owner(business_id));

create policy branch_memberships_read on public.branch_memberships for select to authenticated
  using (user_id = auth.uid() or public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));
create policy branch_memberships_owner_write on public.branch_memberships for insert to authenticated
  with check (public.is_owner(business_id));
create policy branch_memberships_owner_delete on public.branch_memberships for delete to authenticated
  using (public.is_owner(business_id));

create policy services_read on public.services for select to authenticated
  using (public.is_business_member(business_id));
create policy services_owner_insert on public.services for insert to authenticated
  with check (public.is_owner(business_id));
create policy services_owner_update on public.services for update to authenticated
  using (public.is_owner(business_id)) with check (public.is_owner(business_id));

create policy commission_rules_read on public.commission_rules for select to authenticated
  using (public.can_oversee_business(business_id));
create policy commission_rules_owner_insert on public.commission_rules for insert to authenticated
  with check (public.is_owner(business_id) and created_by = auth.uid());

-- ---------- Policies: jobs and clients ----------
create policy clients_read on public.clients for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));

create policy jobs_read on public.jobs for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist')
         or technician_id = auth.uid());

create policy job_assignments_read on public.job_assignments for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist')
         or technician_id = auth.uid());

create policy job_history_read on public.job_status_history for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist')
         or exists (select 1 from public.jobs j where j.id = job_id and j.technician_id = auth.uid()));

-- ---------- Policies: money ----------
create policy payments_read on public.payments for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));

create policy mpesa_read on public.mpesa_transactions for select to authenticated
  using (branch_id is not null and (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist')));

create policy payment_events_read on public.payment_events for select to authenticated
  using (public.can_oversee_business(business_id));

-- A technician reads only their own commissions.
create policy commissions_read on public.commissions for select to authenticated
  using (technician_id = auth.uid() or public.can_oversee_branch(business_id, branch_id));

create policy platform_fees_read on public.platform_fees for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id));

create policy drawers_read on public.cash_drawers for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));
create policy cash_tx_read on public.cash_transactions for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));

-- ---------- Policies: sessions and accountability ----------
create policy tech_sessions_read on public.technician_sessions for select to authenticated
  using (technician_id = auth.uid() or public.can_oversee_branch(business_id, branch_id)
         or public.is_branch_staff(business_id, branch_id, 'receptionist'));

create policy audit_read on public.audit_logs for select to authenticated
  using (actor_id = auth.uid()
         or (business_id is not null and branch_id is not null and public.can_oversee_branch(business_id, branch_id))
         or (business_id is not null and branch_id is null and (public.is_owner(business_id) or public.is_overall_manager(business_id))));

create policy reconciliations_read on public.reconciliations for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id));
create policy discrepancies_read on public.discrepancies for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id));
create policy investigation_read on public.investigation_history for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id));
create policy retention_read on public.retention_records for select to authenticated
  using (public.can_oversee_branch(business_id, branch_id));

create policy notifications_read on public.notifications for select to authenticated
  using (user_id = auth.uid());
create policy notifications_mark_read on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- ---------- Policies: portfolios (readable by the public via storage; table limited to the business) ----------
create policy portfolio_read on public.portfolio_images for select to authenticated
  using (public.is_business_member(business_id));
create policy portfolio_tech_insert on public.portfolio_images for insert to authenticated
  with check (technician_id = auth.uid() and public.is_branch_member_technician(business_id));
create policy portfolio_tech_delete on public.portfolio_images for delete to authenticated
  using (technician_id = auth.uid());

-- ---------- Rules enforced at the database level ----------
-- Manager roles must match the management structure the owner chose.
create function public.check_manager_structure() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare s public.management_structure;
begin
  if new.role = 'manager' then
    select management into s from public.businesses where id = new.business_id;
    if s = 'none' then
      raise exception 'This business has no manager role. The owner must enable one first.';
    elsif new.manager_scope = 'overall' and s not in ('overall', 'both') then
      raise exception 'This business does not use an overall manager.';
    elsif new.manager_scope = 'branch' and s not in ('branch', 'both') then
      raise exception 'This business does not use branch managers.';
    end if;
  end if;
  return new;
end $$;
create trigger manager_structure_check before insert or update on public.business_memberships
  for each row execute function public.check_manager_structure();

-- ---------- Audit log: append only ----------
create function public.audit_block_changes() returns trigger
language plpgsql as $$
begin
  raise exception 'The audit log is append-only. Entries cannot be changed or deleted.';
end $$;
create trigger audit_no_update_delete before update or delete on public.audit_logs
  for each row execute function public.audit_block_changes();
create trigger audit_no_truncate before truncate on public.audit_logs
  for each statement execute function public.audit_block_changes();

create function public.audit_row() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_row jsonb := to_jsonb(coalesce(new, old));
  v_biz uuid;
  v_br uuid;
  v_actor uuid := auth.uid();
  v_label text;
begin
  v_biz := coalesce((v_row ->> 'business_id')::uuid, case when tg_table_name = 'businesses' then (v_row ->> 'id')::uuid end);
  v_br := (v_row ->> 'branch_id')::uuid;
  if tg_table_name = 'branches' then v_br := (v_row ->> 'id')::uuid; end if;
  select coalesce(p.full_name, 'unknown') || ' (' || coalesce(m.role::text, 'user') || ')'
    into v_label
    from public.profiles p
    left join public.business_memberships m on m.user_id = p.id and m.business_id = v_biz
    where p.id = v_actor;
  insert into public.audit_logs (business_id, branch_id, actor_id, actor_label, action, table_name, record_id, old_values, new_values)
  values (v_biz, v_br, v_actor, coalesce(v_label, 'system'), lower(tg_op), tg_table_name, v_row ->> 'id',
          case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end,
          case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end);
  return coalesce(new, old);
end $$;

do $$
declare t text;
begin
  -- clients is deliberately NOT audited: it holds personal data that is deleted after a clean day.
  foreach t in array array['businesses', 'business_settings', 'branches', 'business_memberships', 'branch_memberships',
    'services', 'commission_rules', 'jobs', 'job_assignments', 'payments', 'commissions', 'platform_fees',
    'cash_drawers', 'cash_transactions', 'discrepancies', 'portfolio_images'] loop
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function public.audit_row()', t);
  end loop;
end $$;
