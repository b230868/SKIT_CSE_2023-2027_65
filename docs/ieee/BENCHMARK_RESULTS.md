# Measured Quantitative Benchmarks & Verification Results

All measurements below were collected directly from automated test runs and read-only live probes against the Prashikshan codebase on **December 18, 2026**. Zero synthetic or extrapolated numbers are included.

## 1. Automated Software Quality & Test Coverage

| Suite | Command | Scope | Measured Result |
| :--- | :--- | :--- | :--- |
| Flutter Static Analyzer | `flutter analyze --no-pub` | Full Dart codebase (187 files) | Passed (`No issues found!`) |
| Flutter Unit, Widget & Benchmark Suite | `flutter test` | Core config, Hive cache, approvals, ITR, reports, geo-sync & benchmarks | **+130: All tests passed!** |
| Backend TypeScript Check | `npm --prefix backend run typecheck` | Express 5 + Prisma controllers & routes | Passed (exit code `0`) |
| Backend Automated Tests | `npm --prefix backend test` | `itrLifecycle`, `validators`, Express/RBAC routes | **11/11 tests passed** (3 suites) |
| Migration Hygiene Check | `scripts/check_migrations.ps1` | All 33 SQL migration files | Passed (exit code `0`) |

## 2. Offline-First Sync, Cache Isolation & Delta Merge (`test/benchmarks/ieee_benchmarks_test.dart`)

Run via: `flutter test test/benchmarks/ieee_benchmarks_test.dart --reporter expanded`

| Benchmark | Workload | Measured Timing | Correctness / Reliability Metric |
| :--- | :--- | :--- | :--- |
| **Idempotent Geo-Queue Flush under Retry Storm** | `N = 100` queued `GeoProgressLog` entries; simulated `30%` server `503` lost-ACK failures after insert | Enqueue: **106 ms** (`1.06 ms/op`)<br>Flush: **674 ms** (`6.74 ms/item`) in **1 sync pass** | `uniquePersisted = 100`<br>`duplicates = 0`<br>`remainingPending = 0` |
| **Owner-Scoped Hive Cache Partitioning** | `5` simulated accounts × `40` entries (`200` total records) + per-owner selective wipe | Write: **104 ms**<br>Verify + single-owner wipe: **5 ms** | `leakedReads = 0`<br>Cross-owner isolation `100%` intact |
| **Notification Delta Reconciliation** | `250` cached rows + `50` incoming delta rows + local pending-read override set | **30,852 µs** (~`30.85 ms`) for `300` merged rows | Server-authoritative merge + local read-state preserved |

## 3. Live Supabase REST, RPC & RLS Security Measurements

Measured read-only against the live hosted Supabase project (`ap-south-1` / institutional project configured in `.env`) using real Student and Faculty sessions:

| Operation / Endpoint | Role Context | HTTP Status | Measured Latency (ms) | Rows / Outcome |
| :--- | :--- | :---: | :---: | :--- |
| Password Grant Auth (`/auth/v1/token`) | Student | `200` | `2278` | Session issued |
| `GET /rest/v1/profiles` | Student | `200` | `472` | `1` profile row |
| `GET /rest/v1/internships` | Student | `200` | `368` | `8` own internship rows |
| `GET /rest/v1/progress_updates` | Student | `200` | `305` | `6` geo-tagged updates |
| `GET /rest/v1/notifications` | Student | `200` | `305` | `7` notifications |
| `POST /rest/v1/rpc/get_student_analytics` | Student | `200` | `537` | Aggregated JSON summary (`latest_progress: 70`) |
| `GET /rest/v1/internship_documents` | Student | `200` | `405` | RLS-scoped table check |
| Password Grant Auth (`/auth/v1/token`) | Faculty | `200` | `406` | Session issued |
| `GET /rest/v1/internships?select=...,approval_reviews(...)` | Faculty | `200` | `418` | `10` scoped rows + reviews |
| `GET /rest/v1/itrs` | Faculty | `200` | `374` | `10` ITR rows |

## 4. Live Role & RLS Isolation Verification (`scripts/verify_rls_isolation.ps1`)

Executed non-destructively across Student, Faculty Mentor, and Industry Supervisor live accounts:

1. **Self-Privilege Escalation Blocked**: Student call to `POST /rest/v1/rpc/admin_assign_user_role` (`new_role = 'admin'`) — **DENIED (`PASS`)**.
2. **Restricted T&P Analytics Blocked for Student**: Student call to `POST /rest/v1/rpc/get_tp_dashboard_summary` — **DENIED (`PASS`)**.
3. **Restricted T&P Analytics Blocked for Faculty**: Faculty Mentor call to `POST /rest/v1/rpc/get_tp_dashboard_summary` — **DENIED (`PASS`)**.
4. **Industry Cross-Company Isolation Enforced**: Unassigned Industry Supervisor query to `GET /rest/v1/internships` returned **`0` out-of-scope records (`PASS`)**.
