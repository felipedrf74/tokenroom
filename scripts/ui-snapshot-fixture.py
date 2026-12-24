#!/usr/bin/env python3
import json
import re
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
folder = Path(sys.argv[1])
folder.mkdir(parents=True, exist_ok=True)
now = time.time()
hour, day = 3600, 86_400


def item(feed, source, title, age, excerpt, kind="officialAnnouncement"):
    date = now - age
    return {
        "id": f"{feed}-{int(age)}", "title": title, "source": source, "sourceID": feed,
        "link": f"https://example.com/{feed}/{int(age)}", "published": date, "firstSeenAt": date,
        "publisherPublishedAt": date, "excerpt": excerpt, "excerptIsPlainText": True, "kind": kind,
    }


items = {
    "claude-code": [
        item("claude-code", "Claude Code", "Sample release: background agents and a calmer status line", 3 * hour,
             "Placeholder notes for layout review. Long-running agents keep working while you move on, and the status line now shows one thing at a time."),
        item("claude-code", "Claude Code", "Sample release: faster resume for large sessions", 2 * day,
             "Placeholder notes for layout review. Reopening a long session takes a fraction of the time it did."),
    ],
    "openai-news": [
        item("openai-news", "OpenAI", "Sample announcement: longer context for coding plans", 9 * hour,
             "Placeholder announcement for layout review. Plans read more of a repository before they answer."),
    ],
    "codex-releases": [
        item("codex-releases", "Codex", "Sample release 2.14: reviews run alongside your edits", 20 * hour,
             "Placeholder notes for layout review. A review now keeps pace with the change it is reading."),
    ],
    "gemini": [
        item("gemini", "Google Gemini", "Sample post: what changed in this month's Gemini update", 30 * hour,
             "Placeholder post for layout review, with enough words to wrap across two lines in a list."),
    ],
    "cursor": [
        item("cursor", "Cursor", "Sample changelog: tab completions learn your repository", 2 * day,
             "Placeholder changelog for layout review."),
    ],
    "copilot": [
        item("copilot", "GitHub Copilot", "Sample changelog: agent mode in more editors", 3 * day,
             "Placeholder changelog for layout review."),
    ],
    "deepmind": [
        item("deepmind", "Google DeepMind", "Sample research note: planning across long tasks", 4 * day,
             "Placeholder research summary for layout review."),
    ],
}

models = [
    {"id": "anthropic/sample-claude-model", "name": "Anthropic: Sample Claude Model", "vendor": "anthropic", "created": now - 2 * day,
     "contextLength": 1_000_000, "promptPrice": 5.0, "completionPrice": 25.0, "firstSeenAt": now - 2 * day},
    {"id": "openai/sample-gpt-model", "name": "OpenAI: Sample GPT Model", "vendor": "openai", "created": now - 5 * day,
     "contextLength": 400_000, "promptPrice": 2.5, "completionPrice": 10.0, "firstSeenAt": now - 5 * day},
    {"id": "x-ai/sample-grok-model", "name": "xAI: Sample Grok Model", "vendor": "x-ai", "created": now - 8 * day,
     "contextLength": 2_000_000, "promptPrice": 3.0, "completionPrice": 15.0, "firstSeenAt": now - 8 * day},
    {"id": "google/sample-gemini-model", "name": "Google: Sample Gemini Model", "vendor": "google", "created": now - 11 * day,
     "contextLength": 1_000_000, "promptPrice": 1.25, "completionPrice": 5.0, "firstSeenAt": now - 11 * day},
    {"id": "openai/sample-retiring-model", "name": "OpenAI: Sample Retiring Model", "vendor": "openai", "created": now - 400 * day,
     "contextLength": 128_000, "promptPrice": 1.0, "completionPrice": 2.0, "expires": now + 12 * day},
]

catalog = re.findall(r'FeedSource\(id: "([^"]+)"', (ROOT / "Shared/Core/Feeds.swift").read_text())
checks = {feed: {"succeededAt": now - 120} for feed in sorted(set(catalog) | set(items))}
cache = {
    "sourceChecks": checks, "models": models, "modelsFetchedAt": now - 120, "modelState": {"seenIDs": []},
    "items": items, "announcementsFetchedAt": now - 120, "validators": {},
}
(folder / "news.json").write_text(json.dumps(cache))

variants = {
    "failed": dict(cache, unreadable=["openai-news"], sourceChecks=dict(checks, **{"openai-news": {"failedAt": now - 300, "failures": 2}})),
    "quiet": dict(cache, items={}, models=[], sourceChecks={feed: {"succeededAt": now - 120} for feed in catalog}),
    "pending": dict(cache, items={}, models=[], sourceChecks={}, modelsFetchedAt=None, announcementsFetchedAt=None),
    "unreachable": dict(cache, items={}, models=[], modelsFetchedAt=None, announcementsFetchedAt=None,
                        modelsFailedAt=now - 300, modelsFailures=1, unreadable=catalog + ["openrouter-models"],
                        sourceChecks={feed: {"failedAt": now - 300, "failures": 1, "firstFailedAt": now - 300} for feed in catalog}),
}
for name, variant in variants.items():
    (folder / name).mkdir(exist_ok=True)
    (folder / name / "news.json").write_text(json.dumps({key: value for key, value in variant.items() if value is not None}))

skills = [
    ("sample-labs", "repo-map", "Repo map", "Draws a map of an unfamiliar repository before you change it.", 1240, ["development"]),
    ("sample-labs", "release-notes", "Release notes", "Turns a branch's commits into notes people read.", 980, ["development"]),
    ("tinker", "pr-review", "PR review", "Reads a pull request the way a careful teammate would.", 870, ["development"]),
    ("northwind", "pr-review-pro", "PR review pro", "Reads a pull request the way a careful teammate would and flags risky diffs.", 320, ["development"]),
    ("tinker", "test-gaps", "Test gaps", "Finds the behaviour your tests never exercise.", 640, ["development"]),
    ("northwind", "changelog", "Changelog", "Keeps a changelog honest as a branch moves.", 510, ["development"]),
    ("harbor-sec", "secret-scan", "Secret scan", "Checks a repository for leaked tokens, credentials, and unsafe permissions before commit.", 760, ["security"]),
    ("paper-mill", "pdf-brief", "PDF brief", "Turns long PDF reports and spreadsheets into plain markdown notes.", 590, ["knowledge"]),
]
listing = [{"ownerHandle": o, "slug": s, "displayName": n, "summary": d, "categories": cats,
            "updatedAt": int((now - 5 * day) * 1000), "latestVersion": {"version": "1.4.0"},
            "metadata": {"requires": {"bins": ["git"]}} if s == "pr-review" else {},
            "stats": {"installsCurrent": c, "installsAllTime": c * 9, "downloads": c * 14, "installs": c, "stars": c // 7}}
           for o, s, n, d, c, cats in skills]
for name in ["skills", "skills-downloads", "skills-development"]:
    (folder / f"{name}.json").write_text(json.dumps({"items": listing}))

one_story_dir = folder / "one-story"
one_story_dir.mkdir(exist_ok=True)
one_story_cache = {
    "sourceChecks": checks, "models": [], "modelsFetchedAt": now - 120, "modelState": {"seenIDs": []},
    "items": {"claude-code": [items["claude-code"][0]]}, "announcementsFetchedAt": now - 120, "validators": {},
}
(one_story_dir / "news.json").write_text(json.dumps(one_story_cache))

long_dir = folder / "long-titles"
long_dir.mkdir(exist_ok=True)
long_items = {
    "status-openai": [
        item("status-openai", "OpenAI status", "Elevated error rates and slow streaming responses on code completions across multiple regions", 1800,
             "Status: Investigating - Investigating elevated 5xx error rates for API and Codex sessions.", kind="officialStatus"),
    ],
    "status-claude": [
        item("status-claude", "Claude status", "Intermittent timeouts when resuming long agent workspaces", 2400,
             "Status: Investigating - Investigating elevated latency on workspace resume.", kind="officialStatus"),
    ],
    "status-github": [
        item("status-github", "GitHub status", "Degraded performance for Copilot code completion endpoints", 3600,
             "Status: Degraded - Investigating higher latency on completion endpoints.", kind="officialStatus"),
    ],
    "claude-code": [
        item("claude-code", "Claude Code",
             "Sample release: multi-repository background agents with checkpointed rollbacks, deterministic test retries, and a calmer single-line terminal status bar",
             2 * hour,
             "Placeholder notes for long-title layout review. Background agents keep working cleanly across branches without crowding the terminal output."),
    ],
    "codex-releases": [
        item("codex-releases", "Codex", "2.14.3", 5 * hour, "Fixes diff scrolling in wide terminals."),
        item("codex-releases", "Codex", "2.14.2", 8 * hour, "Fixes patch apply errors on renamed files."),
        item("codex-releases", "Codex", "2.14.1", 11 * hour, "Fixes session resume after network changes."),
    ],
    "openai-news": [
        item("openai-news", "OpenAI", "Sample announcement: longer repository context and structured diff reviews for every coding plan", 6 * hour,
             "Placeholder announcement for long-title layout review."),
    ],
}
long_checks = {feed: {"succeededAt": now - 120} for feed in sorted(set(catalog) | set(long_items))}
(long_dir / "news.json").write_text(json.dumps({
    "sourceChecks": long_checks, "models": models[:2], "modelsFetchedAt": now - 120, "modelState": {"seenIDs": []},
    "items": long_items, "announcementsFetchedAt": now - 120, "validators": {},
}))
for name in ["skills", "skills-downloads", "skills-development"]:
    (long_dir / f"{name}.json").write_text(json.dumps({"items": listing}))

offline_saved_dir = folder / "offline-saved"
offline_saved_dir.mkdir(exist_ok=True)
(offline_saved_dir / "news.json").write_text(json.dumps({key: value for key, value in variants["unreachable"].items() if value is not None}))
saved_library = {
    "version": 1,
    "read": [],
    "saved": [
        {
            "id": "claude-code|claude-code-10800",
            "aliases": [],
            "kind": "story",
            "title": "Sample release: background agents and a calmer status line",
            "publisher": "Claude Code",
            "url": "https://example.com/claude-code/10800",
            "summary": "Placeholder notes saved on this device for offline reading.",
            "publishedAt": now - 3 * hour,
            "savedAt": now - 1800,
        },
        {
            "id": "model|anthropic/sample-claude-model",
            "aliases": [],
            "kind": "model",
            "title": "Sample Claude Model",
            "publisher": "Anthropic",
            "url": "https://openrouter.ai/anthropic/sample-claude-model",
            "publishedAt": now - 2 * day,
            "savedAt": now - 3600,
        },
        {
            "id": "skill|tinker/pr-review",
            "aliases": [],
            "kind": "skill",
            "title": "PR review",
            "publisher": "tinker",
            "url": "https://clawhub.ai/tinker/skills/pr-review",
            "summary": "Reads a pull request the way a careful teammate would.",
            "updatedAt": now - 5 * day,
            "savedAt": now - 5400,
            "skill": {
                "owner": "tinker",
                "slug": "pr-review",
                "version": "1.4.0",
                "requirements": ["bins: git"],
                "ranking": "Picks",
                "checkedAt": now - 120,
            },
        },
    ],
}
(offline_saved_dir / "news-library.json").write_text(json.dumps(saved_library))

skills_failed_dir = folder / "skills-failed"
skills_failed_dir.mkdir(exist_ok=True)
(skills_failed_dir / "news.json").write_text(json.dumps(cache))

skills_partial_dir = folder / "skills-partial"
skills_partial_dir.mkdir(exist_ok=True)
(skills_partial_dir / "news.json").write_text(json.dumps(cache))
(skills_partial_dir / "skills-downloads.json").write_text(json.dumps({"items": listing[:4]}))

print(folder / "news.json")
