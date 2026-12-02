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
# command, a missing jq and a command over 64 KB all block. A heredoc body is skipped only when that is certain
# (see parse_heredoc); anything unclear is scanned. It never runs or evals the command and never repeats it (it may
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

# 1. drop heredoc bodies (their text is data: a review quoting `gh pr merge` is no merge), but only when sure. A body is
# skipped only when the line holds exactly one << outside quotes and outside ((...)), the end marker is read the way bash reads
# it (quotes and backslashes removed, the whole word), a line equal to it follows, and the command that feeds the heredoc is no
# shell, eval, source, gh, xargs, ssh, sudo or the like (their bodies are code). If any of that is in doubt the whole command
# is scanned. A here-string (<<<) is no heredoc.
set -f
shell_words=" bash sh zsh dash ksh csh fish eval source . gh xargs ssh sudo su env nohup timeout nice "
hd_delim="" hd_dash=0
parse_heredoc() { # $1 = a line holding <<: sets hd_delim and hd_dash; fails unless it is sure
    local s="$1" len=${#1} k=0 q="" c pos=-1 count=0 rest word="" x
    [ "$len" -le 2000 ] || return 1
    [[ "$s" == *'(('* ]] && return 1
    while [ "$k" -lt "$len" ]; do
        c="${s:k:1}"
        if [ -n "$q" ]; then
            if [ "$c" = "$q" ]; then q=""; elif [ "$c" = '\' ] && [ "$q" = '"' ]; then k=$((k + 1)); fi
        else
            case "$c" in
                "'" | '"') q="$c" ;;
                '\') k=$((k + 1)) ;;
                '<')
                    if [ "${s:k+1:1}" = '<' ]; then
                        if [ "${s:k+2:1}" = '<' ]; then k=$((k + 2)); else count=$((count + 1)); pos=$k; k=$((k + 1)); fi
                    fi
                    ;;
            esac
        fi
        k=$((k + 1))
    done
    [ "$count" -eq 1 ] && [ -z "$q" ] || return 1
    # the command that feeds it: every word before the <<
    for x in ${s:0:pos}; do
        case "$shell_words" in *" $x "* | *" ${x##*/} "*) return 1 ;; esac
        [ "$x" = -c ] || [ "$x" = -s ] && return 1
    done
    rest="${s:pos+2}"
    hd_dash=0
    if [ "${rest:0:1}" = "-" ]; then hd_dash=1; rest="${rest:1}"; fi
    rest="${rest#"${rest%%[![:space:]]*}"}"
    k=0 q=""
    while [ "$k" -lt "${#rest}" ]; do
        c="${rest:k:1}"
        if [ -n "$q" ]; then
            if [ "$c" = "$q" ]; then q=""; else word+="$c"; fi
        else
            case "$c" in
                "'" | '"') q="$c" ;;
                '\') k=$((k + 1)); word+="${rest:k:1}" ;;
                ' ' | $'\t' | ';' | '&' | '|' | '(' | ')' | '<' | '>') break ;;
                *) word+="$c" ;;
            esac
        fi
        k=$((k + 1))
    done
    [ -z "$q" ] && [ -n "$word" ] || return 1
    hd_delim="$word"
}

mapfile -t lines <<<"$cmd"
text=""
total=${#lines[@]}
i=0
while [ "$i" -lt "$total" ]; do
    line="${lines[$i]}"
    text+="$line"$'\n'
    i=$((i + 1))
    [[ "$line" == *'<<'* ]] || continue
    parse_heredoc "$line" || continue
    j=$i
    while [ "$j" -lt "$total" ]; do
        l="${lines[$j]}"
        [ "$hd_dash" -eq 1 ] && l="${l#"${l%%[!$'\t']*}"}"
        if [ "$l" = "$hd_delim" ]; then i=$((j + 1)); break; fi
        j=$((j + 1))
    done
done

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

branch_ok() { # the checked-out branch of the hook's directory is a known, unprotected one
    [ "$uncertain" -eq 0 ] && [ -n "$cwd" ] && [ -d "$cwd" ] || return 1
    local b
    b="$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)" || return 1
    [ -n "$b" ] && [ "$b" != main ] && [[ "$b" != release/* ]]
}

check_push() { # $1 = index of the word push in w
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
                    prefix_of "$opt" --delete && block "pushes with --delete or --prune are blocked"
                    prefix_of "$opt" --prune && block "pushes with --delete or --prune are blocked"
                fi
                ;;
            -?*) [[ "$x" == *f* ]] && block "force-pushes are blocked" ;;
            *) positional+=("$x") ;;
        esac
    done
    local implicit=0
    for ((i = 0; i < ${#positional[@]}; i++)); do
        x="${positional[$i]}"
        [ "${#x}" -le 200 ] || block "a push argument is too long to check; blocked"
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
