import { Request, Response, NextFunction } from "express";
import { Prisma } from "../../generated/prisma/client";
import { prisma } from "../config/db";
import { AuthUser } from "../middleware/auth";
import { ApiError, sendSuccess } from "../utils/response";
import { isValidUuid } from "../utils/validators";

interface FacultyScope {
  restricted: boolean;
  assignedStudentIds: string[];
  department: string | null;
}

function normalizeBranch(raw?: string | null): string {
  const clean = (raw || "").toLowerCase().trim().replace(/\s+/g, " ");
  const aliases: Record<string, string> = {
    cse: "cse",
    cs: "cse",
    "computer science": "cse",
    "computer science & engineering": "cse",
    "computer science and engineering": "cse",
    it: "it",
    "information technology": "it",
    iot: "iot",
    "internet of things": "iot",
    ce: "civil",
    civil: "civil",
    "civil engineering": "civil",
    me: "mechanical",
    mech: "mechanical",
    mechanical: "mechanical",
    "mechanical engineering": "mechanical",
    ee: "electrical",
    electrical: "electrical",
    "electrical engineering": "electrical",
    ece: "ece",
    ec: "ece",
    electronics: "ece",
    "electronics & communication": "ece",
    "electronics and communication engineering": "ece",
  };
  return aliases[clean] || clean;
}

async function resolveFacultyScope(user?: AuthUser): Promise<FacultyScope> {
  if (!user || user.role !== "faculty_mentor") {
    return { restricted: false, assignedStudentIds: [], department: null };
  }

  const [assignments, facultyDetail, profile] = await Promise.all([
    prisma.faculty_mentor_assignments.findMany({
      where: { mentor_id: user.profileId },
      include: { students: { select: { id: true, user_id: true } } },
    }),
    prisma.faculty_details.findUnique({
      where: { user_id: user.profileId },
      select: { department: true },
    }),
    prisma.profiles.findUnique({
      where: { id: user.profileId },
      select: { department: true, branch: true },
    }),
  ]);

  const assignedSet = new Set<string>();
  for (const a of assignments) {
    if (a.student_id) assignedSet.add(a.student_id);
    if (a.students?.user_id) assignedSet.add(a.students.user_id);
  }

  const department =
    facultyDetail?.department?.trim() ||
    profile?.department?.trim() ||
    profile?.branch?.trim() ||
    user.department?.trim() ||
    null;

  return {
    restricted: true,
    assignedStudentIds: Array.from(assignedSet),
    department,
  };
}

function isStudentInFacultyScope(
  scope: FacultyScope,
  studentIdentifiers: (string | null | undefined)[],
  studentDepartment: string | null | undefined
): boolean {
  if (!scope.restricted) return true;

  if (
    studentIdentifiers.some(
      (id) => Boolean(id) && scope.assignedStudentIds.includes(id!)
    )
  ) {
    return true;
  }

  if (scope.department && studentDepartment) {
    return normalizeBranch(scope.department) === normalizeBranch(studentDepartment);
  }

  return false;
}

async function fetchAttendanceRatesByInternship(
  internshipIds: string[]
): Promise<Map<string, number>> {
  const rates = new Map<string, number>();
  if (internshipIds.length === 0) return rates;

  try {
    const rows = await prisma.$queryRaw<
      { internship_id: string; total: number; present: number }[]
    >`
      SELECT
        internship_id,
        COUNT(*)::int AS total,
        COUNT(*) FILTER (WHERE status = 'present')::int AS present
      FROM public.attendance
      WHERE internship_id IN (${Prisma.join(internshipIds)})
      GROUP BY internship_id
    `;
    for (const row of rows) {
      if (row.total > 0) {
        rates.set(
          row.internship_id,
          Number(((row.present / row.total) * 100).toFixed(1))
        );
      }
    }
  } catch {
    // Table may not exist on older environments; fall back gracefully
  }
  return rates;
}

async function fetchLatestProgressAtByInternship(
  internshipIds: string[]
): Promise<Map<string, Date>> {
  const latestMap = new Map<string, Date>();
  if (internshipIds.length === 0) return latestMap;

  try {
    const rows = await prisma.$queryRaw<
      { internship_id: string; latest_at: Date }[]
    >`
      SELECT
        internship_id,
        MAX(COALESCE(captured_at, created_at)) AS latest_at
      FROM public.progress_updates
      WHERE internship_id IN (${Prisma.join(internshipIds)})
      GROUP BY internship_id
    `;
    for (const row of rows) {
      if (row.latest_at) latestMap.set(row.internship_id, row.latest_at);
    }
  } catch {
    // Fallback to internship_progress_updates if progress_updates is unavailable
    try {
      const fallbackRows = await prisma.internship_progress_updates.groupBy({
        by: ["internship_id"],
        where: { internship_id: { in: internshipIds } },
        _max: { created_at: true },
      });
      for (const row of fallbackRows) {
        if (row._max.created_at) {
          latestMap.set(row.internship_id, row._max.created_at);
        }
      }
    } catch {
      // Non-blocking
    }
  }
  return latestMap;
}

async function fetchDocumentsByInternship(
  internshipIds: string[]
): Promise<Map<string, any[]>> {
  const docsMap = new Map<string, any[]>();
  if (internshipIds.length === 0) return docsMap;

  try {
    const rows = await prisma.$queryRaw<any[]>`
      SELECT
        id,
        internship_id,
        doc_type,
        file_name,
        file_path,
        status,
        rejection_reason,
        remarks,
        verified_by_name,
        verified_at,
        faculty_status,
        faculty_rejection_reason,
        faculty_remarks,
        faculty_verified_by_name,
        faculty_verified_at,
        created_at
      FROM public.internship_documents
      WHERE internship_id IN (${Prisma.join(internshipIds)})
      ORDER BY created_at DESC
    `;

    for (const row of rows) {
      const list = docsMap.get(row.internship_id) || [];
      list.push({
        id: row.id,
        internship_id: row.internship_id,
        doc_type: row.doc_type || "other",
        file_name: row.file_name || "Document",
        name: row.file_name || "Document",
        file_path: row.file_path,
        status: row.status || "pending",
        rejection_reason: row.rejection_reason,
        remarks: row.remarks,
        verified_by_name: row.verified_by_name,
        verified_at: row.verified_at,
        faculty_status: row.faculty_status || "pending",
        faculty_rejection_reason: row.faculty_rejection_reason,
        faculty_remarks: row.faculty_remarks,
        faculty_verified_by_name: row.faculty_verified_by_name,
        faculty_verified_at: row.faculty_verified_at,
        created_at: row.created_at,
        uploaded_at: row.created_at,
      });
      docsMap.set(row.internship_id, list);
    }
  } catch {
    // Table may not exist on older environments; fall back gracefully
  }
  return docsMap;
}

export class MonitoringController {
  /**
   * GET /monitoring/students
   * Retrieves aggregated student monitoring list for Faculty Mentors and T&P Officers.
   * Enforces faculty authorization scope and supports branch/company/status/search filtering.
   */
  static async getStudents(req: Request, res: Response, next: NextFunction) {
    try {
      const { department, status, company, search } = req.query;
      const scope = await resolveFacultyScope(req.user);

      const internships = await prisma.internships.findMany({
        orderBy: { created_at: "desc" },
        include: {
          students: {
            select: {
              id: true,
              user_id: true,
              roll_number: true,
              department: true,
              batch_year: true,
              profiles: {
                select: {
                  full_name: true,
                  email: true,
                  branch: true,
                  department: true,
                },
              },
            },
          },
          approval_reviews: {
            orderBy: { created_at: "desc" },
            select: {
              status: true,
              review_stage: true,
              created_at: true,
            },
          },
          evaluations: {
            orderBy: { created_at: "desc" },
            take: 1,
            select: {
              total_score: true,
              score: true,
              marks: true,
              grade: true,
              remarks: true,
              profiles: {
                select: {
                  full_name: true,
                },
              },
            },
          },
          itrs: {
            select: {
              status: true,
            },
          },
          certificates: {
            select: {
              id: true,
              status: true,
            },
          },
        },
      });

      const missingStudentIds = internships
        .filter((i) => !i.students)
        .map((i) => i.student_id);
      const fallbackProfiles = new Map<string, any>();
      const fallbackStudents = new Map<string, any>();

      if (missingStudentIds.length > 0) {
        const [profiles, students] = await Promise.all([
          prisma.profiles.findMany({
            where: { id: { in: missingStudentIds } },
            select: {
              id: true,
              full_name: true,
              email: true,
              enrollment_no: true,
              branch: true,
              department: true,
            },
          }),
          prisma.students.findMany({
            where: { user_id: { in: missingStudentIds } },
            select: {
              id: true,
              user_id: true,
              roll_number: true,
              department: true,
              batch_year: true,
            },
          }),
        ]);
        profiles.forEach((p) => fallbackProfiles.set(p.id, p));
        students.forEach((s) => fallbackStudents.set(s.user_id, s));
      }

      // Filter by faculty authorization scope first
      const authorizedInternships = internships.filter((item) => {
        const fbProfile = fallbackProfiles.get(item.student_id);
        const fbStudent = fallbackStudents.get(item.student_id);
        const dept =
          item.students?.department ||
          item.students?.profiles?.branch ||
          item.students?.profiles?.department ||
          fbStudent?.department ||
          fbProfile?.branch ||
          fbProfile?.department ||
          null;
        return isStudentInFacultyScope(
          scope,
          [item.student_id, item.students?.id, item.students?.user_id, fbStudent?.id, fbStudent?.user_id],
          dept
        );
      });

      const internshipIds = authorizedInternships.map((i) => i.id);
      const [attendanceRates, documentsByInternship] = await Promise.all([
        fetchAttendanceRatesByInternship(internshipIds),
        fetchDocumentsByInternship(internshipIds),
      ]);

      const deptFilter = typeof department === "string" ? department.trim() : "";
      const statusFilter = typeof status === "string" ? status.trim().toLowerCase() : "";
      const companyFilter = typeof company === "string" ? company.trim().toLowerCase() : "";
      const searchFilter = typeof search === "string" ? search.trim().toLowerCase() : "";

      const items = authorizedInternships
        .map((item) => {
          const fbProfile = fallbackProfiles.get(item.student_id);
          const fbStudent = fallbackStudents.get(item.student_id);

          const studentName =
            item.students?.profiles?.full_name || fbProfile?.full_name || "Unknown Student";
          const studentEmail =
            item.students?.profiles?.email || fbProfile?.email || null;
          const internshipTitle =
            item.internship_title || item.title || "Untitled Internship";
          const latestReview = item.approval_reviews[0];
          const appStatus = (latestReview?.status || item.status || "pending").toLowerCase();
          const docs = documentsByInternship.get(item.id) || [];
          const hasPendingDocs = docs.some(
            (d) => (d.faculty_status || "pending").toLowerCase() === "pending"
          );
          const hasPending =
            appStatus === "pending" ||
            appStatus === "under_review" ||
            hasPendingDocs;
          const latestEval = item.evaluations[0];
          const rawScore = latestEval?.total_score ?? latestEval?.score ?? latestEval?.marks;
          const cert = Array.isArray(item.certificates)
            ? item.certificates[0]
            : item.certificates;
          const resolvedDept =
            item.students?.department ||
            fbStudent?.department ||
            item.students?.profiles?.branch ||
            item.students?.profiles?.department ||
            fbProfile?.branch ||
            fbProfile?.department ||
            null;
          const resolvedRoll =
            item.students?.roll_number ||
            fbStudent?.roll_number ||
            fbProfile?.enrollment_no ||
            null;

          return {
            studentId: item.student_id,
            studentName,
            studentEmail,
            internshipId: item.id,
            internshipTitle,
            companyName: item.company_name,
            internshipStatus: item.status,
            applicationStatus: appStatus,
            department: resolvedDept,
            rollNumber: resolvedRoll,
            batchYear: item.students?.batch_year || fbStudent?.batch_year || null,
            progress: item.progress || 0,
            itrStatus: item.itrs?.status || null,
            hasCertificate: Boolean(cert),
            certificateStatus: cert?.status || null,
            hasPendingApprovals: hasPending,
            companyEvaluationScore:
              rawScore !== null && rawScore !== undefined ? Number(rawScore) : null,
            companyEvaluationGrade: latestEval?.grade || null,
            companyRemarks: latestEval?.remarks || null,
            companyEvaluatorName: latestEval?.profiles?.full_name || null,
            attendanceRate: attendanceRates.get(item.id) ?? null,
            documents: docs,
          };
        })
        .filter((row) => {
          if (deptFilter && normalizeBranch(row.department) !== normalizeBranch(deptFilter)) {
            return false;
          }
          if (statusFilter && statusFilter !== "all") {
            const st = (row.internshipStatus || row.applicationStatus || "").toLowerCase();
            if (statusFilter === "ongoing") {
              if (!["active", "approved", "in_progress"].includes(st)) return false;
            } else if (st !== statusFilter) {
              return false;
            }
          }
          if (
            companyFilter &&
            !(row.companyName || "").toLowerCase().includes(companyFilter)
          ) {
            return false;
          }
          if (searchFilter) {
            const matches =
              row.studentName.toLowerCase().includes(searchFilter) ||
              (row.studentEmail || "").toLowerCase().includes(searchFilter) ||
              (row.rollNumber || "").toLowerCase().includes(searchFilter) ||
              (row.companyName || "").toLowerCase().includes(searchFilter) ||
              row.internshipTitle.toLowerCase().includes(searchFilter);
            if (!matches) return false;
          }
          return true;
        });

      return sendSuccess(res, items, {
        count: items.length,
      });
    } catch (error) {
      next(error);
    }
  }

  /**
   * GET /monitoring/students/:id
   * Detailed student monitoring view for a specific student.
   * Enforces faculty authorization scope and returns timeline timestamps & documents.
   */
  static async getStudentDetails(req: Request, res: Response, next: NextFunction) {
    try {
      const idParam = req.params.id;
      const studentId =
        typeof idParam === "string" ? idParam : idParam?.[0] || "";

      if (!isValidUuid(studentId)) {
        throw ApiError.badRequest("Invalid student ID: must be a valid UUID");
      }

      const { internshipId } = req.query;
      if (internshipId !== undefined && (typeof internshipId !== "string" || !isValidUuid(internshipId))) {
        throw ApiError.badRequest("Invalid internshipId parameter: must be a valid UUID");
      }

      const scope = await resolveFacultyScope(req.user);

      const student = await prisma.students.findFirst({
        where: { OR: [{ id: studentId }, { user_id: studentId }] },
        include: {
          profiles: {
            select: {
              id: true,
              full_name: true,
              email: true,
              phone_number: true,
              phone: true,
              address: true,
              avatar_url: true,
              enrollment_no: true,
              department: true,
              branch: true,
              is_active: true,
              created_at: true,
              updated_at: true,
            },
          },
        },
      });

      const fallbackProfile = student
        ? null
        : await prisma.profiles.findUnique({
            where: { id: studentId },
            select: {
              id: true,
              full_name: true,
              email: true,
              phone_number: true,
              phone: true,
              address: true,
              avatar_url: true,
              enrollment_no: true,
              department: true,
              branch: true,
              is_active: true,
              created_at: true,
              updated_at: true,
            },
          });

      if (!student && !fallbackProfile) {
        throw ApiError.notFound(`Student with ID '${studentId}' was not found`);
      }

      const profileData = student?.profiles || fallbackProfile;
      const resolvedDept =
        student?.department || profileData?.department || profileData?.branch || null;

      if (
        !isStudentInFacultyScope(
          scope,
          [studentId, student?.id, student?.user_id, profileData?.id],
          resolvedDept
        )
      ) {
        throw ApiError.forbidden(
          "Access denied: this student is outside your mentorship or department scope"
        );
      }

      const candidateStudentIds = Array.from(
        new Set(
          [student?.id, student?.user_id, student?.profiles?.id, fallbackProfile?.id].filter(
            (v): v is string => Boolean(v)
          )
        )
      );

      const internshipWhere: any = { student_id: { in: candidateStudentIds } };
      if (typeof internshipId === "string" && isValidUuid(internshipId)) {
        internshipWhere.id = internshipId;
      }

      const internship = await prisma.internships.findFirst({
        where: internshipWhere,
        orderBy: { created_at: "desc" },
        include: {
          industries: {
            select: {
              name: true,
              address: true,
              contact_email: true,
              contact_phone: true,
            },
          },
          itrs: {
            include: {
              profiles: {
                select: { full_name: true },
              },
            },
          },
          certificates: true,
          evaluations: {
            orderBy: { created_at: "desc" },
            take: 1,
            include: {
              profiles: { select: { full_name: true } },
            },
          },
          approval_reviews: {
            orderBy: { created_at: "desc" },
            include: {
              profiles: { select: { full_name: true, role: true } },
            },
          },
        },
      });

      const [attendanceRates, documentsByInternship, latestProgressMap] = internship
        ? await Promise.all([
            fetchAttendanceRatesByInternship([internship.id]),
            fetchDocumentsByInternship([internship.id]),
            fetchLatestProgressAtByInternship([internship.id]),
          ])
        : [new Map<string, number>(), new Map<string, any[]>(), new Map<string, Date>()];

      const latestEval = internship?.evaluations?.[0];
      const evalRawScore =
        latestEval?.total_score ?? latestEval?.score ?? latestEval?.marks;
      const cert = Array.isArray(internship?.certificates)
        ? internship?.certificates[0]
        : internship?.certificates;

      const detail = {
        studentId: student?.id || profileData!.id,
        userId: profileData?.id,
        studentName: profileData?.full_name || "Unknown Student",
        studentEmail: profileData?.email || "N/A",
        rollNumber: student?.roll_number || profileData?.enrollment_no || null,
        department: resolvedDept,
        branch: profileData?.branch || student?.department || profileData?.department || null,
        batchYear: student?.batch_year || null,
        phone: profileData?.phone_number || profileData?.phone || null,
        address: profileData?.address || null,
        avatarUrl: profileData?.avatar_url || null,
        isActive: profileData?.is_active ?? true,
        profileCreatedAt: profileData?.created_at || null,
        profileUpdatedAt: profileData?.updated_at || null,
        internshipId: internship?.id || null,
        internshipTitle:
          internship?.internship_title || internship?.title || null,
        companyName: internship?.industries?.name || internship?.company_name || null,
        industryName: internship?.industries?.name || internship?.company_name || null,
        industryAddress: internship?.industries?.address || null,
        industryEmail: internship?.industries?.contact_email || null,
        industryPhone: internship?.industries?.contact_phone || null,
        internshipMode: internship?.mode || null,
        internshipStatus: internship?.status || null,
        internshipCreatedAt: internship?.created_at || null,
        startDate: internship?.start_date || null,
        endDate: internship?.end_date || null,
        progress: internship?.progress || 0,
        latestProgressAt: internship ? latestProgressMap.get(internship.id) || null : null,
        description: internship?.description || null,
        itrId: internship?.itrs?.id || null,
        itrStatus: internship?.itrs?.status || null,
        itrContent: internship?.itrs?.content || null,
        itrProjectTitle:
          internship?.itrs?.project_title || internship?.internship_title || null,
        itrProjectDescription: internship?.itrs?.project_description || null,
        itrWorkDone: internship?.itrs?.work_done || null,
        itrTechnologiesUsed: internship?.itrs?.technologies_used || null,
        itrKeyLearnings: internship?.itrs?.key_learnings || null,
        itrChallengesFaced: internship?.itrs?.challenges_faced || null,
        itrDocumentPath: internship?.itrs?.document_path || null,
        itrProjectZipPath: internship?.itrs?.project_zip_path || null,
        itrPresentationPath:
          internship?.itrs?.presentation_path ||
          internship?.itrs?.project_presentation_path ||
          internship?.itrs?.project_ppt_path ||
          null,
        itrSubmittedAt: internship?.itrs?.submitted_at || null,
        itrReviewedAt: internship?.itrs?.reviewed_at || null,
        itrVerifiedAt: internship?.itrs?.verified_at || null,
        itrReviewerName:
          internship?.itrs?.reviewer_name || internship?.itrs?.profiles?.full_name || null,
        itrRemarks: internship?.itrs?.remarks || null,
        certificateId: cert?.id || null,
        certificateFilePath: cert?.file_path || cert?.document_path || null,
        certificateStatus: cert?.status || null,
        certificateCreatedAt: cert?.created_at || null,
        certificateUpdatedAt: cert?.updated_at || null,
        companyEvaluationScore:
          evalRawScore !== null && evalRawScore !== undefined ? Number(evalRawScore) : null,
        companyEvaluationGrade: latestEval?.grade || null,
        companyRemarks: latestEval?.remarks || null,
        companyEvaluatorName: latestEval?.profiles?.full_name || null,
        attendanceRate: internship ? attendanceRates.get(internship.id) ?? null : null,
        documents: internship ? documentsByInternship.get(internship.id) || [] : [],
        approvalReviews: (internship?.approval_reviews || []).map((r) => ({
          id: r.id,
          reviewStage: r.review_stage,
          status: r.status,
          remarks: r.remarks,
          reviewerName: r.profiles?.full_name || "Reviewer",
          reviewerRole: r.profiles?.role || null,
          createdAt: r.created_at,
        })),
      };

      return sendSuccess(res, detail);
    } catch (error) {
      next(error);
    }
  }

  /**
   * PATCH /monitoring/documents/:id
   * Verify or reject student documents/certificates by faculty mentor or T&P officer.
   * Enforces faculty authorization scope, rejection reason validation, and duplicate guard.
   */
  static async verifyDocument(req: Request, res: Response, next: NextFunction) {
    try {
      const idParam = req.params.id;
      const documentId =
        typeof idParam === "string" ? idParam : idParam?.[0] || "";

      if (!isValidUuid(documentId)) {
        throw ApiError.badRequest("Invalid document ID: must be a valid UUID");
      }

      const { status, remarks, rejectionReason } = req.body;

      if (!status || !["approved", "rejected", "verified"].includes(status)) {
        throw ApiError.badRequest("Status must be 'approved', 'rejected', or 'verified'");
      }

      const normalizedFacultyStatus =
        status === "approved" || status === "verified" ? "approved" : "rejected";

      if (
        normalizedFacultyStatus === "rejected" &&
        (!rejectionReason || !String(rejectionReason).trim()) &&
        (!remarks || !String(remarks).trim())
      ) {
        throw ApiError.badRequest("Rejection reason is required when rejecting a document");
      }

      const scope = await resolveFacultyScope(req.user);

      // Check internship_documents first
      try {
        const existingDocs = await prisma.$queryRaw<any[]>`
          SELECT id, internship_id, student_id, faculty_status
          FROM public.internship_documents
          WHERE id = ${documentId}::uuid
          LIMIT 1
        `;

        if (existingDocs.length > 0) {
          const docRow = existingDocs[0];
          if (scope.restricted) {
            const intern = await prisma.internships.findUnique({
              where: { id: docRow.internship_id },
              include: {
                students: {
                  select: {
                    id: true,
                    user_id: true,
                    department: true,
                    profiles: { select: { branch: true, department: true } },
                  },
                },
              },
            });
            const fbProfile = !intern?.students
              ? await prisma.profiles.findUnique({
                  where: { id: docRow.student_id },
                  select: { branch: true, department: true },
                })
              : null;
            const dept =
              intern?.students?.department ||
              intern?.students?.profiles?.branch ||
              intern?.students?.profiles?.department ||
              fbProfile?.branch ||
              fbProfile?.department ||
              null;
            if (
              !isStudentInFacultyScope(
                scope,
                [docRow.student_id, intern?.student_id, intern?.students?.id, intern?.students?.user_id],
                dept
              )
            ) {
              throw ApiError.forbidden(
                "Access denied: you cannot verify documents outside your mentorship or department scope"
              );
            }
          }

          const currentStatus = String(docRow.faculty_status || "pending").toLowerCase();
          if (
            (currentStatus === "approved" || currentStatus === "verified") &&
            normalizedFacultyStatus === "approved"
          ) {
            throw ApiError.conflict("This document is already approved.");
          }
          if (currentStatus === "rejected" && normalizedFacultyStatus === "rejected") {
            throw ApiError.conflict("This document is already rejected.");
          }

          let reviewerName: string | null = null;
          if (req.user?.profileId) {
            const reviewer = await prisma.profiles.findUnique({
              where: { id: req.user.profileId },
              select: { full_name: true },
            });
            reviewerName = reviewer?.full_name || req.user.email || null;
          }

          const updatedDocs = await prisma.$queryRaw<any[]>`
            UPDATE public.internship_documents
            SET
              faculty_status = ${normalizedFacultyStatus},
              faculty_rejection_reason = ${normalizedFacultyStatus === "rejected" ? (rejectionReason || remarks || null) : null},
              faculty_remarks = ${remarks || null},
              faculty_verified_by = ${req.user?.profileId || null}::uuid,
              faculty_verified_by_name = ${reviewerName},
              faculty_verified_at = now()
            WHERE id = ${documentId}::uuid
            RETURNING id, faculty_status, faculty_rejection_reason, faculty_remarks, faculty_verified_by_name, faculty_verified_at
          `;

          if (updatedDocs.length > 0) {
            return sendSuccess(res, updatedDocs[0], {
              message: "Student document verification updated successfully",
            });
          }
        }
      } catch (err) {
        if (err instanceof ApiError) throw err;
        // Ignore if internship_documents table/columns differ and fall through to certificates/verifications
      }

      // Check if certificate exists with this ID
      const cert = await prisma.certificates.findUnique({
        where: { id: documentId },
      });

      if (cert) {
        const newCertStatus =
          status === "approved" || status === "verified" ? "generated" : "pending";
        const updated = await prisma.certificates.update({
          where: { id: documentId },
          data: {
            status: newCertStatus,
            updated_at: new Date(),
          },
        });
        return sendSuccess(res, updated, { message: "Certificate verified successfully" });
      }

      // Check if verification record exists
      const verification = await prisma.verifications.findUnique({
        where: { id: documentId },
      });

      if (verification) {
        const newVerStatus =
          status === "approved" || status === "verified" ? "approved" : "rejected";
        const updated = await prisma.verifications.update({
          where: { id: documentId },
          data: {
            status: newVerStatus,
            remarks: remarks || rejectionReason || null,
            verified_at: new Date(),
            updated_at: new Date(),
          },
        });
        return sendSuccess(res, updated, { message: "Verification record updated successfully" });
      }

      throw ApiError.notFound(`Document with ID '${documentId}' was not found`);
    } catch (error) {
      next(error);
    }
  }

  /**
   * GET /monitoring/dashboard
   * Consolidated Faculty/TP dashboard statistics derived from actual scoped student records.
   */
  static async getDashboardStats(req: Request, res: Response, next: NextFunction) {
    try {
      const stageRaw = typeof req.query.stage === "string" ? req.query.stage.trim() : "";
      if (stageRaw && !["faculty", "tp_admin"].includes(stageRaw)) {
        throw ApiError.badRequest("Invalid stage parameter: expected 'faculty' or 'tp_admin'");
      }

      const effectiveStage =
        stageRaw || (req.user?.role === "tp_officer" ? "tp_admin" : "faculty");
      const scope = await resolveFacultyScope(req.user);

      const internships = await prisma.internships.findMany({
        include: {
          students: {
            select: {
              id: true,
              user_id: true,
              department: true,
              profiles: { select: { branch: true, department: true } },
            },
          },
          approval_reviews: {
            orderBy: { created_at: "desc" },
            select: {
              id: true,
              review_stage: true,
              status: true,
              created_at: true,
            },
          },
        },
      });

      const missingStudentIds = internships
        .filter((i) => !i.students)
        .map((i) => i.student_id);
      const fallbackProfiles = new Map<string, any>();
      const fallbackStudents = new Map<string, any>();

      if (missingStudentIds.length > 0) {
        const [profiles, students] = await Promise.all([
          prisma.profiles.findMany({
            where: { id: { in: missingStudentIds } },
            select: { id: true, branch: true, department: true },
          }),
          prisma.students.findMany({
            where: { user_id: { in: missingStudentIds } },
            select: { id: true, user_id: true, department: true },
          }),
        ]);
        profiles.forEach((p) => fallbackProfiles.set(p.id, p));
        students.forEach((s) => fallbackStudents.set(s.user_id, s));
      }

      const scopedInternships = internships.filter((item) => {
        const fbProfile = fallbackProfiles.get(item.student_id);
        const fbStudent = fallbackStudents.get(item.student_id);
        const dept =
          item.students?.department ||
          item.students?.profiles?.branch ||
          item.students?.profiles?.department ||
          fbStudent?.department ||
          fbProfile?.branch ||
          fbProfile?.department ||
          null;
        return isStudentInFacultyScope(
          scope,
          [item.student_id, item.students?.id, item.students?.user_id, fbStudent?.id, fbStudent?.user_id],
          dept
        );
      });

      const docsMap = await fetchDocumentsByInternship(scopedInternships.map((i) => i.id));

      let pendingApprovals = 0;
      let approvedInternships = 0;
      let rejectedApplications = 0;
      let ongoingInternships = 0;
      let completedInternships = 0;
      const studentsNeedingReview = new Set<string>();
      const distinctStudents = new Set<string>();

      for (const item of scopedInternships) {
        distinctStudents.add(item.student_id);
        const rawStatus = String(item.status || "pending").toLowerCase();

        if (rawStatus === "active" || rawStatus === "approved") {
          ongoingInternships++;
        } else if (rawStatus === "completed") {
          completedInternships++;
        }

        const reviews = item.approval_reviews;
        const facultyReviews = reviews.filter((r) => r.review_stage === "faculty");
        const tpReviews = reviews.filter((r) => r.review_stage === "tp_admin");

        const docs = docsMap.get(item.id) || [];
        const hasPendingDoc = docs.some(
          (d) => String(d.faculty_status || "pending").toLowerCase() === "pending"
        );

        if (effectiveStage === "faculty") {
          if (facultyReviews.length === 0) {
            if (["approved", "active", "completed"].includes(rawStatus)) {
              approvedInternships++;
            } else if (rawStatus === "rejected") {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              studentsNeedingReview.add(item.student_id);
            }
          } else {
            const latest = facultyReviews[0].status.toLowerCase();
            if (latest === "approved") {
              approvedInternships++;
            } else if (latest === "rejected") {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              studentsNeedingReview.add(item.student_id);
            }
          }
          if (hasPendingDoc) {
            studentsNeedingReview.add(item.student_id);
          }
        } else {
          const facultyApproved =
            facultyReviews.some((r) => r.status.toLowerCase() === "approved") ||
            ["approved", "active", "completed"].includes(rawStatus);
          if (!facultyApproved) continue;

          if (tpReviews.length === 0) {
            pendingApprovals++;
            studentsNeedingReview.add(item.student_id);
          } else {
            const latest = tpReviews[0].status.toLowerCase();
            if (latest === "approved") {
              approvedInternships++;
            } else if (latest === "rejected") {
              rejectedApplications++;
            } else {
              pendingApprovals++;
              studentsNeedingReview.add(item.student_id);
            }
          }
        }
      }

      return sendSuccess(res, {
        totalInternships: scopedInternships.length,
        pendingApprovals,
        approvedInternships,
        rejectedApplications,
        ongoingInternships,
        activeInternships: ongoingInternships,
        completedInternships,
        studentsRequiringReview: studentsNeedingReview.size,
        totalStudents: distinctStudents.size,
      });
    } catch (error) {
      next(error);
    }
  }
}
