import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  isValidUuid,
  parsePagination,
  createInternshipSchema,
  createProgressUpdateSchema,
  reviewItrSchema,
  submitItrSchema,
} from "../src/utils/validators";

describe("Backend Request Validators", () => {
  it("validates UUIDs and clamps pagination bounds", () => {
    assert.equal(isValidUuid("9edc06f3-c55a-4bb3-b77e-25ce102331d7"), true);
    assert.equal(isValidUuid("not-a-uuid"), false);

    assert.deepEqual(parsePagination({ page: "0", limit: "500" }), {
      page: 1,
      limit: 100,
      skip: 0,
    });
    assert.deepEqual(parsePagination({ page: "3", limit: "10" }), {
      page: 3,
      limit: 10,
      skip: 20,
    });
  });

  it("enforces GPS coordinates and progress percentage ranges", () => {
    const valid = createProgressUpdateSchema.safeParse({
      progress_percentage: 65,
      update_text: "Implemented REST validation and tests",
      latitude: 26.8228,
      longitude: 75.8654,
      accuracy_m: 15,
      client_ref: "661cbb0f-d610-42d5-ac67-19b2fe6d3aa6",
    });
    assert.equal(valid.success, true);

    const outOfRange = createProgressUpdateSchema.safeParse({
      progress_percentage: 140,
      update_text: "Invalid percent",
      latitude: 120,
    });
    assert.equal(outOfRange.success, false);
  });

  it("enforces minimum work description on ITR submission and remarks on rejection", () => {
    const shortItr = submitItrSchema.safeParse({ content: "too short" });
    assert.equal(shortItr.success, false);

    const validItr = submitItrSchema.safeParse({
      workDone: "Designed offline-first geo sync module and verified tests.",
    });
    assert.equal(validItr.success, true);

    const rejectWithoutRemarks = reviewItrSchema.safeParse({
      status: "rejected",
      remarks: "",
    });
    assert.equal(rejectWithoutRemarks.success, false);

    const rejectWithRemarks = reviewItrSchema.safeParse({
      status: "changes_requested",
      remarks: "Attach signed mentor attendance log.",
    });
    assert.equal(rejectWithRemarks.success, true);

    const badInternship = createInternshipSchema.safeParse({
      industry_id: "invalid",
      start_date: "not-a-date",
      end_date: "2026-08-01",
      internship_title: "A",
    });
    assert.equal(badInternship.success, false);
  });
});
