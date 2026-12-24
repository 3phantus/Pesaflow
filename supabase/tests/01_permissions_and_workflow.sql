-- LOCAL TESTS. Run after 00_local_bootstrap.sql and all migrations, on a throwaway database.
-- Each check prints PASS, or stops the script with FAIL.
\set ON_ERROR_STOP on
\set QUIET on
set client_min_messages = notice;

create schema t;
grant usage on schema t to public;
create table t.ids (name text primary key, id uuid not null);
grant select on t.ids to public;
create function t.id(n text) returns uuid language sql stable as $$ select id from t.ids where name = n $$;
create function t.su() returns void language plpgsql as $$ begin reset role; end $$;
create function t.as_user(n text) returns void language plpgsql as $$
begin reset role; perform set_config('request.jwt.claim.sub', t.id(n)::text, false); set role authenticated; end $$;
create function t.as_server() returns void language plpgsql as $$ begin reset role; set role service_role; end $$;
create function t.check(n text, ok boolean) returns void language plpgsql as $$
begin if ok is not true then raise exception 'FAIL: %', n; end if; raise notice 'PASS: %', n; end $$;
create function t.fails(q text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return true; end $$;
grant execute on all functions in schema t to public;

-- ---- people ----
insert into t.ids select n, gen_random_uuid() from unnest(array['owner','owner2','mgr_all','mgr_west','mgr_rong','rec_w','rec_r','tech_a','tech_b','tech_r','outsider']) n;
insert into auth.users select id, name || '@test.local' from t.ids;
insert into public.profiles (id, full_name) select id, name from t.ids;

-- ---- owner creates the business ----
select t.as_user('owner');
select public.create_business('ABC Spa', 'Westlands') as biz_id \gset
select t.su();
insert into t.ids values ('biz', :'biz_id');
insert into t.ids select 'west', id from public.branches where business_id = t.id('biz');

select t.as_user('owner2');
select public.create_business('Other Salon', 'Main') as biz2_id \gset
select t.su();
insert into t.ids values ('biz2', :'biz2_id');

select t.as_user('owner');
select t.check('manager blocked while the business has no manager structure',
  t.fails(format($q$insert into public.business_memberships (business_id,user_id,role,manager_scope) values (%L,%L,'manager','overall')$q$, t.id('biz'), t.id('mgr_all'))));
update public.businesses set management = 'both' where id = t.id('biz');
insert into public.branches (business_id, name) values (t.id('biz'), 'Rongai');
select t.su();
insert into t.ids select 'rong', id from public.branches where business_id = t.id('biz') and name = 'Rongai';

select t.as_user('owner');
insert into public.business_memberships (business_id, user_id, role, manager_scope, tech_code)
select t.id('biz'), t.id(n), r::public.app_role, s::public.manager_scope, c
from (values ('mgr_all','manager','overall',null),('mgr_west','manager','branch',null),('mgr_rong','manager','branch',null),
             ('rec_w','receptionist',null,null),('rec_r','receptionist',null,null),
             ('tech_a','technician',null,'T-010'),('tech_b','technician',null,'T-011'),('tech_r','technician',null,'T-012')) v(n, r, s, c);
insert into public.branch_memberships (business_id, branch_id, user_id)
select t.id('biz'), t.id(b), t.id(n) from (values ('west','mgr_west'),('rong','mgr_rong'),('west','rec_w'),('rong','rec_r'),
  ('west','tech_a'),('west','tech_b'),('rong','tech_r')) v(b, n);
insert into public.services (business_id, name, price) values (t.id('biz'), 'Gel polish', 800), (t.id('biz'), 'Builder gel', 1800);
insert into public.commission_rules (business_id, rate_percent, created_by) values (t.id('biz'), 30, t.id('owner'));
select t.su();
insert into t.ids select 'gel', id from public.services where name = 'Gel polish' and business_id = t.id('biz');
insert into t.ids select 'builder', id from public.services where name = 'Builder gel' and business_id = t.id('biz');
select t.check('one person cannot hold two roles in a business',
  t.fails(format($q$insert into public.business_memberships (business_id,user_id,role) values (%L,%L,'receptionist')$q$, t.id('biz'), t.id('owner'))));

-- ---- who can change configuration ----
select t.as_user('mgr_all');
select t.check('manager cannot add a service', t.fails(format($q$insert into public.services (business_id,name,price) values (%L,'Free',0)$q$, t.id('biz'))));
select t.check('manager cannot change the commission rule', t.fails(format($q$insert into public.commission_rules (business_id,rate_percent,created_by) values (%L,99,%L)$q$, t.id('biz'), t.id('mgr_all'))));
update public.business_settings set cash_enabled = false where business_id = t.id('biz');
select t.su();
select t.check('manager cannot switch cash off', (select cash_enabled from public.business_settings where business_id = t.id('biz')));
select t.as_user('rec_w');
select t.check('receptionist cannot add a service', t.fails(format($q$insert into public.services (business_id,name,price) values (%L,'Free',0)$q$, t.id('biz'))));
select t.check('receptionist cannot add staff', t.fails(format($q$insert into public.business_memberships (business_id,user_id,role) values (%L,%L,'receptionist')$q$, t.id('biz'), t.id('outsider'))));

-- ---- technician check-in: QR + ID + one device ----
select t.as_user('rec_w');
select public.issue_activation_token(t.id('west'), t.id('tech_a')) as tok_a \gset
select t.as_user('rec_r');
select t.check('receptionist cannot issue a QR for a branch they do not work at', t.fails(format('select public.issue_activation_token(%L,%L)', t.id('west'), t.id('tech_a'))));
select t.as_user('tech_a');
select t.check('wrong technician ID is refused', t.fails(format($q$select public.activate_technician(%L,'T-099','Phone A')$q$, :'tok_a')));
select public.activate_technician(:'tok_a', 't-010', 'Phone A') is not null as ok \gset
select t.check('technician signs in with QR and ID', :'ok');
select t.check('the QR code cannot be used twice', t.fails(format($q$select public.activate_technician(%L,'T-010','Phone B')$q$, :'tok_a')));
select t.as_user('rec_w');
select public.issue_activation_token(t.id('west'), t.id('tech_a')) as tok_a2 \gset
select t.as_user('tech_a');
select t.check('a second device is refused while the first is active', t.fails(format($q$select public.activate_technician(%L,'T-010','Phone B')$q$, :'tok_a2')));
select t.as_user('tech_b');
select t.check('technician B cannot use technician A QR code', t.fails(format($q$select public.activate_technician(%L,'T-011','Phone C')$q$, :'tok_a2')));
select t.as_user('rec_w');
select public.issue_activation_token(t.id('west'), t.id('tech_b')) as tok_b \gset
select t.as_user('tech_b');
select public.activate_technician(:'tok_b', 'T-011', 'Phone C') is not null as ok \gset
select t.check('technician B signs in', :'ok');
select t.as_user('tech_b');
select t.check('technician cannot revoke sessions', t.fails(format('select public.revoke_technician_session(%L,%L)', t.id('tech_a'), t.id('west'))));

-- ---- creating and running a job ----
select t.as_user('rec_r');
select t.check('receptionist cannot create a job at another branch',
  t.fails(format($q$select public.create_job(%L,%L,'X','07',null,%L)$q$, t.id('west'), t.id('gel'), t.id('tech_a'))));
select t.as_user('rec_w');
select public.create_job(t.id('west'), t.id('gel'), 'Wanjiku', '0700000001', 'Deep red', t.id('tech_a')) as job1 \gset
select t.check('job is created and assigned from the start', (select status = 'assigned' and price = 800 from public.jobs where id = :'job1'));

select t.as_user('tech_a');
select t.check('technician sees only their own jobs', (select count(*) = 1 from public.jobs));
select t.check('technician cannot see client details', (select count(*) = 0 from public.clients));
select t.check('technician cannot edit a job directly', t.fails(format($q$update public.jobs set status='cleared' where id=%L$q$, :'job1')));
select t.check('technician cannot skip steps', t.fails(format($q$select public.technician_set_status(%L,'submitted_for_verification')$q$, :'job1')));
select public.technician_set_status(:'job1', 'accepted');
select public.technician_set_status(:'job1', 'in_progress');
select public.technician_set_status(:'job1', 'submitted_for_verification');
select t.as_user('tech_b');
select t.check('another technician cannot touch the job', t.fails(format($q$select public.technician_set_status(%L,'accepted')$q$, :'job1')));
select t.check('another technician sees none of it', (select count(*) = 0 from public.jobs));

select t.as_user('rec_w');
select t.check('work cannot be accepted without a reason when rejected', t.fails(format('select public.verify_job(%L,false,null)', :'job1')));
select public.verify_job(:'job1', true);
select t.check('job now awaits payment', (select status = 'awaiting_payment' from public.jobs where id = :'job1'));
select t.check('receptionist cannot write payments directly', t.fails(format($q$insert into public.payments (business_id,branch_id,job_id,method,amount,status) values (%L,%L,%L,'mpesa',800,'paid')$q$, t.id('biz'), t.id('west'), :'job1')));
select t.check('receptionist cannot confirm an M-Pesa payment',
  t.fails(format($q$select public.confirm_mpesa_payment(%L,%L,'FAKE123',800,%L,now(),'stk_callback',null)$q$, t.id('biz'), t.id('west'), :'job1')));
select t.check('cash needs an open drawer', t.fails(format('select public.record_cash_payment(%L)', :'job1')));
select public.open_cash_drawer(t.id('west'), 5000) is not null as ok \gset
select public.record_cash_payment(:'job1') is not null as ok \gset
select t.check('cash payment clears the job', (select status = 'cleared' from public.jobs where id = :'job1'));
select t.check('cash cannot be recorded twice', t.fails(format('select public.record_cash_payment(%L)', :'job1')));

select t.as_user('tech_a');
select t.check('technician sees own commission at 30 percent', (select amount = 240 and rate_percent = 30 from public.commissions));
select t.as_user('tech_b');
select t.check('another technician cannot see that commission', (select count(*) = 0 from public.commissions));

-- ---- commission rate change applies to future jobs only ----
select t.as_user('owner');
insert into public.commission_rules (business_id, rate_percent, created_by) values (t.id('biz'), 40, t.id('owner'));
select t.as_user('rec_w');
select public.create_job(t.id('west'), t.id('builder'), 'Njeri', '0700000002', 'Nude', t.id('tech_a')) as job2 \gset
select t.as_user('tech_a');
select public.technician_set_status(:'job2', 'accepted'); select public.technician_set_status(:'job2', 'in_progress'); select public.technician_set_status(:'job2', 'submitted_for_verification');
select t.as_user('rec_w');
select public.verify_job(:'job2', true);
select t.as_server();
select t.check('M-Pesa for the wrong amount does not clear the job',
  public.confirm_mpesa_payment(t.id('biz'), t.id('west'), 'SLK0000001', 1000, :'job2', now(), 'stk_callback', null) = 'mismatch');
select t.check('M-Pesa confirmation clears the job',
  public.confirm_mpesa_payment(t.id('biz'), t.id('west'), 'SLK0000002', 1800, :'job2', now(), 'stk_callback', null) = 'cleared');
select t.check('a repeated callback creates no second payment',
  public.confirm_mpesa_payment(t.id('biz'), t.id('west'), 'SLK0000002', 1800, :'job2', now(), 'stk_callback', null) = 'duplicate');
select t.check('only one payment exists for the job', (select count(*) = 1 from public.payments where job_id = :'job2'));
select t.check('new rate applies to the new job only',
  (select rate_percent = 40 and amount = 720 from public.commissions where job_id = :'job2')
  and (select rate_percent = 30 and amount = 240 from public.commissions where job_id = :'job1'));

-- a third job: reuse of a receipt, and a stray till payment
select t.as_user('rec_w');
select public.create_job(t.id('west'), t.id('gel'), 'Amina', '0700000003', null, t.id('tech_b')) as job3 \gset
select t.as_user('tech_b');
select public.technician_set_status(:'job3', 'accepted'); select public.technician_set_status(:'job3', 'in_progress'); select public.technician_set_status(:'job3', 'submitted_for_verification');
select t.as_user('rec_w');
select public.verify_job(:'job3', true);
select t.as_server();
select t.check('a receipt that paid one job cannot pay another',
  public.confirm_mpesa_payment(t.id('biz'), t.id('west'), 'SLK0000002', 800, :'job3', now(), 'receipt_lookup', null) = 'duplicate_other_job');
select t.check('job 3 is still unpaid', (select status = 'awaiting_payment' from public.jobs where id = :'job3'));
select t.check('a payment with no job is kept as unmatched',
  public.confirm_mpesa_payment(t.id('biz'), t.id('west'), 'SLK0000009', 2300, null, now(), 'c2b_notification', null) = 'unmatched');

-- ---- cash count, then end-of-day check at Westlands ----
select t.as_user('rec_w');
select public.close_cash_drawer(t.id('west'), 5600) as diff \gset
select t.check('drawer difference is reported as a shortage', :'diff'::numeric = -200);

select t.as_server();
select public.run_reconciliation(t.id('west'), public.branch_date(t.id('west'))) as west_status \gset
select t.check('Westlands does not reconcile cleanly', :'west_status' = 'discrepancy');
select t.check('technician sessions end at close of day', (select count(*) = 0 from public.technician_sessions where ended_at is null and branch_id = t.id('west')));
select t.check('work records survive the sign-out', (select count(*) = 3 from public.jobs where branch_id = t.id('west')));
select t.su();
select t.check('discrepancies: duplicate receipt, unpaid job, unmatched payment, cash shortage, amount mismatch',
  (select count(distinct category) from public.discrepancies where branch_id = t.id('west')) >= 5);
select t.check('client details are kept while a discrepancy is open', (select count(*) = 3 from public.clients where branch_id = t.id('west')));
select t.check('owner, overall manager and Westlands manager were alerted',
  (select count(distinct user_id) = 3 from public.notifications where branch_id = t.id('west') and user_id in (t.id('owner'), t.id('mgr_all'), t.id('mgr_west'))));
select t.check('Rongai manager was not alerted about Westlands', (select count(*) = 0 from public.notifications where user_id = t.id('mgr_rong')));

-- ---- a clean day at Rongai ----
select t.as_user('rec_r');
select t.check('a technician who has not checked in cannot be assigned',
  t.fails(format($q$select public.create_job(%L,%L,'X','07',null,%L)$q$, t.id('rong'), t.id('gel'), t.id('tech_r'))));
select public.issue_activation_token(t.id('rong'), t.id('tech_r')) as tok_r \gset
select t.as_user('tech_r');
select public.activate_technician(:'tok_r', 'T-012', 'Phone R') is not null as ok \gset
select t.as_user('rec_r');
select public.create_job(t.id('rong'), t.id('gel'), 'Esther', '0700000004', null, t.id('tech_r')) as job4 \gset
select t.as_user('tech_r');
select public.technician_set_status(:'job4', 'accepted'); select public.technician_set_status(:'job4', 'in_progress'); select public.technician_set_status(:'job4', 'submitted_for_verification');
select t.as_user('rec_r');
select public.verify_job(:'job4', true);
select public.open_cash_drawer(t.id('rong'), 3000) is not null as ok \gset
select public.record_cash_payment(:'job4') is not null as ok \gset
select public.close_cash_drawer(t.id('rong'), 3800) as diff \gset
select t.check('Rongai drawer balances', :'diff'::numeric = 0);
select t.as_server();
select public.run_reconciliation(t.id('rong'), public.branch_date(t.id('rong'))) as rong_status \gset
select t.check('Rongai reconciles cleanly', :'rong_status' = 'clean');
select t.su();
select t.check('no alert is sent for a clean day', (select count(*) = 0 from public.notifications where branch_id = t.id('rong')));
select t.check('client names and numbers are deleted after a clean day', (select count(*) = 0 from public.clients where branch_id = t.id('rong')));
select t.check('the financial record remains after deletion', (select count(*) = 1 from public.payments where job_id = :'job4') and (select count(*) = 1 from public.commissions where job_id = :'job4'));

-- ---- investigating and resolving ----
select t.as_user('mgr_rong');
select t.check('Rongai manager cannot see Westlands discrepancies', (select count(*) = 0 from public.discrepancies where branch_id = t.id('west')));
select t.check('Rongai manager cannot see Westlands jobs', (select count(*) = 0 from public.jobs where branch_id = t.id('west')));
select t.as_user('mgr_west');
select t.check('Westlands manager sees Westlands discrepancies only', (select count(*) > 0 and bool_and(branch_id = t.id('west')) from public.discrepancies));
select t.check('Westlands manager sees Westlands jobs but no Rongai jobs', (select count(*) = 3 from public.jobs));
select t.check('a manager cannot edit a discrepancy directly', t.fails($q$update public.discrepancies set status='resolved'$q$));
select t.check('a manager must record the cause and solution',
  t.fails(format($q$select public.resolve_discrepancy(%L,'','')$q$, (select id from public.discrepancies order by ref limit 1))));
select id as disc1 from public.discrepancies order by ref limit 1 \gset
select public.resolve_discrepancy(:'disc1', 'Counting error', 'Recounted and adjusted') ;
select t.check('manager resolved a discrepancy in scope', (select status = 'resolved' and resolved_by = t.id('mgr_west') from public.discrepancies where id = :'disc1'));
select t.check('a manager cannot reopen it', t.fails(format($q$select public.reopen_discrepancy(%L,'x')$q$, :'disc1')));
select t.as_user('mgr_rong');
select t.check('a manager at another branch cannot resolve it', t.fails(format($q$select public.resolve_discrepancy(%L,'a','b')$q$, :'disc1')));
select t.as_user('rec_w');
select t.check('a receptionist cannot read discrepancies', (select count(*) = 0 from public.discrepancies));
select t.as_user('owner');
select public.reopen_discrepancy(:'disc1', 'Needs another look');
select t.check('owner reopened it and the history is kept', (select status = 'open' and reopened_count = 1 from public.discrepancies where id = :'disc1')
  and (select count(*) = 3 from public.investigation_history where discrepancy_id = :'disc1'));

-- ---- business isolation ----
select t.as_user('owner2');
select t.check('another business sees none of this data', (select count(*) = 0 from public.jobs) and (select count(*) = 0 from public.payments) and (select count(*) = 0 from public.audit_logs where business_id = t.id('biz')));
select t.check('another business sees only itself', (select count(*) = 1 from public.businesses));
select t.as_user('outsider');
select t.check('someone with no membership sees nothing', (select count(*) = 0 from public.businesses) and (select count(*) = 0 from public.jobs));
reset role;
set role anon;
select t.check('signed-out visitors can read nothing', t.fails('select count(*) from public.jobs'));
reset role;

-- ---- audit log ----
select t.as_user('owner');
select t.check('the owner cannot delete audit entries', t.fails('delete from public.audit_logs'));
select t.check('the owner cannot rewrite audit entries', t.fails($q$update public.audit_logs set action='x'$q$));
select t.check('the owner can read the audit trail', (select count(*) > 10 from public.audit_logs));
select t.su();
select t.check('even a database administrator cannot delete audit entries', t.fails('delete from public.audit_logs'));
select t.check('audit log recorded job changes with who did them', (select count(*) > 0 from public.audit_logs where table_name = 'jobs' and actor_label like '%receptionist%'));
select t.check('client names never reach the audit log', (select count(*) = 0 from public.audit_logs where new_values::text like '%Wanjiku%' or old_values::text like '%Wanjiku%'));
select t.as_user('rec_w');
select t.check('a receptionist sees only their own activity in the audit log', (select count(*) > 0 and bool_and(actor_id = t.id('rec_w')) from public.audit_logs));

-- ---- photo storage rules ----
select t.su();
select t.as_user('rec_w');
select t.check('storage: receptionist at the branch can read job evidence', public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), false));
select t.as_user('tech_a');
select t.check('storage: assigned technician can upload evidence', public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), true));
select t.as_user('tech_b');
select t.check('storage: other technician cannot read evidence', not public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), false));
select t.as_user('rec_r');
select t.check('storage: other branch cannot read evidence', not public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), false));
select t.as_user('mgr_west');
select t.check('storage: branch manager can read evidence but not upload', public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), false)
  and not public.evidence_path_ok(format('%s/%s/%s/photo1.webp', t.id('biz'), t.id('west'), :'job1'), true));
select t.as_user('tech_a');
select t.check('storage: technician can upload to their own portfolio folder', public.portfolio_path_ok(format('%s/%s/work1.webp', t.id('biz'), t.id('tech_a'))));
select t.check('storage: technician cannot upload to another technician folder', not public.portfolio_path_ok(format('%s/%s/work1.webp', t.id('biz'), t.id('tech_b'))));
select t.su();
select t.check('storage: evidence bucket is private, portfolio bucket is public',
  (select not public from storage.buckets where id = 'job-evidence') and (select public from storage.buckets where id = 'technician-portfolios'));

select 'ALL CHECKS PASSED' as result;
