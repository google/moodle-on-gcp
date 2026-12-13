#!/usr/bin/env python3
# Copyright 2026 Google LLC
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
"""Aggregate k6 --summary-export JSON files across Cloud Run Job tasks."""
import glob
import json
import os
import sys


def load_summaries(directory):
    files = sorted(glob.glob(os.path.join(directory, "task-*.json")))
    if not files:
        raise SystemExit(f"No task-*.json files found in {directory}")
    return [json.load(open(f, encoding="utf-8")) for f in files]


def sum_counter(summaries, metric):
    total = 0.0
    for s in summaries:
        m = s.get("metrics", {}).get(metric, {})
        total += float(m.get("count", m.get("value", 0.0)))
    return total


def sum_rate(summaries, metric):
    passes = 0.0
    fails = 0.0
    for s in summaries:
        m = s.get("metrics", {}).get(metric, {})
        passes += float(m.get("passes", 0.0))
        fails += float(m.get("fails", 0.0))
    total = passes + fails
    if total == 0:
        vals = [
            float(s.get("metrics", {}).get(metric, {}).get("value", 0.0))
            for s in summaries
        ]
        return sum(vals) / len(vals) if vals else 0.0
    return passes / total


def agg_trend(summaries, metric):
    avgs, meds, p90s, p95s, p99s, maxs = [], [], [], [], [], []
    for s in summaries:
        m = s.get("metrics", {}).get(metric)
        if not m:
            continue
        if "avg" in m:
            avgs.append(float(m["avg"]))
        if "med" in m:
            meds.append(float(m["med"]))
        if "p(90)" in m:
            p90s.append(float(m["p(90)"]))
        if "p(95)" in m:
            p95s.append(float(m["p(95)"]))
        if "p(99)" in m:
            p99s.append(float(m["p(99)"]))
        if "max" in m:
            maxs.append(float(m["max"]))
    if not avgs:
        return None
    return {
        "avg_ms": round(sum(avgs) / len(avgs), 1),
        "p50_ms": round(sum(meds) / len(meds), 1) if meds else 0.0,
        "p90_ms": round(sum(p90s) / len(p90s), 1) if p90s else 0.0,
        "p95_ms_mean": round(sum(p95s) / len(p95s), 1) if p95s else 0.0,
        "p95_ms_worst_task": round(max(p95s), 1) if p95s else 0.0,
        "p99_ms_worst_task": round(max(p99s), 1) if p99s else 0.0,
        "max_ms": round(max(maxs), 1) if maxs else 0.0,
    }


def main():
    if len(sys.argv) < 2:
        raise SystemExit("Usage: aggregate_k6.py <results_dir> [output_json]")
    res_dir = sys.argv[1]
    summaries = load_summaries(res_dir)

    http_reqs = sum_counter(summaries, "http_reqs")
    http_rps = sum(
        float(s.get("metrics", {}).get("http_reqs", {}).get("rate", 0.0))
        for s in summaries
    )
    iterations = sum_counter(summaries, "iterations")
    iter_rate = sum(
        float(s.get("metrics", {}).get("iterations", {}).get("rate", 0.0))
        for s in summaries
    )
    vus_max = sum(
        int(
            s.get("metrics", {})
            .get("vus_max", {})
            .get("max", s.get("metrics", {}).get("vus_max", {}).get("value", 0))
        )
        for s in summaries
    )

    http_err_rate = sum_rate(summaries, "http_req_failed")
    func_err_rate = sum_rate(summaries, "moodle_functional_errors")

    trends = {}
    for tname in [
        "http_req_duration",
        "moodle_login_duration",
        "moodle_dashboard_duration",
        "moodle_course_view_duration",
        "moodle_page_view_duration",
        "moodle_forum_read_duration",
        "moodle_cdn_asset_duration",
        "moodle_poll_vote_duration",
        "moodle_forum_reply_duration",
        "moodle_completion_toggle_duration",
        "moodle_quiz_submit_duration",
    ]:
        agg = agg_trend(summaries, tname)
        if agg:
            trends[tname] = agg

    result = {
        "tasks_reported": len(summaries),
        "total_vus": vus_max,
        "http_reqs": int(http_reqs),
        "http_rps": round(http_rps, 2),
        "iterations": int(iterations),
        "iterations_per_sec": round(iter_rate, 3),
        "http_error_rate_pct": round(http_err_rate * 100.0, 3),
        "functional_error_rate_pct": round(func_err_rate * 100.0, 3),
        "writes": {
            "poll_votes_ok": int(sum_counter(summaries, "moodle_writes_poll_ok")),
            "forum_replies_ok": int(sum_counter(summaries, "moodle_writes_forum_ok")),
            "completions_ok": int(sum_counter(summaries, "moodle_writes_completion_ok")),
            "quiz_attempts_ok": int(sum_counter(summaries, "moodle_writes_quiz_ok")),
        },
        "latencies": trends,
    }

    if len(sys.argv) >= 3:
        with open(sys.argv[2], "w", encoding="utf-8") as fh:
            json.dump(result, fh, indent=2)

    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
