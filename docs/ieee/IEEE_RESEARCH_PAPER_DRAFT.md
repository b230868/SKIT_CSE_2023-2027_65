# Prashikshan: An Offline-First, Multi-Tenant Academic Internship Tracking Architecture with Database-Enforced Row-Level Isolation

**Authors:** [Author 1 Name], [Author 2 Name], [Author 3 Name], [Author 4 Name]  
**Affiliation:** Department of Computer Science & Engineering, Swami Keshvanand Institute of Technology, Management & Gramothan (SKIT), Jaipur, India  
*(Note: Structured in standard IEEE Conference format; ready for LaTeX `IEEEtran` conversion.)*

---

## Abstract
Managing academic internships across students, faculty mentors, Training & Placement (T&P) cells, industry partners, and university Enterprise Resource Planning (ERP) systems commonly relies on fragmented forms and spreadsheets, leading to slow approval turnaround, unverified field progress, duplicate submissions under unstable connectivity, and weak cross-tenant data boundaries. This paper presents **Prashikshan**, a cross-platform internship management architecture built with Flutter, Hive local persistence, PostgreSQL with Row-Level Security (RLS) on Supabase, and a TypeScript Express/Prisma API tier. Prashikshan contributes three practical mechanisms: (1) an offline-first, idempotent geo-tagged progress synchronization pipeline combining client-generated `UUIDv4` `client_ref` keys with PostgreSQL `ON CONFLICT` deduplication and mock-location rejection; (2) a multi-stage academic and industry approval state machine enforced concurrently by application validators and PostgreSQL RLS isolation predicates (`is_internship_authorized_for_supervisor`, `handle_new_user`); and (3) schema-resilient RPC and table-fallback analytics. Automated validation across 11 backend security/lifecycle tests, Flutter unit/widget suites, reproducible sync benchmarks, and non-destructive live RLS probes demonstrates `0` duplicate server writes under simulated `30%` retry storms (`N=100`, `674 ms` flush), `0` cross-tenant local cache leaks across `200` multi-user entries, single-call student analytics RPC execution in `537 ms`, and complete blocking of unauthorized privilege escalation and cross-company reads.

## Index Terms
Offline-first synchronization, idempotent queue, row-level security, internship management system, geo-tagged progress tracking, Flutter, PostgreSQL.

---

## I. Introduction
Higher-education engineering curricula mandate structured industrial training, creating complex multi-party workflows involving students, departmental faculty mentors, T&P officers, external industry supervisors, and institutional ERP registrars. Traditional manual workflows struggle with four technical challenges: (i) multi-stage approvals across independent reviewers without unified audit trails, (ii) verification of remote/onsite progress without reliable timestamps or location coordinates, (iii) network-induced duplication or loss when students submit updates from industrial sites with poor cellular coverage, and (iv) strict multi-tenant privacy isolation so industry supervisors view only interns affiliated with their verified company.

This work designs, implements, and empirically evaluates **Prashikshan**, a production-oriented internship tracking platform addressing these gaps end to end.

---

## II. Related Work & Comparative Analysis
Existing academic tracking systems typically fall into three categories: (1) manual web forms and spreadsheets, (2) course-centric Learning Management Systems (LMS) lacking external company portals, and (3) centralized job boards offering application listing without weekly progress auditing or ERP credit synchronization.

*(Complete detailed comparison table in `docs/ieee/COMPARATIVE_STUDY_AND_NOVELTY.md`; insert 8–12 domain-specific IEEE Xplore references [2]–[12] prior to submission.)*

| Dimension | Manual / Forms | Generic LMS | Web Internship Portals | **Prashikshan** |
| :--- | :---: | :---: | :---: | :---: |
| 5-Role Unified Workflow | Partial | Partial | Partial | **Full** |
| Offline Outbox + Auto Sync | None | None | None | **Hive + Idempotent Retry** |
| Mock-Rejected GPS Progress | None | None | Rare | **Yes (`accuracy_m`, coords)** |
| DB-Enforced Multi-Tenant RLS | None | App-tier only | App-tier only | **PostgreSQL RLS + SECURITY DEFINER** |

---

## III. System Architecture & Data Model
Prashikshan integrates three tiers (`docs/ieee/ARCHITECTURE_AND_DIAGRAMS.md`):
1. **Presentation & Offline Client (Flutter + Hive)**: Role-routed shells (`StudentShell`, `FacultyShell`, `TpShell`, `IndustryShell`, `AdminShell`) backed by owner-partitioned Hive boxes (`CacheService`, `GeoProgressQueue`) and lifecycle-aware background sync coordinators (`OfflineSyncCoordinator`, `SyncCoordinator`).
2. **Database & Storage Tier (PostgreSQL / Supabase)**: Normalized relational schema (`profiles`, `students`, `industries`, `industry_users`, `internships`, `approval_reviews`, `internship_documents`, `progress_updates`, `attendance`, `itrs`, `evaluations`, `erp_sync_logs`, `notifications`) secured via RLS policies, database triggers, and private storage buckets (`internship-docs`, `itr-files`).
3. **Institutional REST Tier (Node.js / Express + Prisma)**: JWT-authenticated and RBAC-guarded API routes (`/internships`, `/itr`, `/approvals`, `/monitoring`, `/industry`, `/erp`, `/reports`, `/notifications`, `/placement`) implementing formal ITR state transitions (`itrLifecycle.ts`) and XLSX/CSV report generation.

---

## IV. Multi-Tenant Security & Lifecycle State Machine
- **Signup Hardening**: The PostgreSQL `handle_new_user()` trigger ignores client-supplied role elevation metadata for public signups and assigns `'student'` by default, while `admin_assign_user_role()` validates `IS DISTINCT FROM 'admin'` before elevating accounts. `AuthService.fetchProfile()` strictly treats database `profiles.role` as authoritative.
- **Company Isolation**: `is_internship_authorized_for_supervisor(uuid)` verifies `industry_users` membership before permitting `SELECT`/`UPDATE`/`INSERT` across `internships`, `attendance`, `internship_documents`, and `storage.objects`.
- **ITR Lifecycle Protection**: `canSubmitItrStatus()` and `canTransitionItrStatus()` guarantee finalized (`approved`, `verified`) Industrial Training Reports cannot be mutated backward or overwritten by concurrent submissions, and reject unsafe storage path traversals.

---

## V. Offline-First Idempotent Geo-Tagged Sync Algorithm
When a student submits a weekly update:
1. Device location is sampled (`Geolocator`, 8 s high-accuracy timeout); spoofed fixes (`pos.isMocked`) are rejected.
2. An immutable `client_ref` `UUIDv4` key is generated locally and persisted under `<owner_id>:<client_ref>` in Hive (`GeoProgressQueue`).
3. An idempotent upsert (`ON CONFLICT (client_ref)`) writes to `public.progress_updates`, triggering `sync_internship_progress_from_update()` to monotonically update `internships.progress`.
4. Only after server acknowledgement is the local queue entry deleted; connectivity/app-resume events flush any remaining items without server-side duplication.

---

## VI. Experimental Evaluation & Reproducible Benchmarks
All experiments were executed reproducibly using `test/benchmarks/ieee_benchmarks_test.dart`, `backend/tests/*.test.ts`, `scripts/verify_rls_isolation.ps1`, and read-only probes against the hosted Supabase database (`docs/ieee/BENCHMARK_RESULTS.md`):

### TABLE I: Offline Sync, Cache Isolation & Merge Performance
| Benchmark | Workload | Measured Result | Reliability Invariant |
| :--- | :--- | :--- | :--- |
| Geo-Progress Retry Flush | `N = 100`, `30%` HTTP `503` failures | Enqueue `106 ms`, Flush `674 ms` (1 pass) | `100` unique writes, `0` duplicates |
| Multi-Owner Hive Cache | `5` owners × `40` keys (`200` ops) | Write `104 ms`, Verify + Wipe `5 ms` | `0` cross-tenant leaks |
| Notification Delta Merge | `250` cached + `50` delta rows | `30.85 ms` (`30,852 µs`) | `100%` local read preservation |

### TABLE II: Live Supabase Endpoint Latency (Measured Read-Only)
- Auth login (`2278 ms` cold / `406 ms` warm), Student profile (`472 ms`), Student internships (`368 ms`), Progress updates (`305 ms`), Notifications (`305 ms`), Single-call `get_student_analytics` RPC (`537 ms`), Faculty internships + reviews (`418 ms`), Faculty ITRs (`374 ms`).

### TABLE III: Security & Automated Suite Verification
- **Backend TypeScript API Suite (`npm --prefix backend test`)**: `11/11` tests passing (ITR lifecycle, Zod validators, unauthenticated `401` guards, `requireRole` `403` RBAC enforcement).
- **Live RLS Probe (`scripts/verify_rls_isolation.ps1`)**: `4/4` live checks passed (`admin_assign_user_role` escalation blocked for Student; `get_tp_dashboard_summary` blocked for Student and Faculty; Industry unassigned scope returned `0` cross-company rows).

---

## VII. Pilot Usability Protocol *(Institutional Field Trial Pending)*
`[PILOT_DATA_REQUIRED]` Administer the 10-item System Usability Scale (SUS) questionnaire [1] and standardized role-task timings documented in `docs/ieee/PILOT_EVALUATION_AND_SUS.md`, record anonymized responses in `docs/ieee/sus_responses_template.csv`, and aggregate scores via `node scripts/compute_sus_metrics.mjs` to populate this section with institutional `N`, Mean SUS, Standard Deviation, 95% CI, and approval turnaround reduction metrics.

---

## VIII. Conclusion & Future Work
Prashikshan demonstrates that combining Flutter/Hive offline-first persistence with PostgreSQL RLS isolation yields reliable mobile progress tracking and strict institutional multi-tenancy without sacrificing low-latency analytics. Future work includes completing the SKIT multi-role SUS pilot trial, deploying production Express ERP webhook listeners to live registrar endpoints, and adding biometric/geofence campus-radius validation policies.

---

## References
[1] J. Brooke, "SUS: A 'quick and dirty' usability scale," in *Usability Evaluation in Industry*, P. W. Jordan, B. Thomas, B. A. Weerdmeester, and I. L. McClelland, Eds. London, U.K.: Taylor & Francis, 1996, pp. 189–194.  
[2] `[CITATION_SLOT]` Institutional / IEEE Xplore internship tracking portal prior work.  
[3] `[CITATION_SLOT]` Mobile offline-first synchronization & idempotent outbox prior work.
