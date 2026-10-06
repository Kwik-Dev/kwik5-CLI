#!/bin/sh
# Install the `kwik-cli` agent skill into a skill directory.
#
#   ./install-skill.sh                 # default: ~/.pi/agent/skills/kwik-cli
#   ./install-skill.sh --dir <dir>     # a specific skills directory
#   ./install-skill.sh --targets       # print the known harness directories
#   ./install-skill.sh --link          # symlink instead of copy (dev-friendly)
#
# The skill is just a directory with SKILL.md; any harness that discovers
# `<skills-dir>/<name>/SKILL.md` can use it.
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
NAME=kwik-cli
DEST="${HOME}/.pi/agent/skills/${NAME}"
MODE=copy

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

DEFAULT_DESTS='
~/.pi/agent/skills          pi (global, preferred)
~/.agents/skills            pi / other Agent Skills harnesses (global)
~/.claude/skills            Claude Code
~/.codex/skills             OpenAI Codex
<project>/.pi/skills        pi (project-scoped; committed, trusted projects)
<project>/.claude/skills    Claude Code (project-scoped)
'

while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DEST="$2"; shift 2 ;;
    --link) MODE=link; shift ;;
    --targets) printf '%s\n' "$DEFAULT_DESTS"; exit 0 ;;
    -h|--help) usage 0 ;;
    *) echo "install-skill.sh: unknown option $1" >&2; usage 1 ;;
  esac
done

[ -f "$HERE/SKILL.md" ] || { echo "install-skill.sh: SKILL.md not found next to $0" >&2; exit 1; }

if [ "$MODE" = link ]; then
  mkdir -p "$(dirname "$DEST")"
  rm -rf "$DEST"
  ln -s "$HERE" "$DEST"
  echo "kwik-cli: linked $DEST -> $HERE"
else
  mkdir -p "$DEST"
  cp -R "$HERE/." "$DEST/"
  echo "kwik-cli: copied skill to $DEST"
fi

echo "kwik-cli: verify with: ls \"$DEST/SKILL.md\""
echo "kwik-cli: in pi, run /skill:kwik-cli (or restart pi to pick it up)"
