#!/usr/bin/env bash
# Switches on auto-merge for the open pull requests the estate lets land without a person: Dependabot's,
# the owner's own, and the app's adoption of a build-conventions release. GitHub then squash-merges each
# once the repository's required checks pass, so branch protection stays the gate; this only removes the
# click after it.
#
# It runs on a schedule rather than on a pull request event, and that is the design rather than a
# workaround. A workflow that a pull request can start, holding a key that can merge anywhere in the
# organisation, is safe from a stranger's fork only for as long as its author check is written
# correctly. Nothing a pull request does can start this one: it reads pull requests as data from the
# API, and a fork has no way to make it run, or to choose what it runs. GitHub now blocks
# pull_request_target on public repositories by default for the same reason.
#
# Usage: scripts/automerge-sweep.sh. GH_TOKEN must be able to read and merge pull requests in every
# repository below. SWEEP_DRY_RUN=1 lists what it would enable and changes nothing.
set -euo pipefail

OWNER=damianhoward

# Named rather than discovered, so admitting a repository is a reviewed change to this file. Two are
# left out on purpose: this one, because its workflows reach every other repository and a green lint is
# not a review of a change with that reach; and estate-infra, because a green run there does not show
# that a change is safe to apply to the boxes.
REPOS=(
  bank-csv-to-qif
  build-conventions
  kafka-streams-patterns
  kotlin-blockchain
  market-data
  orderbook
  portfolio-manager
  position-ledger
  rfq-negotiation
  risk-engine
  stocks-analysis-us
  sudoku-dancing-links
  trading-desk
  visitor-analytics
)

# Every repository's main requires the pull request body scan through an organisation ruleset. That
# check reads prose, not code, so it is not what makes merging without a person safe.
BODY_SCAN='pr-body / scan'

# Where main requires nothing else, `gh pr merge --auto` has nothing to wait for and merges at once,
# so a repository in that state is refused rather than swept.
build_gates() {
  gh api "repos/$OWNER/$1/rules/branches/main" \
    --jq "[.[] | select(.type == \"required_status_checks\")
           | .parameters.required_status_checks[].context
           | select(. != \"$BODY_SCAN\")] | length"
}

# Of the app's pull requests only adoptions are admitted: it also opens the weekly Temurin pull
# requests, which wait for a person. The head must be in the same repository, so a fork is never a
# candidate whoever is named as its author.
candidates() {
  gh api "repos/$OWNER/$1/pulls?state=open&per_page=100" --jq '
    .[]
    | select(.draft | not)
    | select(.auto_merge == null)
    | select(.head.repo.full_name == .base.repo.full_name)
    | select(.user.login == "damian1000"
             or .user.login == "dependabot[bot]"
             or (.user.login == "damianhoward-automerge[bot]"
                 and (.head.ref | startswith("adopt-build-conventions-"))))
    | "\(.html_url) \(.user.login)"'
}

failed=0
for repo in "${REPOS[@]}"; do
  if ! gates="$(build_gates "$repo")"; then
    echo "::error::$repo: could not read the rules on main"
    failed=1
    continue
  fi
  if [ "$gates" -eq 0 ]; then
    echo "::error::$repo: main requires no check besides the body scan, so auto-merge would merge at once; left alone"
    failed=1
    continue
  fi
  if ! urls="$(candidates "$repo")"; then
    echo "::error::$repo: could not list open pull requests"
    failed=1
    continue
  fi
  while read -r url author; do
    [ -n "$url" ] || continue
    if [ "${SWEEP_DRY_RUN:-0}" = 1 ]; then
      echo "would enable: $url"
    # stdin closed, or gh could read the rest of this loop's list as its own input.
    elif out="$(gh pr merge --auto --squash "$url" 2>&1 </dev/null)"; then
      echo "enabled: $url"
    # A pull request whose checks have already passed is merged on the spot rather than queued, so
    # one sweep can merge a Dependabot update and leave its sibling in the same repository
    # conflicting on the lockfile they both touch. Dependabot rebases that sibling itself within
    # minutes and the next sweep enables it, so failing the run would notify about something nobody
    # needs to do. Only Dependabot's are excused: a conflict on anyone else's needs a person. The
    # cost is that one Dependabot cannot rebase shows up only as a pull request left open.
    elif [ "$author" = "dependabot[bot]" ] && grep -qF 'Pull Request has merge conflicts' <<<"$out"; then
      echo "::notice::$url conflicts with main; left for Dependabot to rebase and the next sweep to enable"
    else
      echo "$out"
      echo "::error::could not enable auto-merge on $url"
      failed=1
    fi
  done <<<"$urls"
done

# A failed run is the notification. Without it a sweep that stopped working would look exactly like an
# estate with nothing to merge.
exit "$failed"
