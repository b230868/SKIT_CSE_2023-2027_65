import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  canSubmitItrStatus,
  canTransitionItrStatus,
  isStudentItrOwner,
  validateItrDeliverables,
} from "../src/utils/itrLifecycle";

describe("ITR Lifecycle State Machine", () => {
  it("allows submission from draft, changes_requested, and rejected only", () => {
    assert.equal(canSubmitItrStatus("draft").allowed, true);
    assert.equal(canSubmitItrStatus("changes_requested").allowed, true);
    assert.equal(canSubmitItrStatus("rejected").allowed, true);

    const submitted = canSubmitItrStatus("submitted");
    assert.equal(submitted.allowed, false);
    assert.match(submitted.reason ?? "", /Duplicate submission blocked/i);

    const approved = canSubmitItrStatus("approved");
    assert.equal(approved.allowed, false);
    assert.match(approved.reason ?? "", /Finalized ITR protection/i);

    const verified = canSubmitItrStatus("verified");
    assert.equal(verified.allowed, false);
  });

  it("blocks invalid backward transitions once finalized", () => {
    assert.equal(canTransitionItrStatus("submitted", "approved").allowed, true);
    assert.equal(canTransitionItrStatus("approved", "verified").allowed, true);
    assert.equal(canTransitionItrStatus("approved", "rejected").allowed, false);
    assert.equal(canTransitionItrStatus("verified", "draft").allowed, false);
    assert.equal(canTransitionItrStatus("draft", "approved").allowed, false);
  });

  it("rejects unsafe path traversal and missing deliverables", () => {
    const missingZip = validateItrDeliverables({
      projectZipPath: null,
      presentationPath: "itr-1/presentation/deck.pptx",
      certificateUrl: "itr-1/certificate/cert.pdf",
    });
    assert.equal(missingZip.allowed, false);

    const traversal = validateItrDeliverables({
      projectZipPath: "../../etc/passwd.zip",
      presentationPath: "itr-1/presentation/deck.pptx",
      certificateUrl: "itr-1/certificate/cert.pdf",
    });
    assert.equal(traversal.allowed, false);

    const valid = validateItrDeliverables({
      projectZipPath: "itr-1/project/app.zip",
      presentationPath: "itr-1/presentation/deck.pptx",
      certificateUrl: "itr-1/certificate/cert.pdf",
    });
    assert.equal(valid.allowed, true);
  });

  it("verifies dual-ID student ownership (students.id and auth.users.id)", () => {
    assert.equal(
      isStudentItrOwner({
        studentIds: ["student-uuid-1", "auth-uuid-1"],
        itrStudentId: "auth-uuid-1",
        internshipStudentId: "student-uuid-1",
      }),
      true
    );

    assert.equal(
      isStudentItrOwner({
        studentIds: ["student-uuid-1"],
        itrStudentId: "other-student",
        internshipStudentId: "student-uuid-1",
      }),
      false
    );
  });
});
