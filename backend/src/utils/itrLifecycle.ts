export const ITR_STATUSES = [
  "draft",
  "submitted",
  "under_review",
  "changes_requested",
  "approved",
  "rejected",
  "verified",
] as const;

export type ItrStatus = (typeof ITR_STATUSES)[number];

export const SUBMITTABLE_ITR_STATUSES: readonly ItrStatus[] = [
  "draft",
  "changes_requested",
  "rejected",
];

export const FINALIZED_ITR_STATUSES: readonly ItrStatus[] = [
  "approved",
  "verified",
];

const ALLOWED_TRANSITIONS: Record<ItrStatus, readonly ItrStatus[]> = {
  draft: ["draft", "submitted"],
  submitted: [
    "submitted",
    "under_review",
    "changes_requested",
    "approved",
    "rejected",
  ],
  under_review: [
    "under_review",
    "changes_requested",
    "approved",
    "rejected",
  ],
  changes_requested: [
    "changes_requested",
    "submitted",
    "under_review",
    "approved",
    "rejected",
  ],
  rejected: [
    "rejected",
    "submitted",
    "under_review",
    "changes_requested",
    "approved",
  ],
  approved: ["approved", "verified"],
  verified: ["verified"],
};

export interface LifecycleCheckResult {
  allowed: boolean;
  reason?: string;
}

export function normalizeItrStatus(status: string): string {
  return status.trim().toLowerCase();
}

export function canSubmitItrStatus(currentStatus: string): LifecycleCheckResult {
  const normalized = normalizeItrStatus(currentStatus);

  if (normalized === "submitted" || normalized === "under_review") {
    return {
      allowed: false,
      reason:
        "Duplicate submission blocked: this ITR has already been submitted and is awaiting review.",
    };
  }

  if ((FINALIZED_ITR_STATUSES as readonly string[]).includes(normalized)) {
    return {
      allowed: false,
      reason:
        "Finalized ITR protection: approved or verified ITR submissions cannot be modified or resubmitted.",
    };
  }

  if (!(SUBMITTABLE_ITR_STATUSES as readonly string[]).includes(normalized)) {
    return {
      allowed: false,
      reason: `ITR cannot be submitted from current status '${currentStatus}'.`,
    };
  }

  return { allowed: true };
}

export function canTransitionItrStatus(
  currentStatus: string,
  targetStatus: string
): LifecycleCheckResult {
  const current = normalizeItrStatus(currentStatus) as ItrStatus;
  const target = normalizeItrStatus(targetStatus) as ItrStatus;

  if (!(ITR_STATUSES as readonly string[]).includes(current)) {
    return {
      allowed: false,
      reason: `Unrecognized current ITR status '${currentStatus}'.`,
    };
  }

  if (!(ITR_STATUSES as readonly string[]).includes(target)) {
    return {
      allowed: false,
      reason: `Invalid target ITR status '${targetStatus}'.`,
    };
  }

  if (
    (FINALIZED_ITR_STATUSES as readonly string[]).includes(current) &&
    !(FINALIZED_ITR_STATUSES as readonly string[]).includes(target)
  ) {
    return {
      allowed: false,
      reason: `Approved or verified ITR submissions are finalized and cannot transition back to '${targetStatus}'.`,
    };
  }

  const allowed = ALLOWED_TRANSITIONS[current] || [];
  if (!allowed.includes(target)) {
    return {
      allowed: false,
      reason: `Invalid ITR status transition from '${currentStatus}' to '${targetStatus}'.`,
    };
  }

  return { allowed: true };
}

function hasUnsafePathTraversal(pathValue: string): boolean {
  return pathValue.includes("..") || pathValue.includes("\0");
}

function stripQuery(pathValue: string): string {
  return pathValue.split("?")[0].trim().toLowerCase();
}

export interface DeliverableValidationInput {
  projectZipPath?: string | null;
  presentationPath?: string | null;
  certificateUrl?: string | null;
  requireDocuments?: boolean;
}

export function validateItrDeliverables(
  input: DeliverableValidationInput
): LifecycleCheckResult {
  const zip = input.projectZipPath?.trim() || "";
  const ppt = input.presentationPath?.trim() || "";
  const cert = input.certificateUrl?.trim() || "";
  const requireDocs = input.requireDocuments ?? true;

  if (!zip) {
    if (requireDocs) {
      return {
        allowed: false,
        reason: "Project archive (.zip) file reference is required for ITR submission.",
      };
    }
  } else {
    if (hasUnsafePathTraversal(zip)) {
      return { allowed: false, reason: "Invalid project archive file path." };
    }
    if (!stripQuery(zip).endsWith(".zip")) {
      return { allowed: false, reason: "Project file must be a .zip archive." };
    }
  }

  if (!ppt) {
    if (requireDocs) {
      return {
        allowed: false,
        reason: "Project presentation (.ppt or .pptx) file reference is required for ITR submission.",
      };
    }
  } else {
    if (hasUnsafePathTraversal(ppt)) {
      return { allowed: false, reason: "Invalid presentation file path." };
    }
    const cleanPpt = stripQuery(ppt);
    if (!cleanPpt.endsWith(".ppt") && !cleanPpt.endsWith(".pptx")) {
      return {
        allowed: false,
        reason: "Presentation must be a .ppt or .pptx file.",
      };
    }
  }

  if (cert) {
    if (hasUnsafePathTraversal(cert)) {
      return { allowed: false, reason: "Invalid certificate file path." };
    }
    const cleanCert = stripQuery(cert);
    const validCert = [".pdf", ".png", ".jpg", ".jpeg"].some((ext) =>
      cleanCert.endsWith(ext)
    );
    if (!validCert) {
      return {
        allowed: false,
        reason: "Certificate must be a PDF or image file (.pdf, .png, .jpg, .jpeg).",
      };
    }
  }

  return { allowed: true };
}

export function isStudentItrOwner(params: {
  studentIds: string[];
  itrStudentId: string;
  internshipStudentId?: string | null;
}): boolean {
  const { studentIds, itrStudentId, internshipStudentId } = params;
  if (studentIds.length === 0) return false;
  if (!studentIds.includes(itrStudentId)) return false;
  if (internshipStudentId && !studentIds.includes(internshipStudentId)) {
    return false;
  }
  return true;
}
