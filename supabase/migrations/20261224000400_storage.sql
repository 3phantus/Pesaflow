-- Photo storage. Two buckets with separate rules.
--   job-evidence           PRIVATE   path: <business_id>/<branch_id>/<job_id>/<file>
--   technician-portfolios  PUBLIC    path: <business_id>/<technician_user_id>/<file>
-- Deleting job evidence for retention is done by the server (service_role), never by app users.

insert into storage.buckets (id, name, public)
values ('job-evidence', 'job-evidence', false), ('technician-portfolios', 'technician-portfolios', true)
on conflict (id) do nothing;

create function public.evidence_path_ok(p_name text, p_write boolean) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  parts text[] := string_to_array(p_name, '/');
  v_biz uuid; v_br uuid; v_job uuid;
begin
  if array_length(parts, 1) < 4 then return false; end if;
  begin
    v_biz := parts[1]::uuid; v_br := parts[2]::uuid; v_job := parts[3]::uuid;
  exception when invalid_text_representation then return false;
  end;
  -- the path must point at a real job in that branch and business
  if not exists (select 1 from public.jobs where id = v_job and business_id = v_biz and branch_id = v_br) then
    return false;
  end if;
  if p_write then
    return public.is_branch_staff(v_biz, v_br, 'receptionist')
        or exists (select 1 from public.jobs where id = v_job and technician_id = auth.uid());
  end if;
  return public.can_oversee_branch(v_biz, v_br)
      or public.is_branch_staff(v_biz, v_br, 'receptionist')
      or exists (select 1 from public.jobs where id = v_job and technician_id = auth.uid());
end $$;

create function public.portfolio_path_ok(p_name text) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare parts text[] := string_to_array(p_name, '/'); v_biz uuid;
begin
  if array_length(parts, 1) < 3 then return false; end if;
  begin v_biz := parts[1]::uuid; exception when invalid_text_representation then return false; end;
  return parts[2] = auth.uid()::text and public.is_branch_member_technician(v_biz);
end $$;

grant execute on function public.evidence_path_ok(text, boolean), public.portfolio_path_ok(text) to authenticated;

create policy evidence_read on storage.objects for select to authenticated
  using (bucket_id = 'job-evidence' and public.evidence_path_ok(name, false));
create policy evidence_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'job-evidence' and public.evidence_path_ok(name, true));
-- No update or delete policy for evidence: users cannot remove job evidence.

create policy portfolio_public_read on storage.objects for select to anon, authenticated
  using (bucket_id = 'technician-portfolios');
create policy portfolio_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'technician-portfolios' and public.portfolio_path_ok(name));
create policy portfolio_remove_own on storage.objects for delete to authenticated
  using (bucket_id = 'technician-portfolios' and public.portfolio_path_ok(name));
