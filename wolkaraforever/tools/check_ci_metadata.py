#!/usr/bin/env python3
"""Check repository files, PR QA summaries, and proposed source releases."""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def pr_problems(body, sha):
    section = re.search(r"(?ms)^## Verification\s*\n(.*?)(?=^## |\Z)", body)
    if not section:
        return ["missing ## Verification section"]
    fields = dict(re.findall(
        r"(?m)^\s*(Source SHA|Devices/modes|Checks/results|Risks):[ \t]*(\S[^\n]*)",
        section.group(1),
    ))
    problems = []
    if fields.get("Source SHA") != sha:
        problems.append("Source SHA must match the current PR head")
    for field in ("Devices/modes", "Checks/results", "Risks"):
        value = fields.get(field, "").strip()
        if not value or value in {"...", "TBD"} or value.startswith("<"):
            problems.append(f"missing {field}")
    return problems


def file_problems():
    paths = git("ls-files", "-z").split("\0")
    problems = []
    forbidden = re.compile(
        r"(?i)(?:^|/)(?:local\.env|[^/]+\.(?:ipa|p12|mobileprovision|log))$"
        r"|(?:^|/)[^/]+\.xcresult/"
    )
    secrets = re.compile(
        rb"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"
        rb"|\bgh[pousr]_[A-Za-z0-9]{36,}\b"
        rb"|\bgithub_pat_[A-Za-z0-9_]{60,}\b"
    )
    for path in filter(None, paths):
        if forbidden.search(path) or path.startswith(("build/", "logs/")):
            problems.append(f"forbidden tracked file: {path}")
            continue
        # The immutable vendor tree is verified by the layer gate.
        if path.startswith("platform/") or Path(path).is_symlink():
            continue
        data = Path(path).read_bytes()
        if secrets.search(data):
            problems.append(f"possible credential in tracked file: {path}")
    return problems


def release_problems(version, title, notes, subjects):
    problems = []
    if not re.fullmatch(r"v\d+\.\d+\.\d+", version):
        problems.append("version must be vMAJOR.MINOR.PATCH")
    if not title.startswith(version + " - ") or not title[len(version) + 3:].strip():
        problems.append("title must include the version and a descriptive name")
    for heading in ("PR's", "Contributors"):
        if not re.search(rf"(?m)^## {re.escape(heading)}\s*$", notes):
            problems.append(f"missing {heading} section")
    if not re.search(r"(?m)^## (New Features|Fixes)\s*$", notes):
        problems.append("missing New Features or Fixes section")
    if not re.search(r"(?m)^@[A-Za-z0-9-]+", notes):
        problems.append("missing contributor credit")
    prs = set()
    for subject in subjects:
        match = re.search(r"\(#(\d+)\)\s*$|^Merge pull request #(\d+)\b", subject)
        if match:
            prs.add(next(group for group in match.groups() if group))
    for number in sorted(prs, key=int):
        if f"https://github.com/jklock/wolkaraforever/pull/{number})" not in notes:
            problems.append(f"missing PR link for #{number}")
    return problems


def check_release(args):
    problems = []
    if git("status", "--porcelain"):
        problems.append("release checkout must be clean")
    if git("rev-parse", "HEAD") != git("rev-parse", "origin/main"):
        problems.append("HEAD must match the fetched origin/main")
    if not re.fullmatch(r"v\d+\.\d+\.\d+", args.version):
        return problems + ["version must be vMAJOR.MINOR.PATCH"]
    if git("tag", "--list", args.version) or git("ls-remote", "--tags", "origin", f"refs/tags/{args.version}"):
        problems.append("version tag already exists")
    subprocess.run(["git", "merge-base", "--is-ancestor", args.previous, "HEAD"], check=True)
    if not git("diff", "--name-only", args.previous, "HEAD", "--", "CHANGELOG.md"):
        problems.append("CHANGELOG.md has no changes since the previous release")
    subjects = git("log", "--format=%s", f"{args.previous}..HEAD").splitlines()
    notes = Path(args.notes).read_text(encoding="utf-8")
    return problems + release_problems(args.version, args.title, notes, subjects)


def version_parts(tag):
    match = re.fullmatch(r"v(\d+)\.(\d+)(?:\.(\d+))?", tag)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def check_published(event):
    release = event["release"]
    tag = release["tag_name"]
    if not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
        return ["release tag must be vMAJOR.MINOR.PATCH"]
    target = git("rev-parse", f"refs/tags/{tag}^{{commit}}")
    subprocess.run(["git", "merge-base", "--is-ancestor", target, "origin/main"], check=True)
    problems = []
    if release.get("assets"):
        problems.append("source releases must not contain uploaded assets")
    earlier = [
        candidate for candidate in git("tag", "--merged", target).splitlines()
        if version_parts(candidate) and version_parts(candidate) < version_parts(tag)
    ]
    if not earlier:
        return problems + ["no previous reachable version tag"]
    previous = max(earlier, key=version_parts)
    if not git("diff", "--name-only", previous, target, "--", "CHANGELOG.md"):
        problems.append("CHANGELOG.md has no changes since the previous release")
    subjects = git("log", "--format=%s", f"{previous}..{target}").splitlines()
    return problems + release_problems(tag, release.get("name") or "", release.get("body") or "", subjects)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("files")
    pr = commands.add_parser("pr")
    pr.add_argument("event")
    pr.add_argument("sha")
    published = commands.add_parser("published")
    published.add_argument("event")
    release = commands.add_parser("release")
    release.add_argument("--version", required=True)
    release.add_argument("--previous", required=True)
    release.add_argument("--title", required=True)
    release.add_argument("--notes", required=True)
    args = parser.parse_args()
    try:
        if args.command == "files":
            problems = file_problems()
        elif args.command == "pr":
            body = json.loads(Path(args.event).read_text(encoding="utf-8"))["pull_request"].get("body") or ""
            problems = pr_problems(body, args.sha)
        elif args.command == "published":
            problems = check_published(json.loads(Path(args.event).read_text(encoding="utf-8")))
        else:
            problems = check_release(args)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f"check_ci_metadata: cannot verify: {error}", file=sys.stderr)
        return 1
    for problem in problems:
        print(f"FAIL: {problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"check_ci_metadata {args.command}: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
