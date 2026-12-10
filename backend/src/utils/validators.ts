import { z } from "zod";

const UUID_REGEX =
  /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;

export function isValidUuid(id: string): boolean {
  return typeof id === "string" && UUID_REGEX.test(id.trim());
}

export function parsePagination(query: { page?: any; limit?: any }) {
  const page = Math.max(1, parseInt(query.page, 10) || 1);
  const limit = Math.min(100, Math.max(1, parseInt(query.limit, 10) || 20));
  const skip = (page - 1) * limit;

  return { page, limit, skip };
}

export const updateStudentSchema = z.object({
  department: z.string().min(1).max(100).optional(),
  batch_year: z.number().int().min(2000).max(2100).optional().nullable(),
  full_name: z.string().min(1).max(150).optional(),
  phone_number: z.string().max(20).optional().nullable(),
  address: z.string().max(300).optional().nullable(),
  branch: z.string().max(100).optional().nullable(),
});

export const createInternshipSchema = z.object({
  student_id: z.string().regex(UUID_REGEX, "Invalid student_id UUID").optional(),
  industry_id: z.string().regex(UUID_REGEX, "Invalid industry_id UUID"),
  start_date: z.string().refine((val) => !isNaN(Date.parse(val)), "Invalid start_date"),
  end_date: z.string().refine((val) => !isNaN(Date.parse(val)), "Invalid end_date"),
  internship_title: z.string().min(2).max(150),
  company_name: z.string().min(1).max(150).optional(),
  title: z.string().max(150).optional(),
  mode: z.enum(["onsite", "remote", "hybrid"]).default("onsite"),
  description: z.string().max(1000).optional(),
});

export const updateInternshipSchema = z.object({
  internship_title: z.string().min(2).max(150).optional(),
  company_name: z.string().min(1).max(150).optional(),
  title: z.string().max(150).optional(),
  mode: z.enum(["onsite", "remote", "hybrid"]).optional(),
  description: z.string().max(1000).optional().nullable(),
  status: z
    .enum([
      "planned",
      "active",
      "completed",
      "cancelled",
      "pending",
      "approved",
      "rejected",
      "under_review",
    ])
    .optional(),
  progress: z.number().int().min(0).max(100).optional(),
});

export const createProgressUpdateSchema = z.object({
  progress_percentage: z.number().int().min(0).max(100),
  update_text: z.string().min(3).max(1000),
  latitude: z.number().min(-90).max(90).optional(),
  longitude: z.number().min(-180).max(180).optional(),
  accuracy_m: z.number().min(0).optional(),
  client_ref: z.string().regex(UUID_REGEX, "Invalid client_ref UUID").optional(),
  captured_at: z.string().refine((val) => !isNaN(Date.parse(val)), "Invalid captured_at").optional(),
});

export const createInternshipDocumentSchema = z.object({
  doc_type: z
    .enum(["resume", "offer_letter", "noc", "certificate", "other"])
    .default("other"),
  file_name: z.string().min(1).max(300),
  file_path: z.string().min(1).max(500),
});

export const createApprovalReviewSchema = z.object({
  stage: z.enum(["faculty", "tp_admin"]).optional(),
  status: z.enum(["approved", "rejected", "pending", "changes_requested", "under_review"]),
  remarks: z.string().max(500).optional(),
});

export const createEvaluationSchema = z.object({
  internship_id: z.string().regex(UUID_REGEX, "Invalid internship_id UUID"),
  student_id: z.string().regex(UUID_REGEX, "Invalid student_id UUID").optional(),
  technical_score: z.number().min(0).max(25),
  work_quality_score: z.number().min(0).max(25),
  punctuality_score: z.number().min(0).max(25),
  presentation_score: z.number().min(0).max(25),
  remarks: z.string().max(1000).optional(),
  certificate_status: z.enum(["pending", "verified", "rejected"]).default("pending"),
});

export const createItrSchema = z.object({
  internship_id: z.string().regex(UUID_REGEX, "Invalid internship_id UUID"),
  project_title: z.string().trim().min(2).max(200).optional(),
  content: z.string().max(10000).optional(),
  work_done: z.string().max(10000).optional(),
});

export const submitItrSchema = z
  .object({
    content: z.string().max(10000).optional(),
    workDone: z.string().max(10000).optional(),
    technologiesUsed: z.string().max(1000).optional(),
    keyLearnings: z.string().max(10000).optional(),
    challengesFaced: z.string().max(10000).optional(),
    projectZipPath: z.string().max(500).optional().nullable(),
    presentationPath: z.string().max(500).optional().nullable(),
    certificateUrl: z.string().max(500).optional().nullable(),
  })
  .refine(
    (data) => {
      const effective = (data.content || data.workDone || "").trim();
      return effective.length >= 20;
    },
    {
      message:
        "Work done description is required and must be at least 20 characters long.",
      path: ["content"],
    }
  );

export const reviewItrSchema = z
  .object({
    status: z.enum([
      "draft",
      "submitted",
      "under_review",
      "changes_requested",
      "approved",
      "rejected",
      "verified",
    ]),
    remarks: z.string().max(2000).optional(),
    reviewer_name: z.string().max(150).optional(),
    technical_score: z.number().min(0).max(25).optional(),
    work_quality_score: z.number().min(0).max(25).optional(),
    punctuality_score: z.number().min(0).max(25).optional(),
    presentation_score: z.number().min(0).max(25).optional(),
    certificate_status: z.enum(["pending", "verified", "rejected"]).optional(),
  })
  .refine(
    (data) => {
      if (data.status === "rejected" || data.status === "changes_requested") {
        return Boolean(data.remarks && data.remarks.trim().length >= 3);
      }
      return true;
    },
    {
      message:
        "Reviewer remarks (minimum 3 characters) are required when rejecting or requesting changes.",
      path: ["remarks"],
    }
  );

export const erpSyncGradesSchema = z.object({
  batch_year: z.number().int().min(2000).max(2100).optional(),
  department: z.string().max(100).optional(),
  export_format: z.enum(["json", "csv"]).default("json"),
});

export const createPlacementNoticeSchema = z.object({
  industry_id: z.string().regex(UUID_REGEX, "Invalid industry_id UUID").optional().nullable(),
  company_name: z.string().min(1, "Company name is required").max(200),
  opportunity_type: z
    .enum(["internship", "full_time", "internship_ppo", "campus_recruitment", "other"])
    .default("campus_recruitment"),
  title: z.string().max(250).optional().nullable(),
  description: z.string().max(10000).optional().nullable(),
  eligibility: z.string().max(3000).optional().nullable(),
  recruitment_process: z.string().max(4000).optional().nullable(),
  additional_notes: z.string().max(4000).optional().nullable(),
  application_link: z.string().max(1000).optional().nullable(),
  application_deadline: z.string().optional().nullable(),
  recruitment_date: z.string().optional().nullable(),
  is_all_branches: z.boolean().default(false),
  target_branches: z.array(z.string().min(1).max(80)).default([]),
  status: z.enum(["open", "upcoming", "closed"]).default("open"),
  notify_students: z.boolean().default(true),
});

export const updatePlacementNoticeSchema = createPlacementNoticeSchema.partial();

export const createTpFaqSchema = z.object({
  category: z.string().min(1).max(100).default("General"),
  question: z.string().min(3).max(500),
  answer: z.string().min(2).max(5000),
  keywords: z.array(z.string().max(80)).default([]),
  target_branches: z.array(z.string().max(80)).default([]),
  is_all_branches: z.boolean().default(true),
  is_active: z.boolean().default(true),
});

export const updateTpFaqSchema = createTpFaqSchema.partial();

export const createStudentQuerySchema = z.object({
  notice_id: z.string().regex(UUID_REGEX, "Invalid notice_id UUID").optional().nullable(),
  company_name: z.string().max(200).optional().nullable(),
  category: z.string().min(1).max(100).default("General"),
  question: z.string().min(3, "Please enter your question").max(3000),
});

export const createQueryReplySchema = z.object({
  message: z.string().min(1, "Reply cannot be empty").max(4000),
});

export const updateQueryStatusSchema = z.object({
  status: z.enum(["open", "answered", "closed"]),
});

export const createNocRequestSchema = z.object({
  internship_id: z.string().regex(UUID_REGEX, "Invalid internship_id UUID").optional().nullable(),
  notice_id: z.string().regex(UUID_REGEX, "Invalid notice_id UUID").optional().nullable(),
  company_name: z.string().min(1, "Company name is required").max(200),
  opportunity_title: z.string().max(250).optional().nullable(),
  student_remarks: z.string().max(2000).optional().nullable(),
  document_name: z.string().max(300).optional().nullable(),
  document_path: z.string().max(500).optional().nullable(),
});

export const reviewNocRequestSchema = z.object({
  status: z.enum(["approved", "rejected"]),
  tp_remarks: z.string().max(2000).optional().nullable(),
  rejection_reason: z.string().max(2000).optional().nullable(),
});
