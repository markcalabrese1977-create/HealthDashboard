#!/bin/bash
# Prints git facts for the build plan. Read-only: never writes to the plan or the repo.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 1

echo "== Branch =="
git rev-parse --abbrev-ref HEAD

echo
echo "== main =="
git log -1 --format='%h  %cs  %s' main

echo
echo "== Local branches (ahead/behind main, last commit) =="
printf '%-45s %6s %6s  %s\n' BRANCH AHEAD BEHIND LAST_COMMIT
git for-each-ref --format='%(refname:short)' refs/heads | while read -r b; do
  read -r behind ahead < <(git rev-list --left-right --count "main...$b")
  printf '%-45s %6s %6s  %s\n' "$b" "$ahead" "$behind" "$(git log -1 --format=%cs "$b")"
done

echo
echo "== Last commit touching ReadinessEngine.swift (any branch) =="
git log --all -1 --format='%cs  %h' -- HealthDashboard/Health/ReadinessEngine.swift

echo
echo "== Tests =="
echo "func test count: $(grep -r 'func test' HealthDashboardTests | wc -l | tr -d ' ')"

echo
echo "== Stashes =="
echo "count: $(git stash list | wc -l | tr -d ' ')"

echo
echo "== Worktrees =="
git worktree list
