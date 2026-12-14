#!/bin/bash
# Prints a release's notes as Markdown for Sparkle's update window: GitHub's generated notes reduced to one bullet
# per pull request title, without authors, links, headings or the changelog footer.
# Usage: release-notes.sh <tag>   (reads generated notes from the GitHub API; needs GH_TOKEN and GITHUB_REPOSITORY)
#        release-notes.sh -        (reads generated notes from stdin)
set -euo pipefail

if [[ $1 == - ]]; then
  notes=$(cat)
else
  notes=$(gh api "repos/$GITHUB_REPOSITORY/releases/generate-notes" -f tag_name="$1" --jq .body)
fi

bullets=$(sed -n -E \
  -e '/^## New Contributors/q' \
  -e 's/^\* (.*) by @[^ ]+ in https:[^ ]+$/- \1/p' \
  <<<"$notes")

if [[ -z $bullets ]]; then
  echo "- Fixes and improvements."
else
  printf '%s\n' "$bullets"
fi
