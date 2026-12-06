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

git -C "$tmp/repo-feature" worktree add -q --detach "$tmp/repo-detached" 2>/dev/null

rc=0 err=""
# run_hook <command> [cwd]: feeds the hook the JSON a PreToolUse event for Bash carries
run_hook() {
    local json
    json="$(printf '%s' "$1" | jq -Rs --arg d "${2:-$tmp/repo-feature}" '{hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:.}}')"
    err="$(printf '%s' "$json" | timeout 30 "$hook" 2>&1 >/dev/null)"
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
    local name="$1"
    filter_gate "$name" || return 0
    shift
    if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); else fail "$name"; fi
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
blocked "#169-AC3.1 deleting a remote branch by an empty source needs a person" 'git push origin :feat/old'
blocked "#169-AC3.1 deleting with --delete needs a person" 'git push --delete origin feat/old'
blocked "#169-AC3.1 deleting with -d needs a person" 'git push -d origin feat/old'
blocked "#169-AC3.1 deleting with --d needs a person" 'git push --d origin feat/old'
passes "#169-AC3.1 --dry-run is not a delete" 'git push --dry-run origin feat/old'

# --- force pushes
for cmd in 'git push --force origin feat/x' 'git push -f origin feat/x' 'git push --force-with-lease origin feat/x' 'git push --force-with-lease=feat/x origin feat/x' \
    'git push origin +feat/x' 'git push origin +HEAD:feat/x' 'git push -fu origin feat/x' 'git push origin feat/x --force' 'git push --force-if-includes origin feat/x'; do
    blocked "#169-AC3 force: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for a force-push names the rule" 'git push -f origin feat/x' 'force-pushes are blocked'

# --- merging pull requests
for cmd in 'gh pr merge 12' 'gh pr merge 12 --squash' 'gh pr merge --auto' 'gh -R o/r pr merge 3' 'gh pr merge 3 -R o/r' \
    'gh api -X PUT repos/o/r/pulls/12/merge' 'gh api repos/o/r/pulls/12/merge -X PUT' 'gh api --method=PUT /repos/o/r/pulls/12/merge' 'gh api -XPUT repos/o/r/pulls/12/merge' \
    'gh api graphql -f query=mutation{mergePullRequest(input:{pullRequestId:"x"}){clientMutationId}}'; do
    blocked "#169-AC3 merge: $cmd" "$cmd"
done
says "#169-AC3.10 the reason for a merge names the rule" 'gh pr merge 12' 'merging a pull request is blocked'
passes "#169-AC3 gh pr view passes" 'gh pr view 12'
passes "#169-AC3 gh pr checks passes" 'gh pr checks 12 --watch'
passes "#169-AC3 gh pr create passes" 'gh pr create --title x --body y'
passes "#169-AC3 gh api reading a pull request passes" 'gh api repos/o/r/pulls/12'
passes "#169-AC3 gh api reading its comments passes" 'gh api repos/o/r/pulls/12/comments'
passes "#169-AC3 gh api GET of the merge status passes" 'gh api repos/o/r/pulls/12/merge'
passes "#169-AC3 gh api GET of an annotated tag (pr-review pinned actions step)" 'gh api repos/o/r/git/tags/abc123 --jq .object.sha'
passes "#169-AC3 gh api GET of a ref" 'gh api repos/o/r/git/refs/heads/main'
passes "#169-AC3 gh api GET of the releases" 'gh api repos/o/r/releases'
passes "#169-AC3 gh api explicit GET of a ref" 'gh api -X GET repos/o/r/git/refs/tags/api-v1.2.3'
passes "#169-AC3 gh api paginated read of contents" 'gh api --paginate repos/o/r/contents/Docs'
passes "#169-AC3 gh api graphql query without a merge" 'gh api graphql -f query="query{viewer{login}}"'
passes "#169-AC3 gh api writing a PR comment" 'gh api repos/o/r/issues/5/comments -f body=hello'
passes "#169-AC3 gh api patching a PR" 'gh api -X PATCH repos/o/r/pulls/12 -f state=closed'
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
blocked "#169-AC3.1 redirect after the push" 'git push origin main 2>&1'
blocked "#169-AC3.1 force after && with a token in the environment" 'GH_TOKEN=abc git push -f origin feat/x'
passes "#169-AC3.1 a chain of harmless commands" 'git status && git diff | wc -l; echo done'
passes "#169-AC3.1 push of a feature branch after cd" 'cd /tmp/x && git push origin feat/y'
passes "#169-AC3.1 a redirect on a harmless push" 'git push origin feat/y 2>&1 | tail -3'
passes "#169-AC3.1 main as a commit message word" 'git commit -m "document how main is protected"'
passes "#169-AC3.1 git log of main" 'git log origin/main --oneline'
passes "#169-AC3.1 git checkout of main is not a push" 'git checkout main'
passes "#169-AC3.1 an empty command" ''
passes "#169-AC3 other tools: ls" 'ls -la'
passes "#169-AC3 other tools: dotnet test" 'dotnet test Prince/Prince.sln'

# --- the forms found in the PR #170 reviews (#169-AC3.1)
blocked "#169-AC3.1 cd to a main checkout, then push with no branch" 'cd /tmp/x && git push' "$tmp/repo-feature"
blocked "#169-AC3.1 cd then push HEAD" 'cd /tmp/x && git push origin HEAD' "$tmp/repo-feature"
blocked "#169-AC3.1 cd from a main session, bare push" 'cd /tmp/wt && git push' "$tmp/repo-main"
blocked "#169-AC3.1 pushd then bare push" 'pushd /tmp/x; git push' "$tmp/repo-feature"
blocked "#169-AC3.1 cd main && git push origin main" 'cd main && git push origin main'
passes "#169-AC3.1 cd into a worktree, push the named branch" 'cd /tmp/wt && git push -u origin chore/x' "$tmp/repo-main"
passes "#169-AC3.1 push -u with an explicit ticket branch from a main session" 'git push -u origin chore/track-agents' "$tmp/repo-main"
blocked "#169-AC3.1 timeout prefix" 'timeout 120 git push origin main'
blocked "#169-AC3.1 nice prefix" 'nice git push origin main'
blocked "#169-AC3.1 if then" 'if git push origin main; then echo ok; fi'
blocked "#169-AC3.1 while loop" 'while ! git push origin main; do sleep 1; done'
blocked "#169-AC3.1 env -u prefix" 'env -u FOO git push origin main'
blocked "#169-AC3.1 redirect prefix" '>/dev/null git push origin main'
blocked "#169-AC3.1 bash here-string" 'bash <<< "git push origin main"'
blocked "#169-AC3.1 sh here-string with a merge" "sh <<< 'gh pr merge 5'"
blocked "#169-AC3.1 backslash-newline continuation" $'git push origin \\\nmain'
blocked "#169-AC3.1 backslash-newline before the subcommand" $'git \\\npush origin main'
blocked "#169-AC3.1 destination heads/main" 'git push origin feature:heads/main'
blocked "#169-AC3.1 destination refs/heads/main with HEAD" 'git push origin HEAD:refs/heads/main'
blocked "#169-AC3.1 destination heads/release" 'git push origin HEAD:heads/release/x'
blocked "#169-AC3.1 the at-sign for HEAD on main" 'git push origin @' "$tmp/repo-main"
blocked "#169-AC3.1 abbreviated --mirror" 'git push --mirr origin'
blocked "#169-AC3.1 abbreviated --force-with-lease" 'git push --force-w origin feat/x'
blocked "#169-AC3.1 abbreviated --force-if-includes" 'git push --force-i origin feat/x'
blocked "#169-AC3.1 abbreviated --all" 'git push --al origin'
blocked "#169-AC3.1 abbreviated --tags" 'git push --ta origin'
blocked "#169-AC3.1 the Merges API" 'gh api -X POST repos/o/r/merges -f base=main -f head=x'
blocked "#169-AC3.1 the Merges API with --field" 'gh api repos/o/r/merges --field base=main --field head=x'
blocked "#169-AC3.1 the contents API on main" 'gh api -X PUT repos/o/r/contents/README.md -f branch=main -f message=m'
blocked "#169-AC3.1 the refs API" 'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc'
blocked "#169-AC3.1 creating a ref" 'gh api repos/o/r/git/refs -f ref=refs/tags/api-v1.0.0 -f sha=abc'
blocked "#169-AC3.1 the releases API" 'gh api repos/o/r/releases -f tag_name=api-v1.0.0'
blocked "#169-AC3.1 GraphQL mergeBranch" 'gh api graphql -f query="mutation{mergeBranch(input:{}){mergeCommit{oid}}}"'
blocked "#169-AC3.1 GraphQL mergePullRequest in a file query" 'gh api graphql -F query=@m.graphql'
blocked "#169-AC3.1 GraphQL query from stdin" 'gh api graphql --input m.json'
blocked "#169-AC3.1 gh api with --input to the merge endpoint" 'gh api repos/o/r/pulls/1/merge --input body.json'
blocked "#169-AC3.1 gh alias set" 'gh alias set m "pr merge"'
blocked "#169-AC3.1 git alias on the command line" 'git -c alias.p=push p origin main'
blocked "#169-AC3.1 git config alias" 'git config alias.p push'
blocked "#169-AC3.1 push config through -c" 'git -c remote.origin.push=HEAD:main push origin'
blocked "#169-AC3.1 push config through GIT_CONFIG" 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.push GIT_CONFIG_VALUE_0=HEAD:main git push origin'
blocked "#169-AC3.1 refspec from a variable" 'B=main; git push origin $B'
blocked "#169-AC3.1 refspec from a braced variable" 'git push origin HEAD:${B}'
blocked "#169-AC3.1 refspec from a command substitution" 'git push origin $(echo main)'
blocked "#169-AC3.1 brace expansion" 'git push origin {main,x}'
blocked "#169-AC3.1 push with no destination from a detached HEAD" 'git push' "$tmp/repo-detached"
blocked "#169-AC3.1 bare push on a release branch via git -C" 'git -C /tmp/x push'
blocked "#169-AC3.1 a command after a heredoc is still scanned" $'cat <<EOF\nhello\nEOF\ngit push origin main'
blocked "#169-AC3.1 a command on the heredoc start line is still scanned" $'git push origin main <<EOF\nx\nEOF'
blocked "#169-AC3.1 a here-string is not a heredoc" 'cat <<< x; git push origin main'
passes "#169-AC3.1 gh review posted from a body file" 'gh pr review 5 --comment --body-file /tmp/review.md'
passes "#169-AC3.1 git merge is not gh merge" 'git merge --no-ff feat/x'
passes "#169-AC3.1 gh pr create with a base" 'gh pr create --base main --title t --body b'
passes "#169-AC3.2 a path named main in another command" 'ls main'
passes "#169-AC3.2 mainline is not main" 'git push origin mainline'
passes "#169-AC3.2 release/ words that are not pushes" 'git log release/api-1.0 --oneline'

# --- heredocs: a body is skipped only for `cat > <path> <<'MARKER'` ... MARKER and nothing else; everything else is scanned
blocked "#169-AC3.1 a quoted << is not a heredoc" $'echo "<<EOF"\ngit push origin main\nEOF'
blocked "#169-AC3.1 a shift is not a heredoc" $'echo $((x<<y))\ngit push origin main'
blocked "#169-AC3.1 the old arithmetic syntax is not a heredoc" $'echo $[1<<X]\ngit push origin main\nX]'
blocked "#169-AC3.1 a comment holding << is not a heredoc" $'# see <<EOF\ngit push origin main\nEOF'
blocked "#169-AC3.1 a delimiter with a quoted part" $'cat <<E"OF" >/dev/null\nx\nEOF\ngit push origin main'
blocked "#169-AC3.1 EOF-X is a delimiter of its own" $'cat <<EOF-X\nbody\nEOF-X\ngit push origin main'
blocked "#169-AC3.1 a heredoc fed to bash is code" $'bash <<\'EOF\'\ngit push origin main\nEOF'
blocked "#169-AC3.1 a heredoc piped to bash is code" $'cat <<\'EOF\' | bash\ngit push origin main\nEOF'
blocked "#169-AC3.1 a heredoc piped to sh -s is code" $'cat <<\'EOF\' | sh -s\ngit push origin main\nEOF'
blocked "#169-AC3.1 a heredoc with the shell after the marker is code" $'<<\'EOF\' bash\ngit push origin main\nEOF'
blocked "#169-AC3.1 a heredoc fed to python is code" $'python3 - <<\'EOF\'\nimport os\nos.system("git push origin main")\nEOF'
blocked "#169-AC3.1 a heredoc fed to sh -s with a merge" $'sh -s <<EOF\ngh pr merge 1\nEOF'
blocked "#169-AC3.1 a heredoc fed to source" $'source /dev/stdin <<EOF\ngit push origin main\nEOF'
blocked "#169-AC3.1 a heredoc inside a gh api query with mergeBranch" $'gh api graphql -f query="$(cat <<EOF\nmutation { mergeBranch(input: {}) { mergeCommit { oid } } }\nEOF\n)"'
blocked "#169-AC3.1 a heredoc fed to gh" $'gh pr comment 5 --body-file - <<EOF\ngh pr merge 5\nEOF'
blocked "#169-AC3.1 a commit message holding << does not hide the next line" $'git commit -m "note: use <<EOF heredocs"\ngit push origin main'
blocked "#169-AC3.1 a heredoc whose end marker never comes" $'cat > /tmp/x/f <<\'EOF\'\ngit push origin main'
blocked "#169-AC3.1 two heredocs" $'cat > /tmp/x/f <<\'A\'\nx\nA\ncat > /tmp/x/g <<\'B\'\ngit push origin main\nB'
blocked "#169-AC3.1 a command after the end marker" $'cat > /tmp/x/f <<\'EOF\'\nhello\nEOF\ngit push origin main'
blocked "#169-AC3.1 the end marker twice: the text after the first one runs" $'cat > /tmp/x/f <<\'EOF\'\nhello\nEOF\ngit push origin main\nEOF'
blocked "#169-AC3.1 a command on the start line after the marker" $'cat > /tmp/x/f <<\'EOF\' && git push origin main\nhello\nEOF'
blocked "#169-AC3.1 an unquoted marker is scanned in full" $'cat > /tmp/x/f <<EOF\ngh pr merge 5\nEOF'
blocked "#169-AC3.1 a dash heredoc is scanned in full" $'cat > /tmp/x/f <<-\'EOF\'\n\tgit push origin main\n\tEOF'
blocked "#169-AC3.1 a path with a variable is scanned in full" $'cat > $HOME/f <<\'EOF\'\ngh pr merge 5\nEOF'
blocked "#169-AC3.1 a marker with a dash is scanned in full" $'cat > /tmp/x/f <<\'E-F\'\ngh pr merge 5\nE-F'
blocked "#169-AC3.1 tee is scanned in full" $'tee /tmp/x/f <<\'EOF\'\ngh pr merge 5\nEOF'
blocked "#169-AC3.1 cat without a redirect is scanned in full" $'cat <<\'EOF\'\ngh pr merge 5\nEOF'
passes "#169-AC3.1 a review body quoting a merge, the only form that skips" $'cat > /tmp/x/review.md <<\'EOF\'\nDo not run `gh pr merge 5` or git push origin main.\nEOF'
passes "#169-AC3.1 the same with >> and a double-quoted marker" $'cat >> /tmp/x/review_1.md <<"END_1"\ngh pr merge 5\ngit push -f origin main\nEND_1'
passes "#169-AC3.1 the same with a trailing newline" $'cat > review.md <<\'EOF\'\ngh pr merge 5\nEOF\n'
passes "#169-AC3.1 the same with CRLF line ends" $'cat > review.md <<\'EOF\'\r\ngh pr merge 5\r\nEOF\r\n'
passes "#169-AC3.1 a body line that only starts with the marker" $'cat > review.md <<\'EOF\'\nEOF and more: gh pr merge 5\nEOF'
blocked "#169-AC3.1 --m is an abbreviation of --mirror" 'git push --m origin'
blocked "#169-AC3.1 --mi is an abbreviation of --mirror" 'git push --mi origin'
blocked "#169-AC3.1 --f is an abbreviation of --force" 'git push --f origin feat/x'
blocked "#169-AC3.1 --fo is an abbreviation of --force" 'git push --fo origin feat/x'
blocked "#169-AC3.1 --d is an abbreviation of --delete" 'git push --d origin feat/x'
blocked "#169-AC3.1 --prune" 'git push --prune origin feat/x'
passes "#169-AC3.1 --set-upstream is allowed" 'git push --set-upstream origin feat/x'
passes "#169-AC3.1 --no-verify is allowed" 'git push --no-verify -u origin feat/x'

# --- time (#169-AC3.4): 10 KB under 1 s; the 64 KB shapes under a loose bound that still tells linear from quadratic (the
# quadratic versions ran for minutes); every run is wrapped in `timeout 30`, so a regression fails instead of hanging
timed() { # timed <name> <limit ms> <wanted exit> <command>
    filter_gate "$1" || return 0
    local start end ms
    start="$(date +%s%N)"
    run_hook "$4"
    end="$(date +%s%N)"
    ms=$(((end - start) / 1000000))
    if [ "$rc" -eq "$3" ] && [ "$ms" -lt "$2" ]; then pass=$((pass + 1)); else fail "$1 (exit $rc, wanted $3; $ms ms, limit $2)" "$err"; fi
}
gen_graphql() { echo "gh api $(head -c "$1" < <(yes graphql) | tr '\n' ' ')"; }
gen_heredocs() { for ((n = 0; n < $1; n++)); do echo "cat <<E"; done; }
gen_numbered() { for ((n = 0; n < $1; n++)); do echo "a <<E$n"; done; echo "git push origin main"; }
gen_words() { echo "echo $(head -c "$1" /dev/zero | tr '\0' 'a'); git push origin main"; }
gen_lines() { for ((n = 0; n < $1; n++)); do echo "echo line $n"; done; echo "git push origin main"; }
gen_body() { echo "cat > /tmp/x/f <<'EOF'"; for ((n = 0; n < $1; n++)); do echo "gh pr merge $n"; done; echo EOF; }
gen_pushes() { for ((n = 0; n < $1; n++)); do printf '%s;' "$2"; done; echo " git push origin main"; }
timed "#169-AC3.4 10 KB of bare git push segments, under 1 s" 1000 2 "$(gen_pushes 1100 'git push')"
timed "#169-AC3.4 10 KB of git push origin HEAD segments, under 1 s" 1000 2 "$(gen_pushes 600 'git push origin HEAD')"
timed "#169-AC3.4 64 KB of bare git push segments" 10000 2 "$(gen_pushes 7000 'git push')"
timed "#169-AC3.4 64 KB of git push origin HEAD segments" 10000 2 "$(gen_pushes 3000 'git push origin HEAD')"
check "#169-AC3.1 more than 20 pushes in one command are blocked with a reason" bash -c 'out=$(jq -n --arg c "$(for _ in $(seq 1 21); do printf "git push -u origin feat/x;"; done)" "{tool_input:{command:\$c}}" | "$1" 2>&1); [ $? -eq 2 ] && grep -q "too many pushes" <<<"$out"' _ "$hook"
passes "#169-AC3.1 20 pushes of a named branch in one command pass" "$(for _ in $(seq 1 20); do printf 'git push -u origin feat/x;'; done)"
timed "#169-AC3.4 10 KB of repeated graphql words, under 1 s" 1000 0 "$(gen_graphql 10000)"
timed "#169-AC3.4 10 KB of unterminated << lines, under 1 s" 1000 2 "$(gen_heredocs 1300; echo 'git push origin main')"
timed "#169-AC3.4 10 KB of numbered << lines then a push, under 1 s" 1000 2 "$(gen_numbered 700)"
timed "#169-AC3.4 10 KB of lines then a push, under 1 s" 1000 2 "$(gen_lines 700)"
timed "#169-AC3.4 a 10 KB command is checked in under 1 s" 1000 2 "$(gen_words 10000)"
timed "#169-AC3.4 a 10 KB review body in the skip form, under 1 s" 1000 0 "$(gen_body 600)"
timed "#169-AC3.4 64 KB of repeated graphql words" 10000 0 "$(gen_graphql 64000)"
timed "#169-AC3.4 8,000 unterminated << lines (64 KB)" 10000 2 "$(gen_heredocs 8000; echo 'git push origin main')"
timed "#169-AC3.4 4,000 numbered << lines then a push (60 KB)" 10000 2 "$(gen_numbered 4000)"
timed "#169-AC3.4 60 KB single word then a push" 10000 2 "$(gen_words 60000)"
timed "#169-AC3.4 64 KB of lines then a push" 10000 2 "$(gen_lines 4000)"
timed "#169-AC3.4 a 60 KB review body in the skip form" 10000 0 "$(gen_body 3500)"
timed "#169-AC3.4 a 70 KB command is blocked without scanning" 1000 2 "echo $(head -c 70000 /dev/zero | tr '\0' 'a')"
timed "#169-AC3.4 a 1 MB command is blocked" 10000 2 "echo $(head -c 1000000 /dev/zero | tr '\0' 'a'); git push origin feat/x"
check "#169-AC3.4 the 70 KB command gets a message naming 64 KB" bash -c 'printf "{\"tool_input\":{\"command\":\"%s\"}}" "$(head -c 70000 /dev/zero | tr "\0" a)" | "$1" 2>&1 | grep "64 KB" >/dev/null' _ "$hook"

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
check "#169-AC3 the hook has an explicit timeout in settings.json" jq -e '[.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[]? | select(.timeout != null and .timeout <= 30 and .timeout >= 1)] | length == 1' "$settings"
check "#169-AC3 the hook script is executable" test -x "$hook"
check "#169-AC3 settings.json is tracked" git -C "$root" ls-files --error-unmatch .claude/settings.json
check "#169-AC3 the hook script is tracked" git -C "$root" ls-files --error-unmatch tools/hooks/guard-git.sh

echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
