/**
 * Compute System Usability Scale (SUS) metrics per Brooke (1996).
 *
 * Usage:
 *   node scripts/compute_sus_metrics.mjs docs/ieee/sus_responses_template.csv
 *   node scripts/compute_sus_metrics.mjs --self-test
 */

import fs from "node:fs";
import assert from "node:assert/strict";

export function scoreSusRow(answers) {
  if (!Array.isArray(answers) || answers.length !== 10) {
    throw new Error(`Expected 10 responses, got ${answers?.length}`);
  }
  let total = 0;
  for (let i = 0; i < 10; i++) {
    const val = Number(answers[i]);
    if (!Number.isInteger(val) || val < 1 || val > 5) {
      throw new Error(`Q${i + 1} response '${answers[i]}' out of Likert range [1, 5]`);
    }
    total += (i + 1) % 2 === 1 ? val - 1 : 5 - val;
  }
  return total * 2.5;
}

export function analyzeCsv(csvPath) {
  const raw = fs.readFileSync(csvPath, "utf8");
  const lines = raw
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter((l) => l.length > 0 && !l.startsWith("#"));
  if (lines.length < 2) {
    return { n: 0, mean: null, sd: null, ci95: null, byRole: {} };
  }

  const headers = lines[0].split(",").map((h) => h.trim());
  const idxOf = (col) => headers.indexOf(col);
  const pidIdx = idxOf("participant_id");
  const roleIdx = idxOf("role");
  const qIdx = Array.from({ length: 10 }, (_, i) => idxOf(`q${i + 1}`));

  const allScores = [];
  const byRole = {};

  for (let i = 1; i < lines.length; i++) {
    const cols = lines[i].split(",").map((c) => c.trim());
    const pid = cols[pidIdx] ?? "";
    if (!pid || pid.startsWith("#")) continue;
    const role = cols[roleIdx] || "unknown";
    const answers = qIdx.map((idx) => Number(cols[idx]));
    const score = scoreSusRow(answers);
    allScores.push(score);
    (byRole[role] ??= []).push(score);
  }

  if (allScores.length === 0) {
    return { n: 0, mean: null, sd: null, ci95: null, byRole: {} };
  }

  const n = allScores.length;
  const mean = allScores.reduce((a, b) => a + b, 0) / n;
  const variance =
    n > 1
      ? allScores.reduce((acc, s) => acc + (s - mean) ** 2, 0) / (n - 1)
      : 0;
  const sd = Math.sqrt(variance);
  const ci95 = n > 1 ? 1.96 * (sd / Math.sqrt(n)) : 0;

  const roleSummary = {};
  for (const [role, vals] of Object.entries(byRole).sort()) {
    const rMean = vals.reduce((a, b) => a + b, 0) / vals.length;
    roleSummary[role] = {
      n: vals.length,
      mean: Number(rMean.toFixed(2)),
      min: Number(Math.min(...vals).toFixed(2)),
      max: Number(Math.max(...vals).toFixed(2)),
    };
  }

  return {
    n,
    mean: Number(mean.toFixed(2)),
    sd: Number(sd.toFixed(2)),
    ci95: Number(ci95.toFixed(2)),
    min: Number(Math.min(...allScores).toFixed(2)),
    max: Number(Math.max(...allScores).toFixed(2)),
    byRole: roleSummary,
  };
}

function selfTest() {
  assert.equal(scoreSusRow([5, 1, 5, 1, 5, 1, 5, 1, 5, 1]), 100.0);
  assert.equal(scoreSusRow([1, 5, 1, 5, 1, 5, 1, 5, 1, 5]), 0.0);
  assert.equal(scoreSusRow([3, 3, 3, 3, 3, 3, 3, 3, 3, 3]), 50.0);
  assert.equal(scoreSusRow([4, 2, 4, 2, 4, 2, 4, 2, 4, 2]), 75.0);
  console.log("SUS calculator self-test passed (4/4 assertions).");
}

const arg = process.argv[2];
if (arg === "--self-test") {
  selfTest();
} else if (arg) {
  console.log(JSON.stringify(analyzeCsv(arg), null, 2));
} else {
  console.log("Usage: node scripts/compute_sus_metrics.mjs [--self-test | <csv_path>]");
  process.exit(2);
}
