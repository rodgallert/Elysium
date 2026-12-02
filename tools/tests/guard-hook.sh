#!/usr/bin/env bash
# Tests for tools/hooks/guard-git.sh, the PreToolUse hook on Bash (issue #169): it blocks pushes to main and release/**,
# force-pushes, pull request merges and release tags (exit 2, one line on stderr) and lets every other command through.
# Usage: tools/tests/guard-hook.sh
# Needs jq. Every repository it makes lives in its own temporary directory.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
hook="$root/tools/hooks/guard-git.sh"
# shellcheck source=lib/filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/filter.sh"
pass=0
failed=0

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# two repositories to give the hook a current branch (a bare `git push` pushes the current branch)
for b in main feature release/api-1.0; do
    d="$tmp/repo-${b//\//-}"
    git init -q -b "$b" "$d"
    git -C "$d" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
done

rc=0 err=""
# run_hook <command> [cwd]: feeds the hook the JSON a PreToolUse event for Bash carries
run_hook() {
    local json
    json="$(jq -n --arg c "$1" --arg d "${2:-$tmp/repo-feature}" '{hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:$c}}')"
    err="$(printf '%s' "$json" | "$hook" 2>&1 >/dev/null)"
    rc=$?
}
fail() { failed=$((failed + 1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "    $2"; }
# blocked <name> <command> [cwd]: exit 2 and exactly one line that is not the command
blocked() {
    filter_gate "$1" || return 0
    run_hook "$2" "${3:-}"
    if [ "$rc" -eq 2 ] && [ "$(wc -l <<<"$err")" -eq 1 ] && [ -n "$err" ]; then pass=$((pass + 1)); else fail "$1 (exit $rc, wanted 2 and one line)" "$err"; fi
}
passes() {
    filter_gate "$1" || return 0
    run_hook "$2" "${3:-}"
    if [ "$rc" -eq 0 ] && [ -z "$err" ]; then pass=$((pass + 1)); else fail "$1 (exit $rc, wanted 0)" "$err"; fi
}
# says <name> <command> <text>: blocked with a reason that names the rule
says() {
    filter_gate "$1" || return 0
    run_hook "$2"
    if [ "$rc" -eq 2 ] && grep -qF -- "$3" <<<"$err"; then pass=$((pass + 1)); else fail "$1 (exit $rc, reason did not contain '$3')" "$err"; fi
}
check() {
    filter_gate "$1" || return 0
    shift
    if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); else fail "${*:0:1}"; fi
}

command -v jq >/dev/null || { echo "jq is required to run this suite"; exit 1; }
[ -x "$hook" ] || fail "#169-AC3 tools/hooks/guard-git.sh is executable"

# --- pushes to main and release/** (#169-AC3)
for cmd in 'git push origin main' 'git push origin HEAD:main' 'git push origin HEAD:refs/heads/main' 'git push origin refs/heads/main' \
    'git push origin feature:main' 'git push -u origin main' 'git push origin main:main' 'git push origin :main'; do
    blocked "#169-AC3 blocked: $cmd" "$cmd"
done
for cmd in 'git push origin release/api-1.0' 'git push origin HEAD:release/api-1.0' 'git push origin HEAD:refs/heads/release/web-2.1' 'git push origin release/x:release/x'; do
    blocked "#169-AC3 blocked: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for main names the rule" 'git push origin main' 'pushes to main are blocked; open a PR'
says "#169-AC3.10 the reason for a release branch names the rule" 'git push origin release/api-1.0' 'pushes to a release branch are blocked'
blocked "#169-AC3 a bare push on main is a push to main" 'git push' "$tmp/repo-main"
blocked "#169-AC3 a push of HEAD on main is a push to main" 'git push origin HEAD' "$tmp/repo-main"
blocked "#169-AC3 a bare push on a release branch" 'git push' "$tmp/repo-release-api-1.0"
passes "#169-AC3 a bare push on a feature branch passes" 'git push' "$tmp/repo-feature"
passes "#169-AC3 push -u origin HEAD on a feature branch passes" 'git push -u origin HEAD' "$tmp/repo-feature"
blocked "#169-AC3 --all could push main" 'git push --all origin'
blocked "#169-AC3 --mirror could push main" 'git push --mirror origin'

# --- ordinary pushes pass; names that only look like main or release/**
passes "#169-AC3 push of a ticket branch" 'git push origin chore/track-agents'
passes "#169-AC3 push with upstream" 'git push -u origin feat/x'
passes "#169-AC3.2 main-fix is not main" 'git push origin main-fix'
passes "#169-AC3.2 HEAD:main-fix is not main" 'git push origin HEAD:main-fix'
passes "#169-AC3.2 release-notes is not release/**" 'git push origin release-notes'
passes "#169-AC3.2 releases/x is not release/**" 'git push origin releases/x'
passes "#169-AC3.2 feature/main is not main" 'git push origin feature/main'
passes "#169-AC3.2 origin/main as a branch name is not main" 'git push origin HEAD:origin/main'
passes "#169-AC3 a phase tag push passes" 'git push origin phase-1-done'
passes "#169-AC3 deleting a feature branch passes" 'git push origin :feat/old'

# --- force pushes
for cmd in 'git push --force origin feat/x' 'git push -f origin feat/x' 'git push --force-with-lease origin feat/x' 'git push --force-with-lease=feat/x origin feat/x' \
    'git push origin +feat/x' 'git push origin +HEAD:feat/x' 'git push -fu origin feat/x' 'git push origin feat/x --force' 'git push --force-if-includes origin feat/x'; do
    blocked "#169-AC3 force: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for a force-push names the rule" 'git push -f origin feat/x' 'force-pushes are blocked'

# --- merging pull requests
for cmd in 'gh pr merge 12' 'gh pr merge 12 --squash' 'gh pr merge --auto' 'gh -R o/r pr merge 3' 'gh pr merge 3 -R o/r' \
    'gh api -X PUT repos/o/r/pulls/12/merge' 'gh api repos/o/r/pulls/12/merge -X PUT' 'gh api /repos/o/r/pulls/12/merge' \
    'gh api graphql -f query=mutation{mergePullRequest(input:{pullRequestId:"x"}){clientMutationId}}'; do
    blocked "#169-AC3 merge: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for a merge names the rule" 'gh pr merge 12' 'merging a pull request is blocked'
passes "#169-AC3 gh pr view passes" 'gh pr view 12'
passes "#169-AC3 gh pr checks passes" 'gh pr checks 12 --watch'
passes "#169-AC3 gh pr create passes" 'gh pr create --title x --body y'
passes "#169-AC3 gh api reading a pull request passes" 'gh api repos/o/r/pulls/12'
passes "#169-AC3 gh api reading its comments passes" 'gh api repos/o/r/pulls/12/comments'
passes "#169-AC3 gh issue comment mentioning merge passes" 'gh issue comment 5 --body ready'

# --- release tags
for cmd in 'git tag api-v1.2.3' 'git tag -a api-v1.2.3 -m release' 'git tag -a -m release prince-v0.1.0 HEAD' 'git push origin api-v1.2.3' 'git push origin refs/tags/api-v1.2.3' \
    'git push --tags' 'git push origin --tags' 'git push --follow-tags origin feat/x' 'gh release create api-v1.2.3' 'git push origin tag api-v1.2.3'; do
    blocked "#169-AC3 release tag: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for a release tag names the rule" 'git tag api-v1.2.3' 'release tag'
passes "#169-AC3 listing tags passes" 'git tag -l'
passes "#169-AC3 listing release tags passes" 'git tag --list "api-v*"'
passes "#169-AC3 deleting a local release tag is not creating one" 'git tag -d api-v1.2.3'
passes "#169-AC3 a phase tag is not a release tag" 'git tag phase-1-done'
passes "#169-AC3 gh release view passes" 'gh release view api-v1.2.3'

# --- chaining, prefixes, quoting (#169-AC3.1)
blocked "#169-AC3.1 && chain" 'git fetch && git push origin main'
blocked "#169-AC3.1 ; chain" 'echo hi; git push origin main'
blocked "#169-AC3.1 | chain" 'echo hi | git push origin main'
blocked "#169-AC3.1 || chain" 'false || git push origin main'
blocked "#169-AC3.1 newline chain" $'echo hi\ngit push origin main'
blocked "#169-AC3.1 background chain" 'sleep 1 & git push origin main'
blocked "#169-AC3.1 environment prefix before gh" 'GH_TOKEN=abc123 gh pr merge 5'
blocked "#169-AC3.1 two environment prefixes before git" 'A=1 B=2 git push origin main'
blocked "#169-AC3.1 git -C" 'git -C /tmp/x push origin main'
blocked "#169-AC3.1 git -c" 'git -c push.default=current push origin main'
blocked "#169-AC3.1 git --git-dir=" 'git --git-dir=/tmp/x/.git push origin main'
blocked "#169-AC3.1 cd then push" 'cd /tmp/x && git push origin main'
blocked "#169-AC3.1 quoted branch" 'git push origin "main"'
blocked "#169-AC3.1 single-quoted refspec" "git push origin 'HEAD:main'"
blocked "#169-AC3.1 subshell" '(git push origin main)'
blocked "#169-AC3.1 command substitution" 'echo $(git push origin main)'
blocked "#169-AC3.1 bash -c" "bash -c 'git push origin main'"
blocked "#169-AC3.1 sh -c with a merge" 'sh -c "gh pr merge 4"'
blocked "#169-AC3.1 sudo prefix" 'sudo git push origin main'
blocked "#169-AC3.1 env prefix command" 'env GIT_TRACE=1 git push origin main'
blocked "#169-AC3.1 xargs" 'echo main | xargs git push origin'
blocked "#169-AC3.1 redirect after the push" 'git push origin main 2>&1'
blocked "#169-AC3.1 force after && with a token in the environment" 'GH_TOKEN=abc git push -f origin feat/x'
passes "#169-AC3.1 a chain of harmless commands" 'git status && git diff | head; echo done'
passes "#169-AC3.1 push of a feature branch after cd" 'cd /tmp/x && git push origin feat/y'
passes "#169-AC3.1 a redirect on a harmless push" 'git push origin feat/y 2>&1 | tail -3'
passes "#169-AC3.1 main as a commit message word" 'git commit -m "document how main is protected"'
passes "#169-AC3.1 git log of main" 'git log origin/main --oneline'
passes "#169-AC3.1 git checkout of main is not a push" 'git checkout main'
passes "#169-AC3.1 an empty command" ''
passes "#169-AC3 other tools: ls" 'ls -la'
passes "#169-AC3 other tools: dotnet test" 'dotnet test Prince/Prince.sln'

# --- malformed input fails closed (#169-AC3.1), missing jq (#169-AC3.6)
bad() { # bad <name> <input>
    filter_gate "$1" || return 0
    err="$(printf '%s' "$2" | "$hook" 2>&1 >/dev/null)"
    rc=$?
    if [ "$rc" -eq 2 ] && [ "$(wc -l <<<"$err")" -eq 1 ] && [ -n "$err" ]; then pass=$((pass + 1)); else fail "$1 (exit $rc)" "$err"; fi
}
bad "#169-AC3.1 not JSON at all" 'git push origin main'
bad "#169-AC3.1 truncated JSON" '{"tool_input":{"command":"git pu'
bad "#169-AC3.1 empty input" ''
bad "#169-AC3.1 no command field" '{"tool_name":"Bash","tool_input":{}}'
bad "#169-AC3.1 command is not a string" '{"tool_name":"Bash","tool_input":{"command":["git","push"]}}'
bad "#169-AC3.1 JSON that is not an object" '[1,2]'

if filter_gate "#169-AC3.6 jq missing: blocked with a message naming jq"; then
    empty="$tmp/nobin"
    mkdir -p "$empty"
    err="$(printf '%s' '{"tool_input":{"command":"ls"}}' | env PATH="$empty" "$(command -v bash)" "$hook" 2>&1 >/dev/null)"
    rc=$?
    if [ "$rc" -eq 2 ] && grep -q 'jq' <<<"$err" && [ "$(wc -l <<<"$err")" -eq 1 ]; then pass=$((pass + 1)); else fail "#169-AC3.6 jq missing (exit $rc)" "$err"; fi
fi

# --- time, repeatability, no echo of the command (#169-AC3.4, AC3.7, AC3.10)
if filter_gate "#169-AC3.4 a 10 KB command is checked in under 1 s"; then
    big="echo $(head -c 10000 /dev/zero | tr '\0' 'a'); git status && git push origin feat/x"
    start="$(date +%s%N)"
    run_hook "$big"
    end="$(date +%s%N)"
    if [ "$rc" -eq 0 ] && [ $(((end - start) / 1000000)) -lt 1000 ]; then pass=$((pass + 1)); else fail "#169-AC3.4 10 KB command (exit $rc, $(((end - start) / 1000000)) ms)"; fi
fi
if filter_gate "#169-AC3.4 a blocked 10 KB command is blocked in under 1 s"; then
    big="echo $(head -c 10000 /dev/zero | tr '\0' 'a'); git status && git push origin main"
    start="$(date +%s%N)"
    run_hook "$big"
    end="$(date +%s%N)"
    if [ "$rc" -eq 2 ] && [ $(((end - start) / 1000000)) -lt 1000 ]; then pass=$((pass + 1)); else fail "#169-AC3.4 blocked 10 KB command (exit $rc, $(((end - start) / 1000000)) ms)"; fi
fi
if filter_gate "#169-AC3.7 the same command gives the same answer every time"; then
    run_hook 'git push origin main'
    r1="$rc|$err"
    run_hook 'git push origin main'
    r2="$rc|$err"
    run_hook 'git push origin feat/x'
    r3="$rc|$err"
    run_hook 'git push origin feat/x'
    if [ "$r1" = "$r2" ] && [ "$r3" = "$rc|$err" ] && [ "$r1" != "$r3" ]; then pass=$((pass + 1)); else fail "#169-AC3.7 repeatability"; fi
fi
if filter_gate "#169-AC3.10 the reason never contains the command or its token"; then
    run_hook 'GH_TOKEN=ghp_secret0123456789 gh pr merge 5 --squash'
    if [ "$rc" -eq 2 ] && ! grep -q 'ghp_secret' <<<"$err" && ! grep -q -- '--squash' <<<"$err"; then pass=$((pass + 1)); else fail "#169-AC3.10 the reason echoes the command" "$err"; fi
fi

# --- wiring in .claude/settings.json (#169-AC3)
settings="$root/.claude/settings.json"
check "#169-AC3 settings.json is valid JSON" jq -e . "$settings"
check "#169-AC3 settings.json runs guard-git.sh as a PreToolUse command hook on Bash" \
    jq -e '[.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[]? | select(.type == "command" and (.command | contains("tools/hooks/guard-git.sh")))] | length == 1' "$settings"
check "#169-AC3 the hook script is executable" test -x "$hook"
check "#169-AC3 settings.json is tracked" git -C "$root" ls-files --error-unmatch .claude/settings.json
check "#169-AC3 the hook script is tracked" git -C "$root" ls-files --error-unmatch tools/hooks/guard-git.sh

echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
