# Comparative Analysis, Technical Novelty & Literature Grounding

## 1. Research Framing & Problem Statement

Engineering colleges mandate Industrial Training / Internships across degree programs, yet coordination across **students, faculty mentors, Training & Placement (T&P) cells, industry supervisors, and institutional ERPs** routinely suffers from:
1. Fragmented data across paper logbooks, Google Forms, email threads, and spreadsheets.
2. Absence of verifiable field presence / progress timestamps on off-campus internships.
3. Unreliable tracking on intermittent mobile connectivity causing dropped or duplicated progress submissions.
4. Coarse role-based access controls that leak cross-company or cross-student records when portals share one database.

## 2. System-Level Novelty Claims

Prashikshan addresses these four problems through three concrete architectural mechanisms implemented in the repository:

1. **Idempotent Offline-First Geo-Progress Synchronization**: Client-generated UUIDv4 `client_ref` tokens persisted in owner-scoped Hive storage prior to PostgreSQL `ON CONFLICT (client_ref)` upsertion (`GeoProgressService` + `GeoProgressQueue` + `OfflineSyncCoordinator`), eliminating duplicate rows under dropped ACKs while rejecting mocked GPS readings.
2. **Database-Enforced Multi-Tenant Isolation Across Dual Role Hierarchies**: PostgreSQL Row Level Security policies combine academic-department / mentee scope (`faculty_mentor_assignments`), immutable self-signup role enforcement (`handle_new_user`), and verified partner-company isolation (`is_internship_authorized_for_supervisor`), augmented with an optional Express + Prisma API layer for institutional ERP credit sync (`erp_sync_logs`).
3. **Resilient Schema-Tolerant Client & RPC Acceleration**: Critical dashboards and notifications combine low-latency database triggers (`notify_faculty_on_new_internship`, `notify_on_itr_status_changed`) and single-call PostgreSQL RPCs (`get_student_analytics`) with client-side fallback paths so heterogeneous schema deployments degrade gracefully.

## 3. Comparative Feature Matrix

| Evaluation Dimension | Manual Forms / Spreadsheets | Generic Institutional LMS | Standard Web Internship Portals | **Prashikshan (Proposed System)** |
| :--- | :--- | :--- | :--- | :--- |
| Multi-role lifecycle (Student, Faculty, T&P, Industry, Admin) | Manual email routing | Course-centric only (no Industry role) | Student + Employer basic pairing | Unified 5-role workflow with dual-stage Faculty -> T&P approvals |
| Offline progress logging & automatic sync | Not supported | Online browser required | Online only | Hive local outbox queue + automatic connectivity/resume sync |
| Duplicate prevention on unstable networks | None (manual cleanup) | HTTP retry duplicates | Standard POST insert | Client `client_ref` UUIDv4 + PostgreSQL unique constraint deduplication |
| Location verification on weekly logs | Self-reported text | Not supported | Rare / absent | GPS capture + mock-location rejection (`accuracy_m`, `latitude`, `longitude`) |
| Row-level cross-company & privilege-escalation protection | File sharing links | Role checks in app tier | App middleware checks | Enforced at PostgreSQL RLS + `SECURITY DEFINER` RPCs |
| Automated ITR deliverables & rubric grading | Email ZIP / PDF attachments | File upload only | Basic completion mark | Structured ITR state machine (`itrLifecycle.ts`) + 4/5-criteria grading + ERP sync logs |

## 4. Literature Context & Verified References

For an IEEE paper submission, anchor the Related Work section around three complementary threads:

1. **Academic Internship & Placement Tracking Systems** — Web/mobile portals automating application review, logbooks, and supervisor feedback (search IEEE Xplore / Google Scholar: *"web-based internship monitoring and supervising system"*, *"student placement management system automation"*).
2. **Offline-First Mobile Synchronization & Idempotent Outbox Queues** — Addressing at-least-once delivery under intermittent connectivity using client-generated UUIDs (`client_ref`) and deterministic server deduplication.
3. **Usability Evaluation Standard**:
   - J. Brooke, "SUS: A 'quick and dirty' usability scale," in *Usability Evaluation in Industry*, P. W. Jordan, B. Thomas, B. A. Weerdmeester, and I. L. McClelland, Eds. London, U.K.: Taylor & Francis, 1996, pp. 189–194. *(Verified reference used in `scripts/compute_sus_metrics.mjs` and `PILOT_EVALUATION_AND_SUS.md`.)*

> **Author Note**: Add 8–12 specific IEEE Xplore conference/journal papers with exact DOIs from your institutional IEEE Xplore library access before camera-ready submission so every comparison claim is anchored to published baselines.
