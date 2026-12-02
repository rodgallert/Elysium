#!/usr/bin/env bash
# PreToolUse hook on Bash (issue #169, wired in .claude/settings.json): an accident guard, not a parser. It reads the hook's
# JSON on stdin, scans the words of the command (outside heredoc bodies) and blocks (exit 2, one fixed line on stderr) a
# command whose words say it would
#   - push to main or release/** (by name or refspec: heads/main, HEAD:refs/heads/main), force-push (--force*, -f, a +
#     refspec, any abbreviation of the long options), push everything (--mirror, --all, --tags), push with config given on
#     the command line, push a refspec built from a variable or a glob, or push with no explicit destination while the guard
#     cannot tell the branch (a bare push, HEAD or @ after a cd, git -C, --git-dir, or a protected or detached checkout);
#   - merge a pull request (gh with the word merge), write through gh api to merges, refs, contents or releases (any call
#     with -X other than GET, -f, -F or --input), send a GraphQL mergeBranch or mergePullRequest, or a GraphQL query read
#     from a file;
#   - set a gh alias or a git alias.* setting;
#   - create a release (gh release create) or create or push a release tag (<part>-v<x.y.z>).
# Anything else passes (exit 0), including gh api reads. It over-blocks on purpose: a harmless command that happens to hold
# these words is refused with a clear reason and can be rewritten. It fails closed: input that is not JSON with a string
# command, a missing jq and a command over 64 KB all block. The only text skipped is the body of a review written as
# cat > <path> <<'MARKER' (see step 1). Every step is linear in the command, because a hook that times out does not block. It never runs or evals the command and never repeats it (it may
# hold a token).
#
# It guards against an agent's honest mistakes. It is not a security boundary (Docs/ai-workflow.md): a command assembled at
# run time, a local disableAllHooks setting or a hook that cannot run get past it; GitHub's rulesets are what enforce the rules.
set -uo pipefail
export LC_ALL=C

block() { echo "guard-git: $1" >&2; exit 2; }

command -v jq >/dev/null 2>&1 || block "jq is required to check commands and was not found; blocked"
input="$(cat)"
cmd="$(jq -er 'if (.tool_input.command | type) == "string" then .tool_input.command else error("no command") end' <<<"$input" 2>/dev/null)" ||
    block "could not read a command from the hook input (not JSON with tool_input.command); blocked"
cwd="$(jq -r '.cwd // empty | strings' <<<"$input" 2>/dev/null || true)"
[ "${#cmd}" -le 65536 ] || block "a command longer than 64 KB is blocked without scanning; split it or write the text to a file"

# 1. one exception to "scan everything": a review body written with exactly
#      cat > <path> <<'MARKER'        (or >>, or "MARKER"; MARKER is letters, digits and _; the path a plain word)
#      ...body...
#      MARKER                          (the last line; nothing after it, the marker nowhere earlier in the body)
# is data (a review quoting `gh pr merge` is no merge): only its first line is scanned. Any other command holding << is
# scanned in full, so a heredoc parser's mistakes cannot hide a command. A here-string (<<<) is scanned as text.
set -f
text="$cmd"
if [[ "$cmd" == *'<<'* ]]; then
    c="${cmd//$'\r'/}"
    c="${c%$'\n'}"
    first="${c%%$'\n'*}"
    start_re="^cat +>>? +[A-Za-z0-9_./~+@%:=,-]+ +<<('([A-Za-z0-9_]+)'|\"([A-Za-z0-9_]+)\")$"
    if [[ "$c" == *$'\n'* && "$first" =~ $start_re ]]; then
        marker="${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
        last="${c##*$'\n'}"
        if [ "$last" = "$marker" ]; then
            body="${c#*$'\n'}"
            body="${body%$'\n'*}"
            ok=1
            if [[ "$c" == *$'\n'*$'\n'* ]]; then
                mapfile -t body_lines <<<"$body"
                for l in "${body_lines[@]}"; do [ "$l" = "$marker" ] && { ok=0; break; }; done
            else
                body=""
            fi
            [ "$ok" -eq 1 ] && text="$first"
        fi
    fi
fi

# 2. words: join backslash-newline, drop fd redirects, break at every separator, drop quotes and backslashes
t="${text//\\$'\n'/ }"
for lit in '2>&1' '1>&2' '>&2' '>&1' '&>'; do t="${t//"$lit"/ }"; done
for ch in ';' '&' '|' '(' ')' '`'; do t="${t//"$ch"/$'\n'}"; done
for ch in '<' '>' ',' '{' '}'; do t="${t//"$ch"/ }"; done
t="${t//\'/}"
t="${t//\"/}"
t="${t//\\/}"

is_cmd() { [[ "$1" == "$2" || "$1" == */"$2" ]]; }
release_tag_re='-v[0-9]+\.[0-9]+\.[0-9]+'
prefix_of() { [[ "$2" == "$1"* ]]; } # prefix_of <typed> <full option name>
# shellcheck disable=SC2053 # the pattern is a glob on purpose
words_have() { local x; for x in "${w[@]}"; do [[ "$x" == $1 ]] && return 0; done; return 1; } # <glob>: some word of the segment matches

# the guard can tell the branch only when nothing in the command can change the directory or the repository
uncertain=0
for x in $t; do
    case "$x" in
        cd | pushd | popd | -C | -C* | --git-dir* | --work-tree* | GIT_DIR=* | GIT_WORK_TREE=* | *GIT_DIR=* ) uncertain=1 ;;
    esac
done
any_gh=0
for x in $t; do is_cmd "$x" gh && any_gh=1; done
if [ "$any_gh" -eq 1 ] && [[ "$t" == *mergeBranch* || "$t" == *mergePullRequest* || "$t" == *enablePullRequestAutoMerge* ]]; then
    block "a GraphQL merge (mergeBranch, mergePullRequest) is blocked; the PO merges"
fi

branch_ok_result="" # "", then 0 or 1 once looked up: git runs at most once per command
branch_ok() { # the checked-out branch of the hook's directory is a known, unprotected one
    if [ -z "$branch_ok_result" ]; then
        branch_ok_result=1
        if [ "$uncertain" -eq 0 ] && [ -n "$cwd" ] && [ -d "$cwd" ]; then
            local b
            b="$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)" || b=""
            if [ -n "$b" ] && [ "$b" != main ] && [[ "$b" != release/* ]]; then branch_ok_result=0; fi
        fi
    fi
    [ "$branch_ok_result" -eq 0 ]
}
push_count=0

check_push() { # $1 = index of the word push in w
    push_count=$((push_count + 1))
    [ "$push_count" -le 20 ] || block "too many pushes in one command; push one branch at a time"
    local i x opt n
    local -a positional=()
    for x in "${w[@]}"; do
        case "$x" in -c | GIT_CONFIG* | --config-env*) block "push configuration through -c or GIT_CONFIG is blocked; use plain git push -u origin <branch>" ;; esac
    done
    for ((i = $1 + 1; i < ${#w[@]}; i++)); do
        x="${w[$i]}"
        case "$x" in
            +*) block "force-pushes are blocked (a + refspec)" ;;
            --*)
                opt="${x%%=*}"
                if [ "${#opt}" -ge 3 ]; then
                    prefix_of "$opt" --force && block "force-pushes are blocked"
                    prefix_of "$opt" --force-with-lease && block "force-pushes are blocked"
                    prefix_of "$opt" --force-if-includes && block "force-pushes are blocked"
                    prefix_of "$opt" --mirror && block "pushing a mirror, every branch or every tag is blocked"
                    prefix_of "$opt" --all && block "pushing a mirror, every branch or every tag is blocked"
                    prefix_of "$opt" --tags && block "pushing a mirror, every branch or every tag is blocked"
                    prefix_of "$opt" --follow-tags && block "pushing a mirror, every branch or every tag is blocked"
                    prefix_of "$opt" --delete && block "deleting a remote branch is blocked; it needs a person"
                    prefix_of "$opt" --prune && block "deleting a remote branch is blocked; it needs a person"
                fi
                ;;
            -?*)
                [[ "$x" == *f* ]] && block "force-pushes are blocked"
                [[ "$x" == *d* ]] && block "deleting a remote branch is blocked; it needs a person"
                ;;
            *) positional+=("$x") ;;
        esac
    done
    local implicit=0
    for ((i = 0; i < ${#positional[@]}; i++)); do
        x="${positional[$i]}"
        [ "${#x}" -le 200 ] || block "a push argument is too long to check; blocked"
        [[ "$x" == :* ]] && block "deleting a remote branch is blocked; it needs a person"
        case "$x" in *'$'* | *'*'* | *'?'* | *'['*) block "a push target built from a variable or a pattern cannot be checked; name the branch" ;; esac
        n="${x##*:}"
        n="${n#refs/}"
        n="${n#heads/}"
        [ "$n" = main ] && block "pushes to main are blocked; open a PR"
        [[ "$n" == release/* ]] && block "pushes to a release branch are blocked; the repository admin creates and updates them"
        [[ "$x" =~ $release_tag_re ]] && block "creating or pushing a release tag is blocked; CI creates release tags"
        if [ "$i" -ge 1 ] && { [ -z "$n" ] || [ "$n" = HEAD ] || [ "$n" = @ ]; }; then implicit=1; fi
    done
    if [ "${#positional[@]}" -lt 2 ]; then implicit=1; fi
    if [ "$implicit" -eq 1 ] && ! branch_ok; then
        block "a push with no explicit branch is blocked here (the branch cannot be told); use git push -u origin <branch>"
    fi
    return 0
}

check_gh() {
    local i x v writes=0 touches=0 graphql=0 filearg=0
    words_have merge && block "merging a pull request is blocked; the PO merges"
    if words_have release && words_have create; then block "creating a release is blocked; CI creates the release and its tag"; fi
    if words_have alias && { words_have set || words_have import; }; then block "gh aliases are blocked (a gh alias set could hide a blocked command)"; fi
    words_have api || return 0
    for ((i = 0; i < ${#w[@]}; i++)); do
        x="${w[$i]}"
        v=""
        case "$x" in
            -X | --method) v="${w[$((i + 1))]:-}"; [ "${v^^}" = GET ] || writes=1 ;;
            --method=*) v="${x#--method=}"; [ "${v^^}" = GET ] || writes=1 ;;
            -X?*) v="${x#-X}"; [ "${v^^}" = GET ] || writes=1 ;;
            -[fF]* | --field* | --raw-field* | --input*) writes=1 ;;
        esac
        [[ "$x" =~ (^|/)(merges?|refs|contents|releases)(/|$)|git/tags ]] && touches=1
        [ "$x" = graphql ] && graphql=1
        [[ "$x" == *=@* || "$x" == --input* ]] && filearg=1
    done
    if [ "$graphql" -eq 1 ] && [ "$filearg" -eq 1 ]; then block "a GraphQL query read from a file or stdin cannot be checked; blocked"; fi
    if [ "$writes" -eq 1 ] && [ "$touches" -eq 1 ]; then block "gh api calls that write merges, refs, contents or releases are blocked"; fi
    return 0
}

check_segment() {
    local -a w=("$@")
    local i has_git=0 has_gh=0 push=-1 tag=-1 x
    for ((i = 0; i < ${#w[@]}; i++)); do
        x="${w[$i]}"
        is_cmd "$x" git && has_git=1
        is_cmd "$x" gh && has_gh=1
        [ "$x" = push ] && [ "$push" -lt 0 ] && push=$i
        [ "$x" = tag ] && [ "$tag" -lt 0 ] && tag=$i
    done
    if [ "$has_git" -eq 1 ]; then
        words_have 'alias.*' && block "git aliases are blocked (an alias could hide a push)"
        [ "$push" -ge 0 ] && check_push "$push"
        if [ "$tag" -ge 0 ] && [ "$push" -lt 0 ] && ! words_have -d && ! words_have --delete && ! words_have -l && ! words_have --list && ! words_have -v && ! words_have --verify; then
            for x in "${w[@]:tag}"; do [[ "$x" =~ $release_tag_re ]] && block "creating a release tag is blocked; CI creates release tags"; done
        fi
    fi
    [ "$has_gh" -eq 1 ] && check_gh
    return 0
}

while IFS= read -r seg; do
    # shellcheck disable=SC2206 # word splitting is the point (globbing is off)
    words=($seg)
    [ "${#words[@]}" -gt 0 ] && check_segment "${words[@]}"
done <<<"$t"
exit 0
