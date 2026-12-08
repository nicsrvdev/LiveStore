#!/usr/bin/env python3
"""Summarize GitHub Actions usage for this repository.

Read-only.  The token, when supplied, is read from GITHUB_TOKEN and is never
printed.  Public-repository run/job metadata also works unauthenticated,
subject to GitHub's lower anonymous rate limit.
"""

from __future__ import annotations

import argparse
import collections
import datetime as dt
import json
import os
import statistics
import sys
import urllib.error
import urllib.request


def parse_time(value: str | None) -> dt.datetime | None:
    if not value:
        return None
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))


def minutes(start: dt.datetime | None, end: dt.datetime | None) -> float | None:
    if not start or not end:
        return None
    return max(0.0, (end - start).total_seconds() / 60.0)


class GitHub:
    def __init__(self, repo: str, token: str | None) -> None:
        self.repo = repo
        self.token = token

    def get(self, path: str) -> dict:
        request = urllib.request.Request(
            f"https://api.github.com/repos/{self.repo}{path}",
            headers={
                "Accept": "application/vnd.github+json",
                "User-Agent": "LiveStore-actions-stats",
                **({"Authorization": f"Bearer {self.token}"} if self.token else {}),
            },
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)

    def paged(self, path: str, key: str, limit: int) -> list[dict]:
        items: list[dict] = []
        page = 1
        separator = "&" if "?" in path else "?"
        while len(items) < limit:
            data = self.get(f"{path}{separator}per_page=100&page={page}")
            batch = data.get(key, [])
            if not batch:
                break
            items.extend(batch)
            if len(batch) < 100:
                break
            page += 1
        return items[:limit]


def percentile(values: list[float], fraction: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]


def fmt(value: float | None, suffix: str = " min") -> str:
    return "n/a" if value is None else f"{value:.1f}{suffix}"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", default="nicsrvdev/LiveStore")
    parser.add_argument("--limit", type=int, default=200)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    github = GitHub(args.repo, os.environ.get("GITHUB_TOKEN") or os.environ.get("GHPAT"))
    try:
        runs = github.paged("/actions/runs", "workflow_runs", args.limit)
        jobs: list[dict] = []
        artifacts: list[dict] = []
        for run in runs:
            if run.get("status") == "completed":
                jobs.extend(github.paged(f"/actions/runs/{run['id']}/jobs", "jobs", 100))
        artifacts = github.paged("/actions/artifacts", "artifacts", 200)
    except urllib.error.HTTPError as exc:
        print(f"error: GitHub API returned HTTP {exc.code}", file=sys.stderr)
        return 1

    completed = [run for run in runs if run.get("status") == "completed"]
    conclusions = collections.Counter(run.get("conclusion") or "unknown" for run in completed)
    mac_jobs = [job for job in jobs if any("macos" in label for label in job.get("labels", []))]
    linux_jobs = [job for job in jobs if any("ubuntu" in label for label in job.get("labels", []))]
    mac_durations = [value for job in mac_jobs
                     if (value := minutes(parse_time(job.get("started_at")),
                                          parse_time(job.get("completed_at")))) is not None]
    queue_times = []
    run_by_id = {run["id"]: run for run in runs}
    for job in mac_jobs:
        run = run_by_id.get(job.get("run_id"))
        if run:
            value = minutes(parse_time(run.get("created_at")), parse_time(job.get("started_at")))
            if value is not None:
                queue_times.append(value)
    failed_steps = collections.Counter()
    for job in jobs:
        for step in job.get("steps", []):
            if step.get("conclusion") == "failure":
                failed_steps[f"{job.get('name')} / {step.get('name')}"] += 1
    commits = collections.Counter(run.get("head_sha") for run in runs)
    duplicate_runs = sum(count - 1 for count in commits.values() if count > 1)
    live_artifacts = [artifact for artifact in artifacts if not artifact.get("expired")]

    result = {
        "repo": args.repo,
        "runs_sampled": len(runs),
        "completed_runs": len(completed),
        "conclusions": dict(conclusions),
        "success_rate_completed": (
            conclusions.get("success", 0) / len(completed) if completed else None),
        "macos_jobs": len(mac_jobs),
        "linux_jobs": len(linux_jobs),
        "macos_minutes_total": sum(mac_durations),
        "macos_minutes_median": statistics.median(mac_durations) if mac_durations else None,
        "macos_minutes_p90": percentile(mac_durations, 0.9),
        "macos_minutes_max": max(mac_durations) if mac_durations else None,
        "queue_minutes_median": statistics.median(queue_times) if queue_times else None,
        "queue_minutes_p90": percentile(queue_times, 0.9),
        "queue_minutes_max": max(queue_times) if queue_times else None,
        "duplicate_commit_runs": duplicate_runs,
        "failed_steps": dict(failed_steps.most_common()),
        "live_artifacts": len(live_artifacts),
        "live_artifact_bytes": sum(a.get("size_in_bytes", 0) for a in live_artifacts),
    }

    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0

    rate = result["success_rate_completed"]
    print(f"# GitHub Actions usage: {args.repo}")
    print()
    print(f"- Runs sampled: {len(runs)} ({len(completed)} completed)")
    print(f"- Conclusions: {dict(conclusions)}")
    print(f"- Success rate (completed runs): {'n/a' if rate is None else f'{rate:.1%}'}")
    print(f"- macOS jobs: {len(mac_jobs)}; Linux jobs: {len(linux_jobs)}")
    print(f"- macOS time: total {fmt(result['macos_minutes_total'])}, "
          f"median {fmt(result['macos_minutes_median'])}, "
          f"p90 {fmt(result['macos_minutes_p90'])}, max {fmt(result['macos_minutes_max'])}")
    print(f"- macOS queue wait: median {fmt(result['queue_minutes_median'])}, "
          f"p90 {fmt(result['queue_minutes_p90'])}, max {fmt(result['queue_minutes_max'])}")
    print(f"- Extra runs for already-seen commits: {duplicate_runs}")
    print(f"- Live artifacts: {len(live_artifacts)} "
          f"({result['live_artifact_bytes'] / 1024 / 1024:.1f} MiB)")
    print("- Failed steps:")
    if failed_steps:
        for step, count in failed_steps.most_common():
            print(f"  - {step}: {count}")
    else:
        print("  - none in sample")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
