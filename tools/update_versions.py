#!/usr/bin/env python3
"""Rewrite `versions.json` — the update feed, not an install source.

`kwik doctor`, `kwik version --check` and `kwik update` read this file to answer
"is there something newer?" with **one** GET and no API rate limit
(docs/ci-and-deploy.md §9.7 in Kwik-Dev/kwik5-siteground). It is a notification
feed: the pins a project actually installs come from each repository's own
release, so this file never becomes a fifth channel that can disagree with them.

Two ways to update it, because two of the four channels are private:

    # 1. a release repository dispatches to kwik5-CLI
    #    (event_type: release, client_payload: {channel, tag, protocol?})
    python3 tools/update_versions.py --channel plugin --tag 20261127-1200

    # 2. refresh the channels this token can actually read
    python3 tools/update_versions.py --query

`--query` asks each released repository for its latest release and **skips the
ones the token cannot see**, naming them, instead of writing a null over a
perfectly good value. That is deliberate: the plugin and exporter repositories
are private, so a scheduled run in `kwik5-CLI` cannot read them, and a feed that
silently forgets a channel is worse than one that says it could not look.

Exit status: 0 when the file was written (or already correct), 1 when a channel
argument was invalid. Nothing here needs a network connection for mode 1.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FEED = ROOT / "versions.json"

#: The account the four channels live under. One place, because moving the
#: repositories to another organisation must not be a four-line edit that can be
#: half-done (docs/ci-and-deploy.md §4 in Kwik-Dev/kwik5-siteground).
OWNER = "kwiksher"

#: channel -> repository that publishes it.
REPOS = {
    "cli": f"{OWNER}/kwik5-CLI",
    "template": f"{OWNER}/kwik5-project-template",
    "plugin": f"{OWNER}/kwik5-plugin",
    "exporter": f"{OWNER}/kwik5-exporter",
}

#: The channels a project pins; `min_cli` is a rule, not a channel.
CHANNELS = ("cli", "template", "plugin", "exporter")

#: The oldest CLI that can read this feed's manifest shape.
MIN_CLI = "0.1.0"


def load() -> dict:
    if FEED.exists():
        return json.loads(FEED.read_text(encoding="utf-8"))
    return {}


def save(feed: dict) -> None:
    feed["updated"] = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    ordered = {k: feed.get(k) for k in (*CHANNELS, "min_cli")}
    if feed.get("protocol") is not None:
        ordered["protocol"] = feed["protocol"]
    ordered["updated"] = feed["updated"]
    ordered["note"] = (
        "Notification feed only — see tools/update_versions.py. Pins come from each "
        "repository's own release (docs/ci-and-deploy.md §9.7 in Kwik-Dev/kwik5-siteground)."
    )
    FEED.write_text(json.dumps(ordered, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def latest_tag(repo: str, token: str | None) -> str | None:
    """The repository's latest release tag, or None when it is not readable.

    `gh` is used rather than a hand-rolled request because the runner already has
    it and it reports 404 (private, unreadable) distinctly from a network error —
    the first is expected here, the second should fail the job.
    """
    env = dict(os.environ)
    if token:
        # GH_TOKEN wins over GITHUB_TOKEN inside gh; set it explicitly so a run
        # can pass a token that sees more than the job's default one.
        env["GH_TOKEN"] = token
    proc = subprocess.run(
        ["gh", "api", f"repos/{repo}/releases/latest", "--jq", ".tag_name"],
        capture_output=True, text=True, env=env,
    )
    if proc.returncode == 0:
        return proc.stdout.strip() or None
    if "Not Found" in proc.stderr or "404" in proc.stderr:
        return None
    raise SystemExit(f"{repo}: {proc.stderr.strip() or 'gh failed'}")


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="rewrite versions.json")
    ap.add_argument("--channel", choices=CHANNELS, help="channel to set (from a release dispatch)")
    ap.add_argument("--tag", help="tag for --channel")
    ap.add_argument("--protocol", help="mailbox protocol version (exporter only)")
    ap.add_argument("--query", action="store_true", help="refresh the channels this token can read")
    args = ap.parse_args(argv)

    if not args.query and not (args.channel and args.tag):
        ap.error("give --query, or --channel with --tag")

    feed = load()
    changed = []

    if args.channel and args.tag:
        if feed.get(args.channel) != args.tag:
            feed[args.channel] = args.tag
            changed.append(f"{args.channel}={args.tag}")
        if args.protocol:
            feed["protocol"] = int(args.protocol)

    if args.query:
        token = os.environ.get("VERSIONS_TOKEN") or os.environ.get("GITHUB_TOKEN")
        skipped = []
        for channel in CHANNELS:
            tag = latest_tag(REPOS[channel], token)
            if tag is None:
                skipped.append(channel)
                continue
            if feed.get(channel) != tag:
                feed[channel] = tag
                changed.append(f"{channel}={tag}")
        if skipped:
            # Loud, not silent: a private repository this token cannot read is a
            # fact the feed's readers deserve to see in the run log.
            print(f"skipped (not readable with this token): {', '.join(skipped)}")

    feed["min_cli"] = MIN_CLI
    save(feed)

    if changed:
        print("updated:", ", ".join(changed))
    else:
        print("versions.json unchanged")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
