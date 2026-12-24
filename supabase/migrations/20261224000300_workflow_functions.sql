-- Workflow functions. These are the ONLY way jobs, payments, cash, sessions and discrepancies change.
-- Each one checks who is calling. Functions marked "server only" are granted to service_role alone.

-- ---------- Internal helpers (not callable by app users) ----------
create function public.branch_tz(p_branch uuid) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(br.timezone, b.timezone)
  from public.branches br join public.businesses b on b.id = br.business_id
  where br.id = p_branch;
$$;

create function public.branch_date(p_branch uuid, p_at timestamptz default now()) returns date
language sql stable security definer set search_path = public, pg_temp as $$
  select (p_at at time zone public.branch_tz(p_branch))::date;
$$;

create function public.cash_allowed(p_branch uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(br.cash_enabled, s.cash_enabled)
  from public.branches br join public.business_settings s on s.business_id = br.business_id
  where br.id = p_branch;
$$;

create function public.log_event(p_biz uuid, p_br uuid, p_action text, p_record text default null, p_reason text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v_label text;
begin
  select coalesce(p.full_name, 'unknown') || ' (' || coalesce(m.role::text, 'user') || ')' into v_label
  from public.profiles p left join public.business_memberships m on m.user_id = p.id and m.business_id = p_biz
  where p.id = auth.uid();
  insert into public.audit_logs (business_id, branch_id, actor_id, actor_label, action, table_name, record_id, reason)
  values (p_biz, p_br, auth.uid(), coalesce(v_label, 'system'), p_action, 'event', p_record, p_reason);
end $$;

create function public.change_job_status(p_job uuid, p_to public.job_status, p_reason text default null)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare j public.jobs;
begin
  select * into j from public.jobs where id = p_job for update;
  insert into public.job_status_history (job_id, business_id, branch_id, from_status, to_status, changed_by, reason)
  values (j.id, j.business_id, j.branch_id, j.status, p_to, auth.uid(), p_reason);
  update public.jobs set status = p_to, updated_at = now() where id = p_job;
end $$;

-- Who is alerted: the owner, an overall manager, and the manager of this branch.
create function public.alert_recipients(p_biz uuid, p_br uuid) returns setof uuid
language sql stable security definer set search_path = public, pg_temp as $$
  select owner_id from public.businesses where id = p_biz
  union
  select m.user_id from public.business_memberships m
  where m.business_id = p_biz and m.role = 'manager' and m.is_active
    and (m.manager_scope = 'overall'
         or (m.manager_scope = 'branch' and exists
             (select 1 from public.branch_memberships x where x.branch_id = p_br and x.user_id = m.user_id)));
$$;

create function public.open_discrepancy(p_branch uuid, p_date date, p_key text, p_category text, p_detail text, p_job uuid default null)
returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; v_id uuid; v_ref text; r uuid;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  insert into public.discrepancies (business_id, branch_id, business_date, dedupe_key, category, detail, job_id)
  values (v_biz, p_branch, p_date, p_key, p_category, p_detail, p_job)
  on conflict (branch_id, dedupe_key) do nothing
  returning id, ref into v_id, v_ref;
  if v_id is null then return false; end if;
  insert into public.investigation_history (discrepancy_id, business_id, branch_id, action, note)
  values (v_id, v_biz, p_branch, 'detected', 'Detected: ' || p_detail);
  for r in select * from public.alert_recipients(v_biz, p_branch) loop
    insert into public.notifications (business_id, branch_id, user_id, kind, discrepancy_id, message)
    values (v_biz, p_branch, r, 'discrepancy', v_id, p_category || ' (' || v_ref || ')');
  end loop;
  return true;
end $$;

-- Marks a job paid and cleared, then records commission and platform fee. Called only by the payment functions.
create function public.settle_job(p_job uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare j public.jobs; v_rate numeric(5, 2); v_fee numeric(5, 2);
begin
  select * into j from public.jobs where id = p_job for update;
  perform public.change_job_status(p_job, 'paid', 'Payment confirmed');
  perform public.change_job_status(p_job, 'cleared', 'Service verified and payment confirmed');

  select rate_percent into v_rate from public.commission_rules
   where business_id = j.business_id and effective_from <= now() order by effective_from desc limit 1;
  insert into public.commissions (business_id, branch_id, job_id, technician_id, basis_amount, rate_percent, amount)
  values (j.business_id, j.branch_id, j.id, j.technician_id, j.price, coalesce(v_rate, 0),
          round(j.price * coalesce(v_rate, 0) / 100, 2))
  on conflict (job_id) do nothing;

  select platform_fee_percent into v_fee from public.business_settings where business_id = j.business_id;
  if coalesce(v_fee, 0) > 0 then
    insert into public.platform_fees (business_id, branch_id, job_id, basis_amount, rate_percent, amount)
    values (j.business_id, j.branch_id, j.id, j.price, v_fee, round(j.price * v_fee / 100, 2))
    on conflict (job_id) do nothing;
  end if;
end $$;

create function public.purge_client_data(p_branch uuid, p_date date) returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare n integer; v_biz uuid;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  with gone as (
    delete from public.clients c
    where c.branch_id = p_branch
      and exists (select 1 from public.jobs j where j.client_id = c.id and j.status = 'cleared'
                  and public.branch_date(p_branch, j.created_at) = p_date)
      and not exists (select 1 from public.discrepancies d
                      join public.jobs j2 on j2.id = d.job_id
                      where j2.client_id = c.id and d.status = 'open')
    returning 1)
  select count(*) into n from gone;
  insert into public.retention_records (business_id, branch_id, business_date, action, rows_affected)
  values (v_biz, p_branch, p_date, 'client_details_deleted', n);
  return n;
end $$;

-- ---------- Business creation ----------
create function public.create_business(p_name text, p_branch_name text default 'Main branch') returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; v_br uuid;
begin
  if auth.uid() is null then raise exception 'Sign in first.'; end if;
  insert into public.profiles (id) values (auth.uid()) on conflict do nothing;
  insert into public.businesses (name, owner_id) values (p_name, auth.uid()) returning id into v_biz;
  insert into public.business_settings (business_id) values (v_biz);
  insert into public.business_memberships (business_id, user_id, role) values (v_biz, auth.uid(), 'owner');
  insert into public.branches (business_id, name) values (v_biz, p_branch_name) returning id into v_br;
  insert into public.commission_rules (business_id, rate_percent, created_by) values (v_biz, 0, auth.uid());
  return v_biz;
end $$;

-- ---------- Technician check-in (QR + technician ID, one device) ----------
create function public.issue_activation_token(p_branch uuid, p_technician uuid) returns text
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; v_token text;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if not public.is_branch_staff(v_biz, p_branch, 'receptionist') then
    raise exception 'Only a receptionist at this branch can issue a QR code.';
  end if;
  if not exists (select 1 from public.business_memberships m
                 join public.branch_memberships x on x.business_id = m.business_id and x.user_id = m.user_id
                 where m.business_id = v_biz and m.user_id = p_technician and m.role = 'technician'
                   and m.is_active and x.branch_id = p_branch) then
    raise exception 'That technician does not work at this branch.';
  end if;
  update public.technician_activation_tokens set expires_at = now()
   where technician_id = p_technician and used_at is null and expires_at > now();
  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.technician_activation_tokens (business_id, branch_id, technician_id, token_hash, issued_by, expires_at)
  values (v_biz, p_branch, p_technician, encode(sha256(convert_to(v_token, 'utf8')), 'hex'), auth.uid(), now() + interval '2 minutes');
  perform public.log_event(v_biz, p_branch, 'QR code issued after confirming the technician is present', p_technician::text);
  return v_token;
end $$;

create function public.activate_technician(p_token text, p_tech_code text, p_device text) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare t public.technician_activation_tokens; v_code text; v_session uuid;
begin
  select * into t from public.technician_activation_tokens
   where token_hash = encode(sha256(convert_to(p_token, 'utf8')), 'hex')
     and used_at is null and expires_at > now() and technician_id = auth.uid()
   for update;
  if not found then raise exception 'This QR code is invalid, expired or already used.'; end if;
  select tech_code into v_code from public.business_memberships
   where business_id = t.business_id and user_id = auth.uid() and role = 'technician' and is_active;
  if v_code is null or upper(trim(p_tech_code)) <> upper(v_code) then
    raise exception 'That technician ID does not match this sign-in.';
  end if;
  if coalesce(trim(p_device), '') = '' then raise exception 'Device is required.'; end if;
  update public.technician_activation_tokens set used_at = now() where id = t.id;
  begin
    insert into public.technician_sessions (business_id, branch_id, technician_id, device_id, confirmed_by)
    values (t.business_id, t.branch_id, auth.uid(), p_device, t.issued_by) returning id into v_session;
  exception when unique_violation then
    raise exception 'This technician is already signed in on another device.';
  end;
  perform public.log_event(t.business_id, t.branch_id, 'Technician signed in on a device', p_device);
  return v_session;
end $$;

-- Owner ends a technician's session (lost phone, device change).
create function public.revoke_technician_session(p_technician uuid, p_branch uuid) returns integer
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; n integer;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if not public.is_owner(v_biz) then raise exception 'Only the owner can end a technician session.'; end if;
  update public.technician_sessions set ended_at = now(), ended_reason = 'revoked_by_owner'
   where business_id = v_biz and technician_id = p_technician and ended_at is null;
  get diagnostics n = row_count;
  perform public.log_event(v_biz, p_branch, 'Technician session revoked by owner', p_technician::text);
  return n;
end $$;

-- ---------- Jobs ----------
create function public.create_job(p_branch uuid, p_service uuid, p_client_name text, p_client_phone text,
                                  p_note text, p_technician uuid) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; s public.services; v_client uuid; v_job uuid;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if v_biz is null or not public.is_branch_staff(v_biz, p_branch, 'receptionist') then
    raise exception 'Only a receptionist at this branch can create jobs.';
  end if;
  if coalesce(trim(p_client_name), '') = '' then raise exception 'Client name is required.'; end if;
  select * into s from public.services where id = p_service and business_id = v_biz and is_active;
  if not found then raise exception 'That service is not available.'; end if;
  if not exists (select 1 from public.technician_sessions ts
                 where ts.technician_id = p_technician and ts.branch_id = p_branch and ts.ended_at is null) then
    raise exception 'That technician has not checked in at this branch today.';
  end if;
  insert into public.clients (business_id, branch_id, name, phone, created_by)
  values (v_biz, p_branch, trim(p_client_name), p_client_phone, auth.uid()) returning id into v_client;
  insert into public.jobs (business_id, branch_id, client_id, service_id, service_name, price, created_by, technician_id, inspiration_note)
  values (v_biz, p_branch, v_client, s.id, s.name, s.price, auth.uid(), p_technician, p_note) returning id into v_job;
  insert into public.job_assignments (job_id, business_id, branch_id, technician_id, assigned_by, reason)
  values (v_job, v_biz, p_branch, p_technician, auth.uid(), 'Assigned at registration');
  insert into public.job_status_history (job_id, business_id, branch_id, from_status, to_status, changed_by, reason)
  values (v_job, v_biz, p_branch, null, 'created', auth.uid(), 'Price ' || s.price || ' quoted to the client'),
         (v_job, v_biz, p_branch, 'created', 'assigned', auth.uid(), null);
  return v_job;
end $$;

create function public.technician_set_status(p_job uuid, p_to public.job_status) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare j public.jobs;
begin
  select * into j from public.jobs where id = p_job;
  if not found or j.technician_id <> auth.uid() then raise exception 'This job is not assigned to you.'; end if;
  if not exists (select 1 from public.technician_sessions
                 where technician_id = auth.uid() and branch_id = j.branch_id and ended_at is null) then
    raise exception 'Sign in for the day first.';
  end if;
  if not ((j.status = 'assigned' and p_to = 'accepted')
       or (j.status = 'accepted' and p_to = 'in_progress')
       or (j.status = 'in_progress' and p_to = 'submitted_for_verification')) then
    raise exception 'A job cannot go from % to %.', j.status, p_to;
  end if;
  perform public.change_job_status(p_job, p_to);
end $$;

create function public.verify_job(p_job uuid, p_accept boolean, p_reason text default null) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare j public.jobs;
begin
  select * into j from public.jobs where id = p_job;
  if not found or not public.is_branch_staff(j.business_id, j.branch_id, 'receptionist') then
    raise exception 'Only a receptionist at this branch can verify work.';
  end if;
  if j.status <> 'submitted_for_verification' then raise exception 'This job has no submitted work to verify.'; end if;
  if p_accept then
    update public.jobs set verified_by = auth.uid(), verified_at = now() where id = p_job;
    perform public.change_job_status(p_job, 'verified', p_reason);
    perform public.change_job_status(p_job, 'awaiting_payment');
  else
    if coalesce(trim(p_reason), '') = '' then raise exception 'Give a reason for returning the work.'; end if;
    perform public.change_job_status(p_job, 'in_progress', 'Returned for correction: ' || p_reason);
  end if;
end $$;

-- ---------- Cash ----------
create function public.open_cash_drawer(p_branch uuid, p_opening numeric) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; v_id uuid;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if not public.is_branch_staff(v_biz, p_branch, 'receptionist') then raise exception 'Only a receptionist at this branch can open the drawer.'; end if;
  insert into public.cash_drawers (business_id, branch_id, business_date, opening_balance, opened_by)
  values (v_biz, p_branch, public.branch_date(p_branch), p_opening, auth.uid()) returning id into v_id;
  return v_id;
exception when unique_violation then
  raise exception 'The drawer is already open for today.';
end $$;

create function public.close_cash_drawer(p_branch uuid, p_counted numeric) returns numeric
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; d public.cash_drawers; v_expected numeric;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if not public.is_branch_staff(v_biz, p_branch, 'receptionist') then raise exception 'Only a receptionist at this branch can close the drawer.'; end if;
  select * into d from public.cash_drawers where branch_id = p_branch and business_date = public.branch_date(p_branch) for update;
  if not found then raise exception 'No drawer is open for today.'; end if;
  if d.closed_at is not null then raise exception 'The drawer is already closed.'; end if;
  update public.cash_drawers set counted_balance = p_counted, closed_by = auth.uid(), closed_at = now() where id = d.id;
  select d.opening_balance + coalesce(sum(case kind when 'collection' then amount when 'handover' then -amount else amount end), 0)
    into v_expected from public.cash_transactions where drawer_id = d.id;
  return p_counted - v_expected; -- negative is a shortage
end $$;

create function public.record_cash_payment(p_job uuid) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare j public.jobs; d public.cash_drawers; v_pay uuid;
begin
  select * into j from public.jobs where id = p_job for update;
  if not found or not public.is_branch_staff(j.business_id, j.branch_id, 'receptionist') then
    raise exception 'Only a receptionist at this branch can record cash.';
  end if;
  if not public.cash_allowed(j.branch_id) then raise exception 'Cash payments are switched off for this branch.'; end if;
  if j.status <> 'awaiting_payment' then raise exception 'This job is not waiting for payment.'; end if;
  select * into d from public.cash_drawers
   where branch_id = j.branch_id and business_date = public.branch_date(j.branch_id) and closed_at is null;
  if not found then raise exception 'Open today''s cash drawer first.'; end if;
  insert into public.payments (business_id, branch_id, job_id, method, amount, status, recorded_by, confirmed_at)
  values (j.business_id, j.branch_id, j.id, 'cash', j.price, 'paid', auth.uid(), now()) returning id into v_pay;
  insert into public.cash_transactions (drawer_id, business_id, branch_id, job_id, kind, amount, recorded_by)
  values (d.id, j.business_id, j.branch_id, j.id, 'collection', j.price, auth.uid());
  perform public.settle_job(j.id);
  return v_pay;
end $$;

-- ---------- M-Pesa confirmation (SERVER ONLY, PROVISIONAL until the Safaricom arrangement is confirmed) ----------
-- Called by the server after it has verified the callback with Safaricom. Receptionists cannot call it.
create function public.confirm_mpesa_payment(p_business uuid, p_branch uuid, p_receipt text, p_amount numeric,
                                             p_job uuid, p_occurred timestamptz, p_source text, p_raw jsonb default null)
returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare tx public.mpesa_transactions; j public.jobs; v_pay uuid; v_br uuid := p_branch;
begin
  if p_job is not null then
    select * into j from public.jobs where id = p_job and business_id = p_business for update;
    if found then v_br := j.branch_id; end if;
  end if;
  insert into public.mpesa_transactions (business_id, branch_id, receipt_code, amount, occurred_at, source, raw)
  values (p_business, v_br, upper(trim(p_receipt)), p_amount, coalesce(p_occurred, now()), p_source, p_raw)
  on conflict (business_id, receipt_code) do nothing returning * into tx;
  if tx.id is null then
    select * into tx from public.mpesa_transactions where business_id = p_business and receipt_code = upper(trim(p_receipt));
    if tx.matched_job_id is not null and (p_job is null or tx.matched_job_id = p_job) then return 'duplicate'; end if;
    if tx.matched_job_id is not null and tx.matched_job_id <> p_job and v_br is not null then
      perform public.open_discrepancy(v_br, public.branch_date(v_br), 'dup:' || tx.receipt_code, 'Receipt reused for another job',
        'Receipt ' || tx.receipt_code || ' already paid another job and was presented again.', p_job);
      return 'duplicate_other_job';
    end if;
  end if;
  if j.id is null or j.status <> 'awaiting_payment' then return 'unmatched'; end if; -- the daily check flags it
  if p_amount <> j.price then
    perform public.open_discrepancy(j.branch_id, public.branch_date(j.branch_id), 'amt:' || tx.receipt_code, 'Amount mismatch',
      'Receipt ' || tx.receipt_code || ' was for ' || p_amount || ' but ' || j.ref || ' is ' || j.price || '.', j.id);
    return 'mismatch';
  end if;
  insert into public.payments (business_id, branch_id, job_id, method, amount, status, mpesa_receipt, confirmed_at)
  values (j.business_id, j.branch_id, j.id, 'mpesa', p_amount, 'paid', tx.receipt_code, now()) returning id into v_pay;
  insert into public.payment_events (business_id, payment_id, event_type, payload) values (j.business_id, v_pay, 'confirmed', p_raw);
  update public.mpesa_transactions set matched_job_id = j.id, branch_id = j.branch_id where id = tx.id;
  perform public.settle_job(j.id);
  return 'cleared';
end $$;

-- ---------- Discrepancies ----------
create function public.resolve_discrepancy(p_id uuid, p_cause text, p_resolution text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare d public.discrepancies;
begin
  select * into d from public.discrepancies where id = p_id for update;
  if not found or not public.can_oversee_branch(d.business_id, d.branch_id) then
    raise exception 'You cannot resolve this discrepancy.';
  end if;
  if d.status <> 'open' then raise exception 'This discrepancy is already resolved.'; end if;
  if coalesce(trim(p_cause), '') = '' or coalesce(trim(p_resolution), '') = '' then
    raise exception 'Record the cause and how it was solved.';
  end if;
  update public.discrepancies set status = 'resolved', cause = p_cause, resolution = p_resolution,
         resolved_by = auth.uid(), resolved_at = now() where id = p_id;
  insert into public.investigation_history (discrepancy_id, business_id, branch_id, actor_id, action, note)
  values (p_id, d.business_id, d.branch_id, auth.uid(), 'resolved', 'Cause: ' || p_cause || '. Solved by: ' || p_resolution);
  if not exists (select 1 from public.discrepancies where branch_id = d.branch_id and business_date = d.business_date and status = 'open') then
    perform public.purge_client_data(d.branch_id, d.business_date);
  end if;
end $$;

create function public.reopen_discrepancy(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare d public.discrepancies; r uuid;
begin
  select * into d from public.discrepancies where id = p_id for update;
  if not found or not public.is_owner(d.business_id) then raise exception 'Only the owner can reopen a discrepancy.'; end if;
  if d.status <> 'resolved' then raise exception 'Only a resolved discrepancy can be reopened.'; end if;
  update public.discrepancies set status = 'open', reopened_count = reopened_count + 1 where id = p_id;
  insert into public.investigation_history (discrepancy_id, business_id, branch_id, actor_id, action, note)
  values (p_id, d.business_id, d.branch_id, auth.uid(), 'reopened', coalesce(p_reason, 'Reopened by the owner'));
  for r in select * from public.alert_recipients(d.business_id, d.branch_id) loop
    insert into public.notifications (business_id, branch_id, user_id, kind, discrepancy_id, message)
    values (d.business_id, d.branch_id, r, 'discrepancy', p_id, 'Reopened: ' || d.category || ' (' || d.ref || ')');
  end loop;
end $$;

-- ---------- Daily reconciliation (SERVER ONLY, run at each branch's cutoff) ----------
create function public.run_reconciliation(p_branch uuid, p_date date) returns text
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_biz uuid; r record; d public.cash_drawers; v_expected numeric; v_open integer; v_status text;
begin
  select business_id into v_biz from public.branches where id = p_branch;
  if v_biz is null then raise exception 'Unknown branch.'; end if;

  for r in select * from public.mpesa_transactions t
           where t.business_id = v_biz and t.branch_id = p_branch and t.matched_job_id is null
             and public.branch_date(p_branch, t.occurred_at) = p_date loop
    perform public.open_discrepancy(p_branch, p_date, 'till:' || r.receipt_code, 'Payment received but not matched to a job',
      'Till payment ' || r.receipt_code || ' of ' || r.amount || ' has no job.');
  end loop;

  for r in select * from public.jobs j
           where j.branch_id = p_branch and j.status in ('verified', 'awaiting_payment', 'paid')
             and public.branch_date(p_branch, j.created_at) = p_date loop
    perform public.open_discrepancy(p_branch, p_date, 'job:' || r.id, 'Job without verified payment',
      r.ref || ' (' || r.service_name || ', ' || r.price || ') has no confirmed payment at close.', r.id);
  end loop;

  select * into d from public.cash_drawers where branch_id = p_branch and business_date = p_date;
  if found then
    select d.opening_balance + coalesce(sum(case kind when 'collection' then amount when 'handover' then -amount else amount end), 0)
      into v_expected from public.cash_transactions where drawer_id = d.id;
    if d.counted_balance is null then
      perform public.open_discrepancy(p_branch, p_date, 'cash:uncounted', 'Cash drawer not counted',
        'The drawer was not counted at close. Expected ' || v_expected || '.');
    elsif d.counted_balance <> v_expected then
      perform public.open_discrepancy(p_branch, p_date, 'cash:' || d.counted_balance,
        case when d.counted_balance < v_expected then 'Cash shortage' else 'Cash surplus' end,
        'Counted ' || d.counted_balance || ' against expected ' || v_expected || '.');
    end if;
  end if;

  select count(*) into v_open from public.discrepancies where branch_id = p_branch and business_date = p_date and status = 'open';
  v_status := case when v_open = 0 then 'clean' else 'discrepancy' end;
  insert into public.reconciliations (business_id, branch_id, business_date, status) values (v_biz, p_branch, p_date, v_status)
  on conflict (branch_id, business_date) do update set status = excluded.status, run_at = now();

  if v_status = 'clean' then perform public.purge_client_data(p_branch, p_date); end if;

  update public.technician_sessions set ended_at = now(), ended_reason = 'end_of_day'
   where branch_id = p_branch and ended_at is null;
  insert into public.audit_logs (business_id, branch_id, action, table_name, record_id)
  values (v_biz, p_branch, 'Reconciliation ' || v_status, 'reconciliations', p_date::text);
  return v_status;
end $$;

-- ---------- Who may run what ----------
revoke execute on all functions in schema public from public, anon, authenticated;

-- Used inside row policies, so signed-in users need to be able to call them.
grant execute on function
  public.is_owner(uuid), public.is_manager(uuid), public.is_overall_manager(uuid), public.is_business_member(uuid),
  public.can_oversee_branch(uuid, uuid), public.can_oversee_business(uuid), public.is_branch_staff(uuid, uuid, public.app_role),
  public.can_access_branch(uuid, uuid), public.profile_visible(uuid), public.is_branch_member_technician(uuid)
to authenticated;

-- The actions people can take from the app.
grant execute on function
  public.create_business(text, text),
  public.issue_activation_token(uuid, uuid), public.activate_technician(text, text, text),
  public.revoke_technician_session(uuid, uuid),
  public.create_job(uuid, uuid, text, text, text, uuid), public.technician_set_status(uuid, public.job_status),
  public.verify_job(uuid, boolean, text),
  public.open_cash_drawer(uuid, numeric), public.close_cash_drawer(uuid, numeric), public.record_cash_payment(uuid),
  public.resolve_discrepancy(uuid, text, text), public.reopen_discrepancy(uuid, text)
to authenticated;

-- Server only. Never callable from a browser.
grant execute on function
  public.confirm_mpesa_payment(uuid, uuid, text, numeric, uuid, timestamptz, text, jsonb),
  public.run_reconciliation(uuid, date)
to service_role;
