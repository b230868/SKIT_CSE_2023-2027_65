# Pilot Usability Study & System Usability Scale (SUS) Protocol

> **Data Integrity Notice**: No human participant responses have been fabricated in this repository. Use this protocol to collect real cohort evaluations from SKIT students, faculty mentors, T&P officers, and industry partners, then compute publication statistics automatically with `node scripts/compute_sus_metrics.mjs`.

## 1. Study Design & Standardized Tasks by Role

Recruit `N >= 20` participants spanning all user roles (recommended: 12 Students, 4 Faculty Mentors, 2 T&P Officers, 2 Industry Supervisors). Each participant completes role-specific benchmark tasks while completion status and task duration are timed:

| Role | Standardized Evaluation Tasks | Recorded Objective Metrics |
| :--- | :--- | :--- |
| **Student** | 1. Register/Sign in and update profile.<br>2. Submit an internship application.<br>3. Log one geo-tagged weekly progress update (tested online & airplane-mode offline retry).<br>4. Upload/submit an ITR draft and export PDF progress report. | Task completion rate (%), Time-on-task (s), Offline sync success (%) |
| **Faculty Mentor** | 1. Inspect KPI counts on Faculty Dashboard.<br>2. Filter pending approvals and approve/reject an application with remarks.<br>3. Review a student's Monitoring detail tabs and Department Report. | Decision turnaround time (s), Approval error rate (%) |
| **T&P Officer / Admin** | 1. Verify T&P Notices / NOC & Approval overview.<br>2. Assign an Industry Supervisor or sync verified grades via ERP Sync console. | Queue processing time (s), Sync success (%) |
| **Industry Supervisor** | 1. Review assigned company interns.<br>2. Mark daily attendance and submit a 5-criteria evaluation / ITR review. | Rubric submission time (s), Cross-company isolation pass |

## 2. Standardized 10-Item SUS Instrument (Brooke, 1996)

After completing the tasks, each participant rates statements **Q1–Q10** on a **5-point Likert scale** (`1 = Strongly Disagree` to `5 = Strongly Agree`):

1. I think that I would like to use this system frequently.
2. I found the system unnecessarily complex.
3. I thought the system was easy to use.
4. I think that I would need the support of a technical person to be able to use this system.
5. I found the various functions in this system were well integrated.
6. I thought there was too much inconsistency in this system.
7. I would imagine that most people would learn to use this system very quickly.
8. I found the system very cumbersome to use.
9. I felt very confident using the system.
10. I needed to learn a lot of things before I could get going with this system.

## 3. Computing Results for the IEEE Paper

1. Copy `docs/ieee/sus_responses_template.csv` to a local results file (e.g., `docs/ieee/sus_responses_collected.csv`) and record anonymized participant rows (`P01..PN`).
2. Run the verified scoring tool (implements Brooke's `2.5 * (sum(odd - 1) + sum(5 - even))` formula and 95% confidence intervals):

```sh
node scripts/compute_sus_metrics.mjs docs/ieee/sus_responses_collected.csv
```

3. Report the output (`n`, `mean`, `sd`, `ci95`, `min`, `max`, and per-role `byRole` breakdown) alongside institutional baseline comparison (manual spreadsheet approval turnaround time vs. Prashikshan portal approval turnaround time) in Section VII of `docs/ieee/IEEE_RESEARCH_PAPER_DRAFT.md`.
