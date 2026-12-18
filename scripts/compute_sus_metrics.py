"""Compute System Usability Scale (SUS) metrics per Brooke (1996).

Usage:
  python scripts/compute_sus_metrics.py docs/ieee/sus_responses_template.csv
  python scripts/compute_sus_metrics.py --self-test
"""

from __future__ import annotations

import csv
import math
import statistics
import sys
from pathlib import Path
from typing import Dict, List


def score_sus_row(q: List[int]) -> float:
    """Compute a single participant's SUS score (0-100) from Q1..Q10 (1-5 Likert)."""
    if len(q) != 10:
        raise ValueError(f"Expected 10 responses, got {len(q)}")
    total = 0
    for idx, val in enumerate(q, start=1):
        if val < 1 or val > 5:
            raise ValueError(f"Q{idx} response {val} out of Likert range [1, 5]")
        total += (val - 1) if idx % 2 == 1 else (5 - val)
    return total * 2.5


def analyze_csv(csv_path: Path) -> Dict[str, object]:
    scores_by_role: Dict[str, List[float]] = {}
    all_scores: List[float] = []

    with csv_path.open("r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        for row in reader:
            pid = (row.get("participant_id") or "").strip()
            if not pid or pid.startswith("#"):
                continue
            role = (row.get("role") or "unknown").strip()
            answers = [int(row[f"q{i}"]) for i in range(1, 11)]
            score = score_sus_row(answers)
            all_scores.append(score)
            scores_by_role.setdefault(role, []).append(score)

    if not all_scores:
        return {"n": 0, "mean": None, "sd": None, "by_role": {}}

    n = len(all_scores)
    mean_val = statistics.mean(all_scores)
    sd_val = statistics.stdev(all_scores) if n > 1 else 0.0
    ci95 = 1.96 * (sd_val / math.sqrt(n)) if n > 1 else 0.0

    role_summary = {
        role: {
            "n": len(vals),
            "mean": round(statistics.mean(vals), 2),
            "min": round(min(vals), 2),
            "max": round(max(vals), 2),
        }
        for role, vals in sorted(scores_by_role.items())
    }
    return {
        "n": n,
        "mean": round(mean_val, 2),
        "sd": round(sd_val, 2),
        "ci95": round(ci95, 2),
        "min": round(min(all_scores), 2),
        "max": round(max(all_scores), 2),
        "by_role": role_summary,
    }


def self_test() -> None:
    assert score_sus_row([5, 1, 5, 1, 5, 1, 5, 1, 5, 1]) == 100.0
    assert score_sus_row([1, 5, 1, 5, 1, 5, 1, 5, 1, 5]) == 0.0
    assert score_sus_row([3, 3, 3, 3, 3, 3, 3, 3, 3, 3]) == 50.0
    # Standard mixed textbook check: odd=4 (+3), even=2 (+3) => 30 * 2.5 = 75.0
    assert score_sus_row([4, 2, 4, 2, 4, 2, 4, 2, 4, 2]) == 75.0
    print("SUS calculator self-test passed (4/4 assertions).")


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] == "--self-test":
        self_test()
    elif len(sys.argv) == 2:
        summary = analyze_csv(Path(sys.argv[1]))
        print(summary)
    else:
        print(__doc__.strip())
        sys.exit(2)
