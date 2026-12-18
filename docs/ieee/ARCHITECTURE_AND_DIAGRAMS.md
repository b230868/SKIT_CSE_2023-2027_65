# System Architecture, Schemas & Verification Diagrams

This document collects the formal architectural diagrams and security matrices derived directly from the Prashikshan codebase (`lib/`, `backend/src/`, and `supabase/migrations/`).

## 1. Multi-Tier Hybrid System Architecture

```mermaid
flowchart TB
  subgraph Client["Cross-Platform Client (Flutter: Web, Android, Windows)"]
    UI["Role Portals: Student | Faculty | T&P | Industry | Admin"]
    Auth["AuthService & RoleHome\n(DB-Authoritative Role Routing)"]
    HiveQueue["GeoProgressQueue (Hive)\nclient_ref UUID + owner_id"]
    HiveCache["CacheService & NotificationCacheService\nOwner-Scoped Encrypted/Partitioned Keys"]
    SyncCoord["OfflineSyncCoordinator & SyncCoordinator\nConnectivity + AppResume + Periodic"]
  end

  subgraph Edge["Optional Institutional REST Gateway (Node.js / Express + Prisma)"]
    Express["Express 5 App (backend/src/app.ts)"]
    AuthMW["JWT Auth + requireRole RBAC Middleware"]
    Controllers["Controllers: internship | itr | approval\nmonitoring | industry | erp | reports | placement"]
  end

  subgraph Supabase["Supabase Cloud Backend (PostgreSQL + Auth + Storage + Realtime)"]
    SupaAuth["Supabase Auth (JWT + handle_new_user Trigger)"]
    PG["PostgreSQL + Row Level Security (RLS)\nis_internship_authorized_for_supervisor()\nadmin_assign_user_role()"]
    RPCs["SECURITY DEFINER / INVOKER RPCs\nget_student_analytics()\nnotify_faculty_on_new_internship()\ncreate_user_notification()"]
    Storage["Private Buckets\ninternship-docs | itr-files"]
    Realtime["Supabase Realtime (notifications)"]
  end

  UI --> Auth --> SupaAuth
  UI --> HiveQueue --> SyncCoord
  UI --> HiveCache
  SyncCoord -->|"Idempotent Upsert (client_ref)"| PG
  UI -->|"Direct PostgREST / RPC / Storage"| PG
  UI --> RPCs
  UI --> Storage
  Realtime -->|"Live Notification Stream"| UI
  UI -.->|"Optional USE_BACKEND_API=true"| Express
  Express --> AuthMW --> Controllers --> PG
```

---

## 2. Core Relational Entity-Relationship Diagram (ERD)

```mermaid
erDiagram
  profiles ||--o| students : "user_id"
  profiles ||--o| faculty_details : "user_id"
  profiles ||--o{ industry_users : "user_id"
  industries ||--o{ industry_users : "industry_id"
  profiles ||--o{ company_affiliation_requests : "user_id"

  students ||--o{ internships : "student_id"
  industries ||--o{ internships : "industry_id"

  internships ||--o{ approval_reviews : "internship_id"
  internships ||--o{ internship_documents : "internship_id"
  internships ||--o{ progress_updates : "internship_id"
  internships ||--o{ attendance : "internship_id"
  internships ||--o| itrs : "internship_id"
  internships ||--o{ evaluations : "internship_id"
  internships ||--o| erp_sync_logs : "internship_id"

  itrs ||--o{ itr_reviews : "itr_id"
  evaluations ||--o{ evaluation_history : "evaluation_id"
  profiles ||--o{ notifications : "recipient_id / user_id"
```

---

## 3. Multi-Stage Approval & ITR Lifecycle State Machine

```mermaid
stateDiagram-v2
  [*] --> pending : Student submits internship
  pending --> under_review : Faculty review started
  under_review --> approved : Faculty + T&P approve
  under_review --> rejected : Faculty / T&P reject (remarks required)
  approved --> active : Internship ongoing
  active --> completed : Internship finished

  state "ITR Lifecycle (itrLifecycle.ts)" as ITR {
    [*] --> draft
    draft --> submitted : Student uploads ZIP + PPT + Certificate
    submitted --> under_review_itr : Industry / Faculty opens review
    submitted --> approved_itr : Direct approval
    submitted --> changes_requested : Remarks mandatory
    submitted --> rejected_itr : Remarks mandatory
    under_review_itr --> changes_requested
    under_review_itr --> approved_itr
    under_review_itr --> rejected_itr
    changes_requested --> submitted : Student resubmits
    rejected_itr --> submitted : Student revises & resubmits
    approved_itr --> verified : Final immutable verification
  }
```

---

## 4. Offline-First Idempotent Geo-Progress Sync Protocol

```mermaid
sequenceDiagram
  actor Student
  participant App as Flutter Client
  participant GPS as Geolocator
  participant Hive as GeoProgressQueue (Hive)
  participant DB as PostgreSQL (progress_updates)

  Student->>App: Submit weekly progress update (percent, summary)
  App->>GPS: Request high-accuracy fix (8s timeout)
  GPS-->>App: (lat, lon, accuracy_m) [reject mocked GPS]
  App->>App: Generate client_ref = UUIDv4
  App->>Hive: Enqueue {owner_id:client_ref, is_pending_sync: true}
  App->>DB: UPSERT progress_updates ON CONFLICT (client_ref) DO NOTHING
  alt Online & ACK received
    DB-->>App: Saved row (+ trigger updates internships.progress)
    App->>Hive: Remove entry (owner_id:client_ref)
  else Network failure / dropped ACK
    App-->>Student: Display persisted local queued badge
    Note over App,DB: Auto-retry on connectivity resume, sign-in, or manual Sync
    App->>DB: Retry UPSERT with identical client_ref
    DB-->>App: Deduplicated row (0 duplicate records)
    App->>Hive: Remove entry after server confirmation
  end
```

---

## 5. Threat Model & Multi-Tenant Security Matrix

| Security Threat | Defense Mechanism | Enforcement Location | Verified By |
| :--- | :--- | :--- | :--- |
| Self-signup privilege escalation (`role='admin'`) | `handle_new_user()` ignores `raw_user_meta_data.role`, forces `student`; `AuthService` trusts DB role; `admin_assign_user_role()` uses `IS DISTINCT FROM 'admin'` | PostgreSQL Trigger + SECURITY DEFINER RPC + Flutter Auth | `verify_rls_isolation.ps1`, `app_config_test.dart` |
| Cross-company data leakage for Industry mentors | `is_internship_authorized_for_supervisor(uuid)` enforces `industry_users` membership on `internships`, `attendance`, `internship_documents`, and `storage.objects` | PostgreSQL RLS + Storage Bucket Policies | `verify_rls_isolation.ps1` |
| Cross-student offline cache leak on shared devices | `CacheService` prefixes all keys with `owner:<uid>:`; `GeoProgressQueue` partitions by `<uid>:<client_ref>`; sign-out flushes caches | Client Hive Storage Layer | `cache_service_test.dart`, `ieee_benchmarks_test.dart` |
| Duplicate server writes from flaky mobile networks | Mandatory client-generated `client_ref` UUIDv4 with PostgreSQL unique index & `ignoreDuplicates: true` | Hive Queue + PostgreSQL Unique Index | `geo_progress_service_test.dart`, `ieee_benchmarks_test.dart` |
| Unauthorized backend API route / missing RBAC | `authenticate` JWT validation + `requireRole([...])` middleware + Zod input schemas + UUID path regex | Express 5 Middleware | `backend/tests/security_and_routes.test.ts` |
