import { Request, Response, NextFunction } from "express";
import { prisma } from "../config/db";
import { ApiError, sendSuccess } from "../utils/response";
import {
  createItrSchema,
  isValidUuid,
  parsePagination,
  reviewItrSchema,
  submitItrSchema,
} from "../utils/validators";
import {
  SUBMITTABLE_ITR_STATUSES,
  canSubmitItrStatus,
  canTransitionItrStatus,
  isStudentItrOwner,
  validateItrDeliverables,
} from "../utils/itrLifecycle";

async function resolveIndustryIds(profileId: string): Promise<string[]> {
  const assignments = await prisma.industry_users.findMany({
    where: { user_id: profileId },
    select: { industry_id: true },
  });
  return assignments.map((a) => a.industry_id);
}

async function resolveMentorStudentIds(profileId: string): Promise<string[]> {
  const assignments = await prisma.faculty_mentor_assignments.findMany({
    where: { mentor_id: profileId },
    include: { students: { select: { id: true, user_id: true } } },
  });
  const ids = new Set<string>();
  for (const a of assignments) {
    if (a.student_id) ids.add(a.student_id);
    if (a.students?.user_id) ids.add(a.students.user_id);
  }
  return Array.from(ids);
}

function getStudentIdentifiers(user?: { studentId?: string; profileId: string }): string[] {
  return [user?.studentId, user?.profileId].filter((v): v is string => Boolean(v));
}

export class ItrController {
  /**
   * GET /itr
   * List ITR submissions with role scoping and student/internship associations.
   */
  static async getAll(req: Request, res: Response, next: NextFunction) {
    try {
      const { page, limit, skip } = parsePagination(req.query);
      const user = req.user;
      if (!user) throw ApiError.unauthorized();

      const where: any = {};
      if (user.role === "student") {
        const studentIds = getStudentIdentifiers(user);
        if (studentIds.length === 0) {
          throw ApiError.forbidden("No student profile found");
        }
        where.student_id = { in: studentIds };
      } else if (user.role === "industry_supervisor") {
        const industryIds = await resolveIndustryIds(user.profileId);
        if (industryIds.length === 0) {
          return sendSuccess(res, {
            data: [],
            pagination: { page, limit, total: 0, totalPages: 0 },
          });
        }
        where.internships = {
          industry_id: { in: industryIds },
        };
      } else if (user.role === "faculty_mentor") {
        const studentIds = await resolveMentorStudentIds(user.profileId);
        if (studentIds.length === 0) {
          return sendSuccess(res, {
            data: [],
            pagination: { page, limit, total: 0, totalPages: 0 },
          });
        }
        where.student_id = { in: studentIds };
      }

      const [total, itrs] = await Promise.all([
        prisma.itrs.count({ where }),
        prisma.itrs.findMany({
          where,
          skip,
          take: limit,
          orderBy: { created_at: "desc" },
          include: {
            students: {
              include: {
                profiles: {
                  select: { full_name: true, enrollment_no: true },
                },
              },
            },
            internships: {
              select: {
                internship_title: true,
                title: true,
                company_name: true,
              },
            },
          },
        }),
      ]);

      const missingIds = itrs.filter((r) => !r.students).map((r) => r.student_id);
      const fallbackProfiles = new Map<string, string>();
      if (missingIds.length > 0) {
        const profiles = await prisma.profiles.findMany({
          where: { id: { in: missingIds } },
          select: { id: true, full_name: true },
        });
        profiles.forEach((p) => {
          if (p.full_name) fallbackProfiles.set(p.id, p.full_name);
        });
      }

      const data = itrs.map((itr) => ({
        id: itr.id,
        internshipId: itr.internship_id,
        studentId: itr.student_id,
        studentName:
          itr.students?.profiles?.full_name ||
          fallbackProfiles.get(itr.student_id) ||
          "Student",
        internshipTitle:
          itr.internships?.internship_title || itr.internships?.title || "Internship",
        companyName: itr.internships?.company_name || "Company",
        status: itr.status,
        submittedAt: itr.submitted_at,
        verifiedAt: itr.verified_at,
        projectTitle: itr.project_title,
        workDone: itr.work_done,
        technologiesUsed: itr.technologies_used,
      }));

      return sendSuccess(res, {
        data,
        pagination: {
          page,
          limit,
          total,
          totalPages: Math.ceil(total / limit),
        },
      });
    } catch (error) {
      next(error);
    }
  }

  /**
   * POST /itr
   * Initialize or retrieve an editable draft ITR for a verified student-internship pair.
   */
  static async createDraft(req: Request, res: Response, next: NextFunction) {
    try {
      const user = req.user;
      if (!user) throw ApiError.unauthorized();

      if (user.role !== "student") {
        throw ApiError.forbidden("Only students can initialize an ITR.");
      }
      const studentIds = getStudentIdentifiers(user);
      if (studentIds.length === 0) {
        throw ApiError.forbidden("Only students with a valid enrollment profile can initialize an ITR.");
      }

      const parsed = createItrSchema.parse(req.body);

      const internship = await prisma.internships.findUnique({
        where: { id: parsed.internship_id },
        select: {
          id: true,
          student_id: true,
          status: true,
          internship_title: true,
          title: true,
        },
      });

      if (!internship) {
        throw ApiError.notFound("Associated internship not found");
      }

      if (!studentIds.includes(internship.student_id)) {
        throw ApiError.forbidden(
          "Access denied: this internship is not associated with your student account"
        );
      }

      const internStatus = String(internship.status || "").toLowerCase();
      if (internStatus === "cancelled" || internStatus === "rejected") {
        throw ApiError.badRequest(
          `Cannot initialize ITR for a ${internStatus} internship`
        );
      }

      const existing = await prisma.itrs.findUnique({
        where: { internship_id: parsed.internship_id },
      });

      if (existing) {
        const submitCheck = canSubmitItrStatus(existing.status);
        if (!submitCheck.allowed) {
          throw ApiError.conflict(submitCheck.reason!);
        }
        return sendSuccess(res, existing, { statusCode: 200 });
      }

      const canonicalStudentId = user.studentId || internship.student_id || user.profileId;
      let created;
      try {
        created = await prisma.itrs.create({
          data: {
            internship_id: parsed.internship_id,
            student_id: canonicalStudentId,
            status: "draft",
            project_title:
              parsed.project_title ||
              internship.internship_title ||
              internship.title ||
              null,
            content: parsed.content?.trim() || null,
            work_done: parsed.work_done?.trim() || null,
          },
        });
      } catch (err: any) {
        if (err?.code === "P2002") {
          const raced = await prisma.itrs.findUnique({
            where: { internship_id: parsed.internship_id },
          });
          if (raced) {
            const submitCheck = canSubmitItrStatus(raced.status);
            if (!submitCheck.allowed) {
              throw ApiError.conflict(submitCheck.reason!);
            }
            return sendSuccess(res, raced, { statusCode: 200 });
          }
        }
        throw err;
      }

      return sendSuccess(res, created, { statusCode: 201 });
    } catch (error) {
      next(error);
    }
  }

  /**
   * GET /itr/:id
   * Retrieve single ITR details with ownership checks.
   */
  static async getById(req: Request, res: Response, next: NextFunction) {
    try {
      const user = req.user;
      if (!user) throw ApiError.unauthorized();

      const id = typeof req.params.id === "string" ? req.params.id : String(req.params.id || "");
      if (!isValidUuid(id)) {
        throw ApiError.badRequest("Invalid ITR UUID");
      }

      const itr = await prisma.itrs.findUnique({
        where: { id },
        include: {
          students: {
            include: {
              profiles: true,
            },
          },
          internships: true,
        },
      });

      if (!itr) {
        throw ApiError.notFound("ITR not found");
      }

      if (user.role === "student") {
        const studentIds = getStudentIdentifiers(user);
        if (studentIds.length === 0 || !studentIds.includes(itr.student_id)) {
          throw ApiError.forbidden("Access denied: you can only view your own ITR");
        }
      } else if (user.role === "industry_supervisor") {
        const industryIds = await resolveIndustryIds(user.profileId);
        if (!industryIds.includes(itr.internships.industry_id)) {
          throw ApiError.forbidden("Access denied: ITR belongs to another organization");
        }
      } else if (user.role === "faculty_mentor") {
        const mentorStudentIds = await resolveMentorStudentIds(user.profileId);
        if (!mentorStudentIds.includes(itr.student_id)) {
          throw ApiError.forbidden("Access denied: student is not assigned to you as a mentee");
        }
      }

      return sendSuccess(res, itr);
    } catch (error) {
      next(error);
    }
  }

  /**
   * PATCH /itr/:id/review
   * Review an ITR submission, assign optional rubric scores and verify.
   */
  static async review(req: Request, res: Response, next: NextFunction) {
    try {
      const user = req.user;
      if (!user) throw ApiError.unauthorized();

      const id = typeof req.params.id === "string" ? req.params.id : String(req.params.id || "");
      if (!isValidUuid(id)) {
        throw ApiError.badRequest("Invalid ITR UUID");
      }

      const existing = await prisma.itrs.findUnique({
        where: { id },
        include: {
          internships: {
            select: { id: true, industry_id: true, company_name: true, student_id: true },
          },
        },
      });
      if (!existing) {
        throw ApiError.notFound("ITR not found");
      }

      if (user.role === "industry_supervisor") {
        const industryIds = await resolveIndustryIds(user.profileId);
        if (!industryIds.includes(existing.internships.industry_id)) {
          throw ApiError.forbidden(
            "Access denied: ITR does not belong to your assigned organization"
          );
        }
      } else if (user.role === "faculty_mentor") {
        const mentorStudentIds = await resolveMentorStudentIds(user.profileId);
        if (!mentorStudentIds.includes(existing.student_id)) {
          throw ApiError.forbidden(
            "Access denied: student is not assigned to you as a mentee"
          );
        }
      }

      if (existing.status === "verified") {
        throw ApiError.conflict(
          "Verified ITR submissions are finalized and cannot be modified."
        );
      }

      const parsed = reviewItrSchema.parse(req.body);
      const transitionCheck = canTransitionItrStatus(existing.status, parsed.status);
      if (!transitionCheck.allowed) {
        throw ApiError.conflict(transitionCheck.reason!);
      }

      const now = new Date();
      const verifiedAtValue =
        parsed.status === "approved" || parsed.status === "verified" ? now : undefined;

      const updated = await prisma.$transaction(async (tx) => {
        const guard = await tx.itrs.updateMany({
          where: { id, status: existing.status },
          data: {
            status: parsed.status,
            remarks: parsed.remarks?.trim(),
            reviewer_name: parsed.reviewer_name || user.email || "Reviewer",
            reviewer_id: user.profileId,
            reviewed_at: now,
            ...(verifiedAtValue ? { verified_at: verifiedAtValue } : {}),
            updated_at: now,
          },
        });

        if (guard.count === 0) {
          throw ApiError.conflict(
            "ITR was modified concurrently by another request; please refresh and retry."
          );
        }

        const row = await tx.itrs.findUnique({ where: { id } });
        if (!row) {
          throw ApiError.notFound("ITR not found after review update");
        }

        const hasAllScores =
          parsed.technical_score !== undefined &&
          parsed.work_quality_score !== undefined &&
          parsed.punctuality_score !== undefined &&
          parsed.presentation_score !== undefined;

        if (hasAllScores) {
          const totalScore =
            parsed.technical_score! +
            parsed.work_quality_score! +
            parsed.punctuality_score! +
            parsed.presentation_score!;
          let grade = "F";
          if (totalScore >= 90) grade = "A+";
          else if (totalScore >= 80) grade = "A";
          else if (totalScore >= 70) grade = "B";
          else if (totalScore >= 60) grade = "C";
          else if (totalScore >= 50) grade = "D";

          const studentRow = await tx.students.findFirst({
            where: {
              OR: [{ id: existing.student_id }, { user_id: existing.student_id }],
            },
            select: { id: true },
          });
          const existingEval = await tx.evaluations.findFirst({
            where: { internship_id: existing.internship_id },
            orderBy: { created_at: "desc" },
            select: { id: true },
          });

          if (existingEval) {
            await tx.evaluations.update({
              where: { id: existingEval.id },
              data: {
                evaluator_id: user.profileId,
                score: totalScore,
                marks: totalScore,
                total_score: totalScore,
                grade,
                remarks: parsed.remarks?.trim() || "ITR evaluation recorded",
                status: "submitted",
                submitted_at: now,
                updated_at: now,
              },
            });
          } else {
            await tx.evaluations.create({
              data: {
                internship_id: existing.internship_id,
                student_id: studentRow?.id ?? null,
                industry_id: existing.internships.industry_id,
                evaluator_id: user.profileId,
                score: totalScore,
                marks: totalScore,
                total_score: totalScore,
                grade,
                remarks: parsed.remarks?.trim() || "ITR evaluation recorded",
                status: "submitted",
                submitted_at: now,
              },
            });
          }
        }

        if (
          parsed.status === "approved" ||
          parsed.status === "rejected" ||
          parsed.status === "changes_requested" ||
          parsed.status === "verified"
        ) {
          const action =
            parsed.status === "verified" ? "approved" : parsed.status;
          await tx.itr_reviews.create({
            data: {
              itr_id: existing.id,
              reviewer_id: user.profileId,
              action: action as "approved" | "rejected" | "changes_requested",
              remarks: parsed.remarks?.trim() || null,
            },
          });
        }

        return row;
      });

      // Trigger student notification only when not already covered by the
      // live PostgreSQL `on_itr_status_changed` AFTER UPDATE trigger.
      const dbTriggerStatuses = new Set([
        "approved",
        "verified",
        "rejected",
        "changes_requested",
      ]);
      const statusChanged = existing.status !== parsed.status;
      if (!(statusChanged && dbTriggerStatuses.has(parsed.status))) {
        try {
          const studentRow = await prisma.students.findFirst({
            where: {
              OR: [{ id: existing.student_id }, { user_id: existing.student_id }],
            },
            select: { user_id: true, id: true },
          });
          const recipientUserId = studentRow?.user_id || existing.student_id;

          let notifType: any = "system";
          let notifTitle = "ITR Status Updated";
          if (parsed.status === "approved" || parsed.status === "verified") {
            notifType = "itr_approved";
            notifTitle = parsed.status === "verified" ? "ITR Verified & Approved" : "ITR Approved";
          } else if (parsed.status === "rejected") {
            notifType = "itr_rejected";
            notifTitle = "ITR Rejected";
          } else if (parsed.status === "changes_requested") {
            notifType = "itr_changes_requested";
            notifTitle = "ITR Changes Requested";
          } else if (parsed.status === "under_review") {
            notifTitle = "ITR Under Review";
          }

          await prisma.notifications.create({
            data: {
              recipient_id: recipientUserId,
              type: notifType,
              title: notifTitle,
              message: `Your ITR for ${
                existing.internships.company_name || "your internship"
              } has been updated to '${parsed.status}'. ${
                parsed.remarks ? `Remarks: ${parsed.remarks}` : ""
              }`,
              reference_type: "itr",
              reference_id: existing.id,
            },
          });
        } catch (notifErr) {
          console.warn("Failed to create student notification for ITR review:", notifErr);
        }
      }

      return sendSuccess(res, {
        id: updated.id,
        status: updated.status,
        remarks: updated.remarks,
        reviewedAt: updated.reviewed_at,
        message: "ITR reviewed successfully",
      });
    } catch (error) {
      next(error);
    }
  }

  /**
   * POST /itr/:id/submit
   * Submit or resubmit an ITR with strict validation and reviewer notifications.
   */
  static async submit(req: Request, res: Response, next: NextFunction) {
    try {
      const user = req.user;
      if (!user) throw ApiError.unauthorized();

      if (user.role !== "student") {
        throw ApiError.forbidden("Only students can submit an ITR.");
      }

      const id = typeof req.params.id === "string" ? req.params.id : String(req.params.id || "");
      if (!isValidUuid(id)) {
        throw ApiError.badRequest("Invalid ITR UUID");
      }

      const parsed = submitItrSchema.parse(req.body);

      const existing = await prisma.itrs.findUnique({
        where: { id },
        include: {
          internships: {
            select: {
              id: true,
              industry_id: true,
              company_name: true,
              student_id: true,
              status: true,
            },
          },
        },
      });

      if (!existing) {
        throw ApiError.notFound("ITR not found");
      }

      if (!existing.internships) {
        throw ApiError.badRequest("Associated internship does not exist");
      }

      // Verification of student ownership against both ITR and linked internship
      const studentIds = getStudentIdentifiers(user);
      if (studentIds.length === 0) {
        throw ApiError.forbidden("Student enrollment record not found for this account.");
      }
      if (
        !isStudentItrOwner({
          studentIds,
          itrStudentId: existing.student_id,
          internshipStudentId: existing.internships.student_id,
        })
      ) {
        throw ApiError.forbidden(
          "Access denied: you are not associated with this ITR or its internship"
        );
      }

      const internStatus = String(existing.internships.status || "").toLowerCase();
      if (internStatus === "cancelled" || internStatus === "rejected") {
        throw ApiError.badRequest(
          `Cannot submit ITR because the associated internship is '${internStatus}'.`
        );
      }

      // Duplicate submission & finalized ITR check
      const submitCheck = canSubmitItrStatus(existing.status);
      if (!submitCheck.allowed) {
        throw ApiError.conflict(submitCheck.reason!);
      }

      const effectiveContent = (parsed.content || parsed.workDone || "").trim();
      const effectiveZip = parsed.projectZipPath ?? existing.project_zip_path;
      const effectivePpt =
        parsed.presentationPath ??
        existing.presentation_path ??
        existing.project_presentation_path ??
        existing.project_ppt_path;
      const effectiveCert = parsed.certificateUrl ?? existing.document_path;

      const docCheck = validateItrDeliverables({
        projectZipPath: effectiveZip,
        presentationPath: effectivePpt,
        certificateUrl: effectiveCert,
        requireDocuments: true,
      });
      if (!docCheck.allowed) {
        throw ApiError.badRequest(docCheck.reason!);
      }

      const now = new Date();
      const updated = await prisma.$transaction(async (tx) => {
        const guard = await tx.itrs.updateMany({
          where: {
            id,
            status: { in: [...SUBMITTABLE_ITR_STATUSES] },
          },
          data: {
            status: "submitted",
            content: effectiveContent,
            work_done: (parsed.workDone || effectiveContent).trim(),
            technologies_used:
              parsed.technologiesUsed?.trim() || existing.technologies_used,
            key_learnings: parsed.keyLearnings?.trim() || existing.key_learnings,
            challenges_faced:
              parsed.challengesFaced?.trim() || existing.challenges_faced,
            project_zip_path: effectiveZip,
            presentation_path: effectivePpt,
            document_path: effectiveCert,
            submitted_at: now,
            updated_at: now,
          },
        });

        if (guard.count === 0) {
          throw ApiError.conflict(
            "Duplicate submission blocked: ITR status changed concurrently."
          );
        }

        const row = await tx.itrs.findUnique({ where: { id } });
        if (!row) {
          throw ApiError.notFound("ITR not found after submission");
        }
        return row;
      });

      // Notify industry supervisor / reviewer on resubmission or submission
      try {
        const supervisors = await prisma.industry_users.findMany({
          where: { industry_id: existing.internships.industry_id },
          select: { user_id: true },
        });

        for (const sup of supervisors) {
          await prisma.notifications.create({
            data: {
              recipient_id: sup.user_id,
              type: "itr_submitted",
              title: "ITR Submitted for Review",
              message: `An ITR has been submitted/resubmitted for ${
                existing.internships.company_name || "your company"
              } and requires review.`,
              reference_type: "itr",
              reference_id: existing.id,
            },
          });
        }
      } catch (notifErr) {
        console.warn("Failed to notify supervisors of ITR submission:", notifErr);
      }

      return sendSuccess(res, {
        id: updated.id,
        status: updated.status,
        submittedAt: updated.submitted_at,
        message: "ITR submitted successfully",
      });
    } catch (error) {
      next(error);
    }
  }
}
