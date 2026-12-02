#!/usr/bin/env bash
# PreToolUse hook on Bash (issue #169, wired in .claude/settings.json). Reads the hook's JSON on stdin and blocks (exit 2,
# one line on stderr) a command that
#   - pushes to main or release/** (by name or refspec), or pushes with no refspec while that branch is checked out;
#   - force-pushes (--force*, -f, a + refspec);
#   - merges a pull request (gh pr merge, the merge endpoint of the API, the merge mutations);
#   - creates or pushes a release tag (<part>-v<x.y.z>), or creates a release.
# Every other command passes (exit 0). It fails closed: input that is not JSON with a string command, or a missing jq,
# blocks. The reason names the rule and never repeats the command (it may hold a token).
#
# The check reads the command text, not what the shell would run, so it is one layer next to the repository rulesets and
# the commit-msg hook, not a security boundary (Docs/ai-workflow.md). It errs towards blocking: a quoted word that looks
# like a blocked command (`echo "; gh pr merge"`) is blocked too. Only bash builtins run per command, so a long command is
# checked in milliseconds.
set -uo pipefail

block() { echo "guard-git: $1" >&2; exit 2; }

command -v jq >/dev/null 2>&1 || block "jq is required to check commands and was not found; blocked"
input="$(cat)"
cmd="$(jq -er 'if (.tool_input.command | type) == "string" then .tool_input.command else error("no command") end' <<<"$input" 2>/dev/null)" ||
    block "could not read a command from the hook input (not JSON with tool_input.command); blocked"
cwd="$(jq -r '.cwd // empty | strings' <<<"$input" 2>/dev/null || true)"

current_branch() { # the branch checked out in the hook's directory (or the one after -C)
    local dir="${1:-$cwd}"
    [ -n "$dir" ] && [ -d "$dir" ] || return 0
    git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null || true
}

is_protected() { # main or release/**, by short or full ref name
    local b="${1#refs/heads/}"
    [ "$b" = main ] || [[ "$b" == release/* ]]
}
release_tag_re='-v[0-9]+\.[0-9]+\.[0-9]+'
is_release_tag() { [[ "${1#refs/tags/}" =~ $release_tag_re ]]; }

check_push() { # git push arguments
    local -a args=("$@") positional=()
    local i=0 a force=0 all=0 skip
    while [ "$i" -lt "${#args[@]}" ]; do
        a="${args[$i]}"
        skip=0
        case "$a" in
            --force | --force=* | --force-with-lease | --force-with-lease=* | --force-if-includes) force=1 ;;
            --all | --mirror | --tags | --follow-tags) all=1 ;;
            --repo | --push-option | --receive-pack | --exec | -o) skip=1 ;;
            --*) ;;
            -?*) [[ "$a" == -*f* ]] && force=1 ;;
            *) positional+=("$a") ;;
        esac
        i=$((i + 1 + skip))
    done
    [ "$force" -eq 1 ] && block "force-pushes are blocked"
    [ "$all" -eq 1 ] && block "pushing every branch or every tag is blocked (it can include main or a release tag)"
    # positional[0] is the remote, the rest are refspecs
    local -a refspecs=("${positional[@]:1}")
    local r src dst
    if [ "${#refspecs[@]}" -eq 0 ]; then
        is_protected "$(current_branch "$git_dir")" && block "pushes to main are blocked; open a PR (no branch given, and a protected branch is checked out)"
        return 0
    fi
    for r in "${refspecs[@]}"; do
        [ "$r" = tag ] && continue
        [[ "$r" == +* ]] && block "force-pushes are blocked"
        if [[ "$r" == *:* ]]; then src="${r%%:*}" dst="${r#*:}"; else src="$r" dst="$r"; fi
        if [ "$dst" = HEAD ]; then dst="$(current_branch "$git_dir")"; fi
        dst="${dst#refs/heads/}"
        [ "$dst" = main ] && block "pushes to main are blocked; open a PR"
        [[ "$dst" == release/* ]] && block "pushes to a release branch are blocked; the repository admin creates and updates them"
        [[ "$dst" == *\** ]] && block "pushing a wildcard refspec is blocked (it can include main)"
        if is_release_tag "$src" || is_release_tag "$dst"; then block "creating or pushing a release tag is blocked; CI creates release tags"; fi
    done
}

check_git() { # git arguments after the word git
    local -a args=("$@")
    local i=0 a sub="" git_dir_arg=""
    git_dir=""
    while [ "$i" -lt "${#args[@]}" ]; do
        a="${args[$i]}"
        case "$a" in
            -C) git_dir_arg="${args[$((i + 1))]:-}"; i=$((i + 2)); continue ;;
            -c | --git-dir | --work-tree | --namespace | --exec-path) i=$((i + 2)); continue ;;
            -*) i=$((i + 1)); continue ;;
            *) sub="$a"; i=$((i + 1)); break ;;
        esac
    done
    [ -n "$git_dir_arg" ] && git_dir="$git_dir_arg"
    [ -n "$git_dir" ] || git_dir="$cwd"
    local -a rest=("${args[@]:i}")
    case "$sub" in
        push) check_push "${rest[@]}" ;;
        tag)
            local t del=0 name=""
            for t in "${rest[@]}"; do
                case "$t" in
                    -d | --delete | -l | --list | -v | --verify) del=1 ;;
                    -*) ;;
                    *) is_release_tag "$t" && name="$t" ;;
                esac
            done
            [ "$del" -eq 0 ] && [ -n "$name" ] && block "creating a release tag is blocked; CI creates release tags"
            ;;
    esac
    return 0
}

check_gh() { # gh arguments after the word gh
    local -a args=("$@") words=()
    local i=0 a
    while [ "$i" -lt "${#args[@]}" ]; do
        a="${args[$i]}"
        case "$a" in
            -R | --repo | --hostname) i=$((i + 2)); continue ;;
            -*) ;;
            *) words+=("$a") ;;
        esac
        i=$((i + 1))
    done
    [ "${words[0]:-}" = pr ] && [ "${words[1]:-}" = merge ] && block "merging a pull request is blocked; the PO merges"
    if [ "${words[0]:-}" = release ] && [ "${words[1]:-}" = create ]; then block "creating a release is blocked; CI creates the release and its tag"; fi
    if [ "${words[0]:-}" = api ]; then
        for a in "${args[@]}"; do
            [[ "$a" =~ pulls?/[0-9]+/merge ]] && block "merging a pull request is blocked; the PO merges"
            [[ "$a" == *mergePullRequest* || "$a" == *enablePullRequestAutoMerge* ]] && block "merging a pull request is blocked; the PO merges"
            [[ "$a" =~ git/(refs|tags) ]] && block "creating refs or tags through the API is blocked; CI creates release tags"
            [[ "$a" =~ /?releases$ ]] && block "creating a release is blocked; CI creates the release and its tag"
        done
    fi
    return 0
}

check_segment() { # the words of one simple command
    local -a w=("$@")
    local first
    # drop environment assignments, wrappers and their options, redirections, until the command itself
    while [ "${#w[@]}" -gt 0 ]; do
        first="${w[0]}"
        case "$first" in
            [A-Za-z_]*=* | sudo | env | command | exec | time | nohup | xargs | bash | sh | zsh | eval | then | do | else | '!' | '{' | -* | [0-9]*[\<\>]*)
                w=("${w[@]:1}") ;;
            *) break ;;
        esac
    done
    [ "${#w[@]}" -gt 0 ] || return 0
    case "${w[0]##*/}" in
        git) check_git "${w[@]:1}" ;;
        gh) check_gh "${w[@]:1}" ;;
    esac
}

# Split into simple commands: every separator becomes a newline, quotes and backslashes go
norm="${cmd//>&/>}"
norm="${norm//&>/>}"
for sep in '&&' '||' ';' '|' '&' '$(' '`' '(' ')'; do norm="${norm//"$sep"/$'\n'}"; done
norm="${norm//\'/}"
norm="${norm//\"/}"
norm="${norm//\\/}"
set -f
while IFS= read -r line; do
    # shellcheck disable=SC2206 # word splitting is the point (globbing is off)
    words=($line)
    [ "${#words[@]}" -gt 0 ] && check_segment "${words[@]}"
done <<<"$norm"
exit 0
