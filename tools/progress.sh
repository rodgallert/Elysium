#!/usr/bin/env bash
# The progress note of a ticket worktree (issue #149, Docs/workflow.md "Branches"): `.progress.md` at the worktree root, in a
# fixed format, so work cut off by a usage limit resumes from the note instead of being redone, whoever picks it up. The file
# is git-ignored and local: no network, no gh call.
#
# Usage: tools/progress.sh init [--issue <n>]
#        tools/progress.sh done "<text>"
#        tools/progress.sh next "<text>" | decide "<text>"
#        tools/progress.sh running <container:name|network:name>... | running --clear
#        tools/progress.sh show
#        tools/progress.sh check
# Exit codes: 0 done, 1 refused or failed (the last line says why; for `check`, the note is stale), 2 usage.
#
# init       creates the note with the ticket number, the branch and the sections Done, Next, Decisions and Running. The ticket
#            number is the number in the branch name (feat/149-slug, 149-slug); --issue <n> gives or overrides it. A branch
#            without a number (hotfix/..., chore/...) is refused unless --issue is given; a bare "#" is never written. Refused
#            outside a worktree under <repository>/.claude/worktrees/ (the main working copy included), on a detached HEAD,
#            when the note exists, and when .progress.md is a symlink. A note that git tracks draws a warning.
# done       appends `- <UTC time> <short SHA>: <text>` to Done, and a `  commit: <subject>` line (what `check` falls back on
#            after a rebase). With uncommitted changes the entry reads `HEAD <short SHA> + uncommitted`.
# next, decide, running   replace the content of Next, Decisions and Running; `running --clear` empties Running. Running
#            entries are `container:<name>` or `network:<name>`, names of letters, digits and . _ - only.
# show       prints the note. check   exits 1 when the last Done SHA is not in the branch, or when Running names a container
#            (docker ps -a) or network (docker network ls) that no longer exists. A SHA that was rewritten (rebase, merge) is
#            reported, not an error, when a commit with the same subject is still on the branch.
#
# Text is data: it is cleaned with text_clean/text_line (tools/text-lib.sh), stored literally and never evaluated; a note read
# back is data too, and a name from it must match ^[A-Za-z0-9._-]+$ before it goes anywhere (after `--`).
# A write is a temp file in the worktree root and a rename, under a lock file in the worktree's git directory (created with
# noclobber, the pattern of wt.sh); a failed write leaves the old note and no temp file.
# Environment: PROGRESS_LOCK_TRIES (default 100, a try every 0.1 s) bounds the wait for the lock.
set -uo pipefail
export LC_ALL=C
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

name_of_script=progress.sh
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=text-lib.sh
source "$here/text-lib.sh"

usage() {
    echo "Usage: $name_of_script init [--issue <n>] | done \"<text>\" | next \"<text>\" | decide \"<text>\" | running <container:name|network:name>... | running --clear | show | check" >&2
    exit 2
}
refuse() { # one line on stderr, exit 1
    echo "$name_of_script: $*" >&2
    exit 1
}
show_safe() { printf '%s' "$1" | tr -c '[:print:]' '?'; }

# ---- arguments -------------------------------------------------------------------------------------------------------

[ "$#" -ge 1 ] || usage
cmd="$1"
shift
issue=""
text=""
entries=()
clear=0
case "$cmd" in
    init)
        if [ "$#" -gt 0 ]; then
            if ! { [ "$#" -eq 2 ] && [ "$1" = --issue ]; }; then usage; fi
            issue="$2"
            [[ "$issue" =~ ^[1-9][0-9]{0,8}$ ]] || {
                echo "$name_of_script: --issue needs a ticket number (digits, no leading zero): [$(show_safe "$issue")]" >&2
                exit 2
            }
        fi
        ;;
    done | next | decide)
        [ "$#" -eq 1 ] || usage
        text="$1"
        ;;
    running)
        [ "$#" -ge 1 ] || usage
        if [ "$1" = --clear ]; then
            [ "$#" -eq 1 ] || usage
            clear=1
        else
            entries=("$@")
        fi
        ;;
    show | check) [ "$#" -eq 0 ] || usage ;;
    *) usage ;;
esac

# ---- where ---------------------------------------------------------------------------------------------------------

top="$(git rev-parse --show-toplevel 2>/dev/null)" || refuse "not inside a git working tree"
top="$(cd -P -- "$top" 2>/dev/null && pwd -P)" || refuse "cannot resolve the working tree"
common="$(git rev-parse --git-common-dir 2>/dev/null)" || refuse "cannot find the repository"
common="$(cd -P -- "$common" 2>/dev/null && pwd -P)" || refuse "cannot find the repository"
main="${common%/.git}"
[ "$main" != "$common" ] || refuse "the repository has no main working copy next to $common"
case "$top" in
    "$main"/.claude/worktrees/?*) ;;
    *) refuse "$(show_safe "$top") is not a worktree under $main/.claude/worktrees/ (the main working copy keeps no note); work in a ticket worktree" ;;
esac
gitdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" || refuse "cannot find the worktree's git directory"
note="$top/.progress.md"
g() { git -C "$top" "$@"; }

if [ -L "$note" ]; then
    refuse "$note is a symlink: refusing to read or write through it; remove it"
fi

# ---- show and check (read only) -------------------------------------------------------------------------------------------

need_note() {
    [ -f "$note" ] || refuse "no progress note; run init"
}

section_lines() { # <name>: the lines of one section
    awk -v s="## $1" '$0 == s { on = 1; next } /^## / { on = 0 } on' "$note"
}

if [ "$cmd" = show ]; then
    need_note
    cat -- "$note"
    exit $?
fi

if [ "$cmd" = check ]; then
    need_note
    problems=0
    problem() {
        echo "$name_of_script: $*" >&2
        problems=$((problems + 1))
    }

    # the last Done entry: its line and, when the next line is the recorded subject, the subject
    last_entry="$(section_lines Done | awk '/^- / { e = $0; s = ""; want = 1; next } want && /^  commit: / { s = substr($0, 11); want = 0; next } { want = 0 } END { if (e != "") { print e; print s } }')"
    if [ -n "$last_entry" ]; then
        entry_line="$(sed -n 1p <<<"$last_entry")"
        entry_subject="$(sed -n 2p <<<"$last_entry")"
        re='^- [^ ]+ (HEAD )?([0-9a-f]{4,40})( \+ uncommitted)?: '
        if [[ "$entry_line" =~ $re ]]; then
            sha="${BASH_REMATCH[2]}"
            # commits only (a tag or branch named like the SHA must not count), read into variables first: a pipe into
            # grep -q ends early and git then dies of SIGPIPE, which pipefail turns into a failure
            revs="$(g rev-list HEAD 2>/dev/null)"
            subjects="$(g log --format=%s HEAD 2>/dev/null)"
            if grep -q -- "^$sha" <<<"$revs"; then
                :
            elif [ -n "$entry_subject" ] && grep -Fxq -- "$entry_subject" <<<"$subjects"; then
                echo "$name_of_script: note: $sha is no longer reachable (rebased, amended or merged), but a commit with the same message is on the branch"
            else
                problem "the last Done SHA $sha is not in the branch"
            fi
        else
            problem "the last Done entry carries no SHA: $(show_safe "$entry_line")"
        fi
    fi

    # Running: container:<name> and network:<name>; the note is data, a name that does not match is never passed on
    containers=()
    networks=()
    name_re='^[A-Za-z0-9._-]+$'
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        entry="${line#- }"
        kind="" nm=""
        if [ "$entry" != "$line" ] && [[ "$entry" =~ ^(container|network):(.*)$ ]]; then
            kind="${BASH_REMATCH[1]}"
            nm="${BASH_REMATCH[2]}"
        fi
        if [ -n "$kind" ] && [[ "$nm" =~ $name_re ]]; then
            if [ "$kind" = container ]; then containers+=("$nm"); else networks+=("$nm"); fi
        else
            problem "invalid Running entry (want container:<name> or network:<name>): $(show_safe "$line")"
        fi
    done < <(section_lines Running)

    if [ "${#containers[@]}" -gt 0 ]; then
        if listed="$(docker ps -a --format '{{.Names}}' 2>/dev/null)"; then
            for c in "${containers[@]}"; do
                grep -Fxq -- "$c" <<<"$listed" || problem "container:$c is in Running but not in docker ps -a"
            done
        else
            problem "cannot ask docker for the containers (docker ps -a failed)"
        fi
    fi
    if [ "${#networks[@]}" -gt 0 ]; then
        if listed="$(docker network ls --format '{{.Name}}' 2>/dev/null)"; then
            for c in "${networks[@]}"; do
                grep -Fxq -- "$c" <<<"$listed" || problem "network:$c is in Running but not in docker network ls"
            done
        else
            problem "cannot ask docker for the networks (docker network ls failed)"
        fi
    fi

    [ "$problems" -eq 0 ] || exit 1
    echo "progress note is current"
    exit 0
fi

# ---- writes: init, done, next, decide, running ------------------------------------------------------------------------------

lockfile="$gitdir/progress-sh.lock"
holding=0
tmp=""
cleanup() {
    [ -z "$tmp" ] || rm -f -- "$tmp"
    [ "$holding" -eq 1 ] && rm -f -- "$lockfile"
    return 0
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

try_create_lock() {
    (
        set -o noclobber
        echo "$$" >"$lockfile"
    ) 2>/dev/null
}
take_lock() {
    local tries="${PROGRESS_LOCK_TRIES:-100}" i owner empty=0
    if ! [[ "$tries" =~ ^[0-9]+$ ]] || [ "$tries" -lt 1 ]; then tries=100; fi
    [ -w "$gitdir" ] || refuse "cannot create the lock $lockfile ($gitdir is not writable); nothing was changed"
    for ((i = 0; i < tries; i++)); do
        if try_create_lock; then
            holding=1
            return 0
        fi
        # the create failed: the lock is held, or its holder has just released it. Nothing here refuses on a lock that
        # vanishes (it is only read; a read that fails is a lock that is gone, so try again within the bounded wait)
        if [ -L "$lockfile" ]; then
            refuse "$lockfile is a symlink; remove it (rm $lockfile) and run again"
        fi
        owner="$(cat -- "$lockfile" 2>/dev/null)" || {
            sleep 0.05
            continue
        }
        if [ -z "$owner" ]; then
            # a run may be between creating the file and writing its pid
            empty=$((empty + 1))
            [ "$empty" -lt 10 ] || refuse "the lock $lockfile is empty (a run was killed while creating it); if no progress.sh run is active, remove it (rm $lockfile) and run again"
        elif [[ ! "$owner" =~ ^[0-9]+$ ]] || { ! kill -0 "$owner" 2>/dev/null && [ "$(cat "$lockfile" 2>/dev/null || true)" = "$owner" ]; }; then
            refuse "$lockfile was left by a run that is gone; if no progress.sh run is active, remove it (rm $lockfile) and run again"
        else
            empty=0
        fi
        sleep 0.1
    done
    refuse "another progress.sh run holds $lockfile; nothing was changed"
}

if g ls-files --error-unmatch -- .progress.md >/dev/null 2>&1; then
    echo "$name_of_script: warning: .progress.md is tracked by git; untrack it (git rm --cached .progress.md) so it is never committed" >&2
fi

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# bullet <text>: "- first line", then the other lines indented, so no line of the text can start a heading or an entry
bullet() {
    local first=1 l
    while IFS= read -r l; do
        if [ "$first" -eq 1 ]; then
            printf -- '- %s\n' "$l"
            first=0
        else
            printf '  %s\n' "$l"
        fi
    done <<<"$1"
}

# clean_text <text>: sets $body to the text cleaned, or refuses when nothing is left of it (not in a subshell: refuse must exit)
clean_text() {
    body="$(text_clean "$1")"
    [ -n "${body//[[:space:]]/}" ] || refuse "the text is empty (nothing is left after removing control characters and blanks); nothing was written"
}

# write_note <render-function>: under the lock, a temp file in the worktree root, then a rename over the note
write_note() {
    take_lock
    "$1" || exit 1
    tmp="$(mktemp -- "$top/.progress.md.XXXXXX" 2>/dev/null)" || refuse "cannot write in $top; the note is unchanged"
    if ! "$2" >"$tmp"; then
        refuse "cannot write the note ($tmp); the old note is unchanged"
    fi
    if ! mv -f -- "$tmp" "$note"; then
        refuse "cannot replace $note; the old note is unchanged"
    fi
    tmp=""
}

# pre-checks run under the lock (what may have changed while waiting)
pre_init() {
    [ ! -e "$note" ] || refuse "$note already exists; it is never overwritten"
}
pre_edit() {
    [ ! -L "$note" ] || refuse "$note is a symlink: refusing to write through it"
    need_note
}

# edit_section <append|replace> <section> <block>: the note with the block added to or put in place of a section's lines
edit_section() {
    BLOCK="$3" awk -v mode="$1" -v sec="$2" '
        BEGIN { block = ENVIRON["BLOCK"] }
        /^## / {
            if (insec && mode == "append" && block != "") print block
            insec = ($0 == "## " sec)
            print
            if (insec && mode == "replace" && block != "") print block
            next
        }
        insec && mode == "replace" { next }
        { print }
        END { if (insec && mode == "append" && block != "") print block }
    ' "$note"
}

case "$cmd" in
    init)
        [ ! -e "$note" ] || refuse "$note already exists; it is never overwritten"
        branch="$(g symbolic-ref --quiet --short HEAD 2>/dev/null)" || refuse "detached HEAD: a ticket worktree is on its branch; check the branch out first"
        branch_shown="$(text_line "$branch")" || refuse "the branch name holds a newline"
        if [ -z "$issue" ]; then
            if [[ "$branch" =~ (^|/)([1-9][0-9]{0,8})(-|/|$) ]]; then
                issue="${BASH_REMATCH[2]}"
            else
                refuse "the branch $branch_shown has no issue number; run init --issue <n>"
            fi
        fi
        render() {
            printf '# Progress note\nTicket: #%s\nBranch: %s\n## Done\n## Next\n## Decisions\n## Running\n' "$issue" "$branch_shown"
        }
        write_note pre_init render
        echo "wrote $note"
        ;;
    done)
        clean_text "$text"
        sha="$(g rev-parse --short HEAD 2>/dev/null)" || refuse "no commit yet: nothing to record a SHA for"
        subject="$(g log -1 --format=%s HEAD 2>/dev/null | head -1)"
        subject="$(text_clean "$subject")"
        stamp="$(now)"
        if [ -n "$(g status --porcelain --untracked-files=normal 2>/dev/null)" ]; then
            head_part="HEAD $sha + uncommitted"
        else
            head_part="$sha"
        fi
        first="$(sed -n 1p <<<"$body")"
        rest="$(sed -n '2,$p' <<<"$body")"
        block="- $stamp $head_part: $first"$'\n'"  commit: $subject"
        if [ -n "$rest" ]; then
            while IFS= read -r l; do block+=$'\n'"  $l"; done <<<"$rest"
        fi
        render() { edit_section append Done "$block"; }
        write_note pre_edit render
        echo "recorded in Done"
        ;;
    next | decide)
        clean_text "$text"
        sec="Next"
        [ "$cmd" = decide ] && sec="Decisions"
        block="$(bullet "$body")"
        render() { edit_section replace "$sec" "$block"; }
        write_note pre_edit render
        echo "$sec replaced"
        ;;
    running)
        block=""
        if [ "$clear" -eq 0 ]; then
            name_re='^(container|network):[A-Za-z0-9._-]+$'
            for e in "${entries[@]}"; do
                [[ "$e" =~ $name_re ]] || refuse "[$(show_safe "$e")] is not container:<name> or network:<name> (letters, digits and . _ - in the name); nothing was written"
                block+="- $e"$'\n'
            done
            block="${block%$'\n'}"
        fi
        render() { edit_section replace Running "$block"; }
        write_note pre_edit render
        echo "Running replaced"
        ;;
esac
