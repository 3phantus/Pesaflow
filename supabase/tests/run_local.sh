#!/usr/bin/env bash
# Rebuilds a throwaway local database and runs the migrations and tests.
# Usage: PGHOST=/tmp PGPORT=5433 PGUSER=nobody tests/run_local.sh
set -euo pipefail
cd "$(dirname "$0")/.."
P="psql -d postgres -v ON_ERROR_STOP=1 -q"
$P -c "drop database if exists pf_test" 
$P -c "drop role if exists anon" -c "drop role if exists authenticated" -c "drop role if exists service_role" 2>/dev/null || true
$P -c "create database pf_test"
for f in tests/00_local_bootstrap.sql migrations/*.sql; do psql -d pf_test -v ON_ERROR_STOP=1 -q -f "$f"; done
psql -d pf_test -f tests/01_permissions_and_workflow.sql 2>&1 | grep -E "PASS|FAIL|ERROR|ALL CHECKS" 
