#!/usr/bin/env bash
set -euo pipefail

# Copies a chosen subset of this repo's skills into another repo's
# .claude/skills/ directory, so cloud sessions (which start from a fresh clone
# every time) load them without any per-machine install.
#
# The target repo declares what it wants in .claude/skills.txt: one skill name
# per line, `#` comments and blank lines allowed. Re-run this script after
# pulling this repo to refresh the copies.
#
# Usage: scripts/vendor-skills.sh <target-repo-dir> [--dry-run]
#
# What it does:
#   - copies each listed skill folder to <target>/.claude/skills/<name>/,
#     replacing any earlier copy
#   - removes skills it vendored on an earlier run that are no longer listed
#     (it never touches skill folders it did not create)
#   - records the source commit in <target>/.claude/skills/.vendored
#   - warns when a vendored skill tells the agent to call a skill that is not
#     vendored, because that step would silently fail in the target repo

REPO="$(cd "$(dirname "$0")/.." && pwd)"

usage() { echo "usage: $0 <target-repo-dir> [--dry-run]" >&2; exit 2; }
[ $# -ge 1 ] || usage
TARGET="$(cd "$1" && pwd)" || usage
DRY_RUN=0
[ "${2:-}" = "--dry-run" ] && DRY_RUN=1

MANIFEST="$TARGET/.claude/skills.txt"
DEST="$TARGET/.claude/skills"
RECORD="$DEST/.vendored"

if [ ! -f "$MANIFEST" ]; then
  echo "error: $MANIFEST not found. List one skill name per line in it." >&2
  exit 1
fi

run() { if [ "$DRY_RUN" = 1 ]; then echo "would: $*"; else "$@"; fi; }

# Read the wanted skill names.
wanted=()
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  line="$(echo "$line" | tr -d '[:space:]')"
  [ -n "$line" ] && wanted+=("$line")
done < "$MANIFEST"

# Resolve each name to its folder. deprecated/ is never a valid source.
srcs=()
for name in "${wanted[@]}"; do
  matches=()
  while IFS= read -r -d '' skill_md; do
    matches+=("$(dirname "$skill_md")")
  done < <(find "$REPO/skills" -path "*/$name/SKILL.md" -not -path '*/deprecated/*' -print0)
  if [ "${#matches[@]}" -ne 1 ]; then
    echo "error: skill '$name' matched ${#matches[@]} folders in $REPO/skills" >&2
    exit 1
  fi
  srcs+=("${matches[0]}")
done

# Prune skills this script vendored before that are no longer wanted.
if [ -f "$RECORD" ]; then
  while IFS= read -r old; do
    case "$old" in ''|\#*) continue ;; esac
    keep=0
    for name in "${wanted[@]}"; do [ "$name" = "$old" ] && keep=1; done
    if [ "$keep" = 0 ] && [ -d "$DEST/$old" ]; then
      run rm -rf "$DEST/$old"
      echo "removed $old (no longer listed)"
    fi
  done < <(grep -v '^source' "$RECORD")
fi

run mkdir -p "$DEST"
for i in "${!wanted[@]}"; do
  name="${wanted[$i]}"
  run rm -rf "$DEST/$name"
  run cp -R "${srcs[$i]}" "$DEST/$name"
  echo "vendored $name <- ${srcs[$i]#"$REPO"/}"
done

# Dependency check: a skill step like `Call the Skill tool with "grilling"`
# only works if "grilling" is vendored too (or installed some other way).
missing=0
for i in "${!wanted[@]}"; do
  while IFS= read -r dep; do
    found=0
    for name in "${wanted[@]}"; do [ "$name" = "$dep" ] && found=1; done
    if [ "$found" = 0 ]; then
      echo "warning: ${wanted[$i]} calls the Skill tool with \"$dep\", which is not in skills.txt" >&2
      missing=1
    fi
  done < <(grep -hE 'Skill tool' "${srcs[$i]}"/*.md 2>/dev/null | grep -oE '"[a-z0-9-]+"' | tr -d '"' | sort -u)
done

if [ "$DRY_RUN" = 0 ]; then
  {
    # Strip any credentials embedded in the remote URL before recording it.
    origin="$(git -C "$REPO" config --get remote.origin.url 2>/dev/null | sed -E 's#://[^@/]*@#://#' || true)"
    echo "source ${origin:-$REPO} @ $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    printf '%s\n' "${wanted[@]}"
  } > "$RECORD"
fi

[ "$missing" = 0 ] || echo "Some dependencies are missing; add them to skills.txt or the calling step will not work." >&2
