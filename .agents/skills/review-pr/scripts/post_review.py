#!/usr/bin/env python3
"""Check a PR review written as JSON, and post it with --post.

    post_review.py <pr-number> <review.json> [--post]

The JSON is the body of GitHub's "create a review" call: commit_id, event, body
and comments (path, line, body, and optionally side: RIGHT or LEFT). Nothing is
sent unless --post is given and every check passes.
"""
import argparse
import json
import re
import subprocess
import sys

REPO = "crazytan/TaskMenu"
EVENTS = {"COMMENT", "APPROVE", "REQUEST_CHANGES"}


def gh(*args, stdin=None):
    result = subprocess.run(["gh", *args], input=stdin, capture_output=True, text=True)
    if result.returncode:
        sys.exit(f"gh {args[0]} {args[1]} failed: {(result.stderr or result.stdout).strip()}")
    return result.stdout


def commentable_lines(diff):
    """The (path, side, line) triples GitHub accepts comments on."""
    found = set()
    old_path = new_path = None
    old = new = old_left = new_left = 0
    for line in diff.split("\n"):
        if old_left > 0 or new_left > 0:
            if line.startswith("\\"):
                continue
            if not line.startswith("+"):
                found.add((new_path or old_path, "LEFT", old))
                old, old_left = old + 1, old_left - 1
            if not line.startswith("-"):
                found.add((new_path or old_path, "RIGHT", new))
                new, new_left = new + 1, new_left - 1
        elif line.startswith("--- "):
            old_path = line[6:] if line.startswith("--- a/") else None
        elif line.startswith("+++ "):
            new_path = line[6:] if line.startswith("+++ b/") else None
        elif match := re.match(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", line):
            old, new = int(match[1]), int(match[3])
            old_left = int(match[2] or 1)
            new_left = int(match[4] or 1)
    return found


def main():
    parser = argparse.ArgumentParser(description="Check a PR review, and post it with --post.")
    parser.add_argument("number", type=int)
    parser.add_argument("review")
    parser.add_argument("--post", action="store_true")
    args = parser.parse_args()

    with open(args.review, encoding="utf-8") as file:
        review = json.load(file)
    comments = review.get("comments", [])
    pr = json.loads(gh("pr", "view", str(args.number), "--repo", REPO, "--json", "headRefOid,state"))
    allowed = commentable_lines(gh("pr", "diff", str(args.number), "--repo", REPO))

    problems = []
    # Without an event, GitHub would leave a pending review nobody sees.
    if review.get("event") not in EVENTS:
        problems.append(f"event must be one of {', '.join(sorted(EVENTS))}")
    if review.get("commit_id") != pr["headRefOid"]:
        problems.append(f"commit_id is {review.get('commit_id')}, but the PR head is {pr['headRefOid']}")
    if pr["state"] != "OPEN":
        problems.append(f"the PR is {pr['state']}")
    if not comments and not review.get("body"):
        problems.append("the review is empty")
    for comment in comments:
        side = comment.setdefault("side", "RIGHT")
        place = f"{comment.get('path')}:{comment.get('line')} ({side})"
        if (comment.get("path"), side, comment.get("line")) not in allowed:
            problems.append(f"{place} is not in the PR's diff")
        if not str(comment.get("body") or "").strip():
            problems.append(f"{place} has no text")
    if problems:
        sys.exit("Not ready to post:\n" + "\n".join(f"- {problem}" for problem in problems))

    summary = f"PR {args.number} at {pr['headRefOid'][:7]}: {review['event']}, {len(comments)} inline comments"
    if not args.post:
        print(f"Ready. {summary}. Nothing was sent; add --post to send it.")
        return
    posted = json.loads(
        gh("api", f"repos/{REPO}/pulls/{args.number}/reviews", "--method", "POST", "--input", "-",
           stdin=json.dumps(review))
    )
    print(f"Posted. {summary}.\n{posted['html_url']}")


if __name__ == "__main__":
    main()
