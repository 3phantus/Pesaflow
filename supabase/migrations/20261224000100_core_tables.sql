-- PesaFlow core schema (stage 1).
-- Payment tables (payments, mpesa_transactions, payment_events, platform_fees) are PROVISIONAL
-- until the Safaricom per-business till / aggregator arrangement is confirmed.

-- ---------- Types ----------
create type public.app_role as enum ('owner', 'manager', 'receptionist', 'technician');
create type public.manager_scope as enum ('overall', 'branch');
create type public.management_structure as enum ('none', 'overall', 'branch', 'both');
create type public.job_status as enum (
  'created', 'assigned', 'accepted', 'in_progress', 'submitted_for_verification',
  'verified', 'awaiting_payment', 'paid', 'cleared', 'cancelled', 'disputed', 'refunded_reversed'
);
create type public.payment_method as enum ('mpesa', 'cash');
create type public.payment_status as enum ('pending', 'paid', 'failed', 'reversed', 'refunded');

-- ---------- People ----------
create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text not null default '',
  phone text,
  created_at timestamptz not null default now()
);

-- ---------- Businesses and branches ----------
create table public.businesses (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) > 0),
  owner_id uuid not null references public.profiles (id),
  timezone text not null default 'Africa/Nairobi',
  management public.management_structure not null default 'none',
  activated_at timestamptz not null default now(), -- the reporting anniversary
  created_at timestamptz not null default now()
);

create table public.business_settings (
  business_id uuid primary key references public.businesses (id) on delete cascade,
  cash_enabled boolean not null default true,
  max_receptionists integer not null default 1 check (max_receptionists >= 1),
  evidence_retention_months integer not null default 6 check (evidence_retention_months >= 1),
  platform_fee_percent numeric(5, 2) not null default 0 check (platform_fee_percent between 0 and 100), -- PROVISIONAL, pricing undecided
  updated_at timestamptz not null default now()
);

create table public.branches (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  name text not null check (length(trim(name)) > 0),
  timezone text, -- null means use the business timezone
  cutoff_time time not null default '00:00', -- business-day boundary for reconciliation
  cash_enabled boolean, -- null means use the business setting
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (business_id, name),
  unique (id, business_id)
);

-- One membership per person per business: nobody can hold two roles in one business.
create table public.business_memberships (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  user_id uuid not null references public.profiles (id),
  role public.app_role not null,
  manager_scope public.manager_scope,
  tech_code text, -- e.g. T-010, technicians only
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (business_id, user_id),
  unique (business_id, tech_code),
  check ((role = 'manager') = (manager_scope is not null)),
  check ((role = 'technician') = (tech_code is not null))
);
create unique index one_owner_per_business on public.business_memberships (business_id) where role = 'owner';

create table public.branch_memberships (
  business_id uuid not null,
  branch_id uuid not null,
  user_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (branch_id, user_id),
  foreign key (branch_id, business_id) references public.branches (id, business_id) on delete cascade,
  foreign key (business_id, user_id) references public.business_memberships (business_id, user_id) on delete cascade
);

-- ---------- Services and commission rules ----------
create table public.services (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  name text not null check (length(trim(name)) > 0),
  price numeric(12, 2) not null check (price >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (business_id, name),
  unique (id, business_id)
);

-- Rules are never edited. A new row with a later effective_from replaces the old one for future jobs.
create table public.commission_rules (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  rate_percent numeric(5, 2) not null check (rate_percent between 0 and 100),
  effective_from timestamptz not null default now(),
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);

-- ---------- Clients (temporary) and jobs ----------
create table public.clients (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  name text not null,
  phone text,
  created_by uuid references public.profiles (id),
  created_at timestamptz not null default now(),
  foreign key (branch_id, business_id) references public.branches (id, business_id) on delete cascade
);

create sequence public.job_ref_seq;

create table public.jobs (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default ('J-' || lpad(nextval('public.job_ref_seq')::text, 6, '0')),
  business_id uuid not null,
  branch_id uuid not null,
  client_id uuid references public.clients (id) on delete set null,
  service_id uuid not null,
  service_name text not null, -- snapshot
  price numeric(12, 2) not null check (price >= 0), -- snapshot of the quoted price
  created_by uuid not null references public.profiles (id),
  technician_id uuid not null,
  status public.job_status not null default 'assigned',
  inspiration_note text,
  verified_by uuid references public.profiles (id),
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, business_id),
  foreign key (branch_id, business_id) references public.branches (id, business_id),
  foreign key (service_id, business_id) references public.services (id, business_id),
  foreign key (business_id, technician_id) references public.business_memberships (business_id, user_id)
);
create index jobs_branch_status on public.jobs (branch_id, status);
create index jobs_technician on public.jobs (technician_id);

create table public.job_assignments (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs (id) on delete cascade,
  business_id uuid not null,
  branch_id uuid not null,
  technician_id uuid not null references public.profiles (id),
  assigned_by uuid references public.profiles (id),
  reason text,
  assigned_at timestamptz not null default now()
);

create table public.job_status_history (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs (id) on delete cascade,
  business_id uuid not null,
  branch_id uuid not null,
  from_status public.job_status,
  to_status public.job_status not null,
  changed_by uuid references public.profiles (id), -- null means the system
  reason text,
  changed_at timestamptz not null default now()
);

-- ---------- Payments (PROVISIONAL) ----------
create table public.payments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  job_id uuid not null references public.jobs (id),
  method public.payment_method not null,
  amount numeric(12, 2) not null check (amount > 0),
  status public.payment_status not null default 'pending',
  mpesa_receipt text,
  recorded_by uuid references public.profiles (id), -- the receptionist for cash; null for server confirmations
  confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  check (method <> 'mpesa' or status <> 'paid' or mpesa_receipt is not null)
);
-- A receipt can never pay for two jobs, and a job can only be paid once.
create unique index payments_receipt_once on public.payments (business_id, mpesa_receipt) where mpesa_receipt is not null;
create unique index payments_one_paid_per_job on public.payments (job_id) where status = 'paid';

create table public.mpesa_transactions (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id),
  branch_id uuid references public.branches (id),
  receipt_code text not null,
  amount numeric(12, 2) not null,
  occurred_at timestamptz not null default now(),
  source text not null check (source in ('stk_callback', 'c2b_notification', 'receipt_lookup')),
  matched_job_id uuid references public.jobs (id),
  raw jsonb,
  created_at timestamptz not null default now(),
  unique (business_id, receipt_code)
);

create table public.payment_events (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  payment_id uuid references public.payments (id),
  event_type text not null,
  payload jsonb,
  created_at timestamptz not null default now()
);

-- ---------- Commissions and platform fees ----------
create table public.commissions (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  job_id uuid not null unique references public.jobs (id),
  technician_id uuid not null references public.profiles (id),
  basis_amount numeric(12, 2) not null,
  rate_percent numeric(5, 2) not null, -- the rate used at the time, never recalculated
  amount numeric(12, 2) not null,
  status text not null default 'calculated' check (status in ('calculated', 'approved', 'paid')),
  created_at timestamptz not null default now()
);

create table public.platform_fees ( -- PROVISIONAL
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  job_id uuid not null unique references public.jobs (id),
  basis_amount numeric(12, 2) not null,
  rate_percent numeric(5, 2) not null,
  amount numeric(12, 2) not null,
  created_at timestamptz not null default now()
);

-- ---------- Cash ----------
create table public.cash_drawers (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null references public.branches (id),
  business_date date not null,
  opening_balance numeric(12, 2) not null check (opening_balance >= 0),
  opened_by uuid references public.profiles (id),
  counted_balance numeric(12, 2) check (counted_balance >= 0),
  closed_by uuid references public.profiles (id),
  closed_at timestamptz,
  unique (branch_id, business_date)
);

create table public.cash_transactions (
  id uuid primary key default gen_random_uuid(),
  drawer_id uuid not null references public.cash_drawers (id),
  business_id uuid not null,
  branch_id uuid not null,
  job_id uuid references public.jobs (id),
  kind text not null check (kind in ('collection', 'handover', 'adjustment')),
  amount numeric(12, 2) not null,
  recorded_by uuid references public.profiles (id),
  created_at timestamptz not null default now()
);

-- ---------- Technician sessions ----------
create table public.technician_activation_tokens (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  technician_id uuid not null references public.profiles (id),
  token_hash text not null unique, -- only the hash is stored
  issued_by uuid not null references public.profiles (id),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now()
);

create table public.technician_sessions (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  technician_id uuid not null references public.profiles (id),
  device_id text not null,
  confirmed_by uuid references public.profiles (id),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  ended_reason text
);
-- One active device per technician. Enforced by the database, not by the app.
create unique index one_active_session_per_technician on public.technician_sessions (business_id, technician_id) where ended_at is null;

-- ---------- Accountability ----------
create table public.audit_logs (
  id bigint generated always as identity primary key,
  business_id uuid,
  branch_id uuid,
  actor_id uuid,
  actor_label text not null default 'system',
  action text not null,
  table_name text,
  record_id text,
  old_values jsonb,
  new_values jsonb,
  reason text,
  created_at timestamptz not null default now()
);
create index audit_business_time on public.audit_logs (business_id, created_at desc);

create table public.reconciliations (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null references public.branches (id),
  business_date date not null,
  status text not null check (status in ('clean', 'discrepancy')),
  run_at timestamptz not null default now(),
  unique (branch_id, business_date)
);

create sequence public.discrepancy_ref_seq;

create table public.discrepancies (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default ('D-' || lpad(nextval('public.discrepancy_ref_seq')::text, 5, '0')),
  business_id uuid not null,
  branch_id uuid not null references public.branches (id),
  business_date date not null,
  dedupe_key text not null,
  category text not null,
  detail text not null,
  job_id uuid references public.jobs (id),
  status text not null default 'open' check (status in ('open', 'resolved')),
  cause text,
  resolution text,
  resolved_by uuid references public.profiles (id),
  resolved_at timestamptz,
  reopened_count integer not null default 0,
  detected_at timestamptz not null default now(),
  unique (branch_id, dedupe_key)
);

create table public.investigation_history (
  id uuid primary key default gen_random_uuid(),
  discrepancy_id uuid not null references public.discrepancies (id) on delete cascade,
  business_id uuid not null,
  branch_id uuid not null,
  actor_id uuid references public.profiles (id),
  action text not null check (action in ('detected', 'note', 'resolved', 'reopened')),
  note text,
  created_at timestamptz not null default now()
);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid,
  user_id uuid not null references public.profiles (id),
  kind text not null,
  discrepancy_id uuid references public.discrepancies (id) on delete cascade,
  message text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create table public.retention_records (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null,
  branch_id uuid not null,
  business_date date not null,
  action text not null,
  rows_affected integer not null,
  created_at timestamptz not null default now()
);

-- Public portfolio images. Stored separately from private job evidence and linked to no client or money record.
create table public.portfolio_images (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  technician_id uuid not null references public.profiles (id),
  storage_path text not null,
  created_at timestamptz not null default now()
);

-- Not yet in this migration (later stages): reporting_periods, business_reports, approvals,
-- receptionist_sessions, reassignment of jobs.
