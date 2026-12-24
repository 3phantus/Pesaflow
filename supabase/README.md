# PesaFlow database

Migrations in `migrations/` run in filename order:

1. `..._core_tables.sql` – tables, types and constraints (payment tables are **provisional** until the Safaricom till arrangement is confirmed)
2. `..._security_helpers_rls.sql` – role helpers, Row Level Security, grants, append-only audit log
3. `..._workflow_functions.sql` – the only way jobs, payments, cash, sessions and discrepancies change
4. `..._storage.sql` – private `job-evidence` bucket and public `technician-portfolios` bucket rules

## Run in Supabase
Dashboard: SQL Editor, paste each file in order, Run. Or with the CLI: `supabase db push`.
Do not run `tests/00_local_bootstrap.sql` in Supabase. It only fakes Supabase's own schemas for local testing.

## Rules the database enforces
- Business and branch separation, role by role (owner, overall manager, branch manager, receptionist, technician).
- One role per person per business. Managers only exist if the owner chose a management structure.
- Managers resolve discrepancies in their scope. Only the owner changes configuration or reopens a discrepancy.
- Jobs, payments, commissions, cash and discrepancies cannot be written from the browser; only through functions.
- `confirm_mpesa_payment` and `run_reconciliation` are granted to `service_role` only. They must be called from server code, never the browser.
- Receipts are unique per business, a job can be paid once, one active device per technician.
- The audit log accepts inserts only.

## Local tests
Needs a local Postgres 15+ server: `PGHOST=... PGPORT=... PGUSER=... supabase/tests/run_local.sh`
