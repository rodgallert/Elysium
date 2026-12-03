#!/usr/bin/env bash
# Creates and removes a ticket's git worktree under .claude/worktrees/ (.claude/skills/ticket-flow/SKILL.md, Docs/workflow.md
# "Branches"): a worktree always lands there, `rm` never discards work that isn't pushed or committed, and a repeat run is harmless.
#
# Usage: tools/wt.sh add [--new] <branch>
#        tools/wt.sh rm <branch> [--force]
#        tools/wt.sh review add <pr> <sha> [--as <label>]
#        tools/wt.sh review rm <pr> [--as <label>]
#        tools/wt.sh review prune
# Exit codes: 0 done or nothing to do, 1 refused or failed (the last line says why), 2 usage (a bad branch name or arguments).
# Local git only: no network and no gh call (the unpushed check reads the remote-tracking refs present locally; run
# git fetch first for a current answer). Needs git 2.31 or newer and bash.
#
# add <branch>        .claude/worktrees/<branch with / replaced by -> on that branch (a local branch, or one that exists
#                     only as origin/<branch>, which becomes a local branch tracking it), and prints its absolute path.
#                     --new makes the branch from origin/main (no upstream) instead. A second run prints "already exists:
#                     <path>" and changes nothing. It works from the main copy or from inside any worktree: the repository
#                     root comes from git's common directory, so worktrees never nest.
# rm <branch>         removes that worktree only when it is clean: no uncommitted or untracked files (ignored files don't
#                     count), no commits outside every remote-tracking ref, not locked, not in detached HEAD, and not the
#                     caller's current directory. --force removes a dirty, unpushed or detached one; it never removes a
#                     locked one, the current directory, or anything the path rules below refuse. No worktree: "nothing to
#                     remove", exit 0.
#
# review add <pr> <sha>  a detached checkout of the PR's commit <sha> (a full, lower-case 40-character id equal to the
#                     head of refs/pull/<pr>/head, fetched once) at <root>/elysium-review-<pr>-<sha7>[-<label>], where <root> is
#                     ${XDG_CACHE_HOME:-$HOME/.cache}/elysium-reviews: always outside the repository, so a PR's own .claude/ and
#                     CLAUDE.md never become project configuration. Prints the path. The root (mode 700, no symlink in its path,
#                     owned by you) is checked on every run and never repaired silently. Git runs with hooks, fsmonitor, file
#                     transports, filters and submodules switched off. A marker file next to the checkout records its time.
# --as <label>        (^[a-z]{1,16}$) gives the checkout its own name, so a code and a security review of one commit don't share one.
# review rm <pr>      removes every review checkout of that PR (only the one with the label given to --as), its worktree registrations and the fetched ref
#                     refs/elysium-review/pr-<pr> once none is left, uncommitted files included.
# review prune        removes review checkouts whose marker is older than 7 days, unless a lock is held or the marker's pid is alive.
#
# Path rules for rm: it removes only a registered worktree of this repository whose real path (symlinks resolved with
# cd -P and pwd -P) is inside <repo root>/.claude/worktrees/ and is not the main working copy; it never follows a symlink
# while deleting. A refusal prints the resolved path and the directory it must be under.
set -uo pipefail
export LC_ALL=C
unset CDPATH

name_of_script=wt.sh
usage() {
    echo "Usage: $name_of_script add [--new] <branch> | rm <branch> [--force] | review add <pr> <sha> [--as <label>] | review rm <pr> [--as <label>] | review prune" >&2
    exit 2
}
# show <text>: the text with anything unprintable replaced, safe for one line of output
show() { printf '%s' "$1" | tr -c '[:print:]' '?'; }
refuse() { # one line on stderr, exit 1
    echo "$name_of_script: $*" >&2
    exit 1
}
bad_name() { # one line on stderr, exit 2
    echo "$name_of_script: [$(show "$1")] is not a valid branch name: $2" >&2
    exit 2
}
plural() { # <n> <singular>: "1 file", "3 files"
    if [ "$1" -eq 1 ]; then printf '%s %s' "$1" "$2"; else printf '%s %ss' "$1" "$2"; fi
}
phys() { (cd -P -- "$1" 2>/dev/null && pwd -P); }

# ---- arguments -------------------------------------------------------------------------------------------------------

[ "$#" -ge 1 ] || usage
cmd="$1"
shift
rmode="" rpr="" rsha="" rlabel="" rsuffix=""
# parse_review <args>: review add <pr> <sha> [--as <label>] | review rm <pr> [--as <label>] | review prune
parse_review() {
    local -a pos=()
    rmode="${1:-}"
    [ "$#" -ge 1 ] || usage
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --as)
                [ "$rmode" = add ] || [ "$rmode" = rm ] || usage
                [ "$#" -ge 2 ] || usage
                [ -z "$rsuffix" ] || usage
                rlabel="$2"
                if ! [[ "$rlabel" =~ ^[a-z]{1,16}$ ]]; then
                    echo "$name_of_script: [$(show "$rlabel")] is not a valid label (1 to 16 lower-case letters)" >&2
                    exit 2
                fi
                rsuffix="-$rlabel"
                shift 2
                ;;
            -?*) usage ;;
            *)
                pos+=("$1")
                shift
                ;;
        esac
    done
    set -- "${pos[@]+"${pos[@]}"}"
    case "$rmode" in
        add) [ "$#" -eq 2 ] || usage ;;
        rm) [ "$#" -eq 1 ] || usage ;;
        prune) [ "$#" -eq 0 ] || usage ;;
        *) usage ;;
    esac
    [ "$#" -ge 1 ] || return 0
    rpr="$1"
    if ! [[ "$rpr" =~ ^[1-9][0-9]{0,6}$ ]]; then
        echo "$name_of_script: [$(show "$rpr")] is not a valid PR number (1 to 9999999, no leading zero)" >&2
        exit 2
    fi
    [ "$#" -ge 2 ] || return 0
    rsha="$2"
    if ! [[ "$rsha" =~ ^[0-9a-f]{40}$ ]]; then
        echo "$name_of_script: [$(show "$rsha")] is not a full commit id (40 lower-case hex characters)" >&2
        exit 2
    fi
}

if [ "$cmd" = review ]; then
    parse_review "$@"
    branch="review"
    name="review"
    [ -z "$rpr" ] || name="review-$rpr"
else
    new=0
    force=0
    branch=""
    npos=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --)
                shift
                while [ "$#" -gt 0 ]; do
                    branch="$1"
                    npos=$((npos + 1))
                    shift
                done
                break
                ;;
            --new)
                [ "$cmd" = add ] || usage
                new=1
                ;;
            --force)
                [ "$cmd" = rm ] || usage
                force=1
                ;;
            -?*)
                # a leading dash: an option this command doesn't have, or a branch that could be read as one
                usage
                ;;
            *)
                branch="$1"
                npos=$((npos + 1))
                ;;
        esac
        shift
    done
    case "$cmd" in
        add | rm) ;;
        *) usage ;;
    esac
    [ "$npos" -eq 1 ] || usage

    # valid_branch <name>: letters, digits and . _ / - only, starting with a letter, digit or _, no "..", "//", trailing "/", ".lock"
    # ending, or component starting with "."; git's own rules (check-ref-format) apply on top
    valid_branch() {
        local b="$1"
        [ -n "$b" ] || return 1
        [[ "$b" =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] || return 1
        [[ "$b" != *..* && "$b" != *//* && "$b" != */ && "$b" != *.lock && "$b" != */.* ]]
    }
    valid_branch "$branch" || bad_name "$branch" "use letters, digits and . _ / - (no spaces, \"..\", leading dash or dot, trailing slash)"
    git check-ref-format "refs/heads/$branch" 2>/dev/null || bad_name "$branch" "git refuses it (git check-ref-format)"
    name="${branch//\//-}"
fi

# ---- the repository --------------------------------------------------------------------------------------------------

# git's own environment (GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, ... as set inside a hook) would point every git call at
# another repository or at the main copy instead of the worktree it is about
# shellcheck disable=SC2046 # the list of names is meant to split
unset $(git rev-parse --local-env-vars 2>/dev/null)

common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || refuse "$(show "$branch"): not in a git repository"
common=$(phys "$common") || refuse "$(show "$branch"): cannot read the repository's git directory"
[ "${common##*/}" = .git ] || refuse "$(show "$branch"): the main working copy was not found (a bare repository has none)"
root="${common%/.git}"
[ -n "$root" ] || refuse "$(show "$branch"): the main working copy was not found"
wtroot="$root/.claude/worktrees"
path="$wtroot/$name"
note_remote="note: unpushed commits are judged by the remote-tracking refs present locally (nothing was fetched)"

gitr() { git -C "$root" "$@"; }

# the registered worktrees: WT_PATH, WT_BRANCH (full ref or empty), WT_DETACHED, WT_LOCKED, index 0 is the main working copy
WT_PATH=()
WT_BRANCH=()
WT_DETACHED=()
WT_LOCKED=()
load_worktrees() {
    local field i=-1
    WT_PATH=()
    WT_BRANCH=()
    WT_DETACHED=()
    WT_LOCKED=()
    while IFS= read -r -d '' field; do
        case "$field" in
            worktree\ *)
                i=$((i + 1))
                WT_PATH[i]="${field#worktree }"
                WT_BRANCH[i]=""
                WT_DETACHED[i]=0
                WT_LOCKED[i]=0
                ;;
            branch\ *) [ "$i" -ge 0 ] && WT_BRANCH[i]="${field#branch }" ;;
            detached) [ "$i" -ge 0 ] && WT_DETACHED[i]=1 ;;
            locked*) [ "$i" -ge 0 ] && WT_LOCKED[i]=1 ;;
        esac
    done < <(gitr worktree list --porcelain -z 2>/dev/null)
}
find_by_branch() { # sets IDX (-1 when none)
    local i
    IDX=-1
    for ((i = 0; i < ${#WT_PATH[@]}; i++)); do
        if [ "${WT_BRANCH[i]}" = "refs/heads/$1" ]; then
            IDX=$i
            return 0
        fi
    done
    return 1
}
find_by_path() {
    local i
    IDX=-1
    for ((i = 0; i < ${#WT_PATH[@]}; i++)); do
        if [ "${WT_PATH[i]}" = "$1" ]; then
            IDX=$i
            return 0
        fi
    done
    return 1
}
exists() { [ -e "$1" ] || [ -L "$1" ]; }

load_worktrees
[ "${#WT_PATH[@]}" -ge 1 ] || refuse "$(show "$branch"): cannot list the repository's worktrees"

# take_lock: one add or rm at a time per worktree name, so two runs never both pass the checks (and both report a removal, or
# one clean up the other's checkout). The lock is one file per name, shared by add and rm, in git's own directory, holding the
# owner's pid; it is created by the shell with noclobber (an exclusive create; mkdir is not exclusive under every coreutils).
# A lock whose owner is gone is never taken over (two runs could both take it): it is refused by name, and whoever runs this
# removes it
lockfile="$common/wt-sh.$name.lock"
holding=0
release_lock() {
    [ -z "$LOCK_TMP" ] || rm -f -- "$LOCK_TMP"
    [ "$holding" -eq 1 ] && rm -f -- "$lockfile"
    return 0
}
# create_lock_at <path>: creates the lock exclusively and without ever following a link: the pid goes to a temporary file made by
# mktemp in the same directory, which is hard-linked to the lock path (ln -T fails when anything is there, a symlink, a FIFO or a
# file, and never writes through it; the shell's noclobber would open a symlink's non-regular target, /dev/null or a FIFO, and
# use it)
LOCK_TMP=""
create_lock_at() {
    local ok=1
    # mktemp creates it exclusively under a random name and never follows a link; the EXIT trap removes it if the run is killed
    LOCK_TMP=$(mktemp -- "$1.XXXXXX" 2>/dev/null) || { LOCK_TMP=""; return 1; }
    if ! echo "$$" >"$LOCK_TMP" 2>/dev/null; then
        rm -f -- "$LOCK_TMP"
        LOCK_TMP=""
        return 1
    fi
    ln -T -- "$LOCK_TMP" "$1" 2>/dev/null || ok=0
    rm -f -- "$LOCK_TMP"
    LOCK_TMP=""
    [ "$ok" -eq 1 ]
}
try_create_lock() { create_lock_at "$lockfile"; }

# check_lock_kind <path> <shown>: refuses a lock that is a symlink or any other file that is not a regular one, before it is read
# (a FIFO would block the read for good); a lock that is gone passes
check_lock_kind() {
    local kind
    # one lstat, so a lock released between two tests is not taken for a file of another kind
    kind=$(find "$1" -maxdepth 0 -printf '%y' 2>/dev/null)
    case "$kind" in
        "" | f) ;;
        l) refuse "$2: $1 is a symlink; remove it (rm $1) and run again" ;;
        *) refuse "$2: $1 is not a regular file; remove it (rm $1) and run again" ;;
    esac
}
take_lock() {
    local i owner empty=0 unreadable=0 shown_branch
    shown_branch=$(show "$branch")
    # the directory is checked before the first try: a refusal for it is never the answer to a lock that came and went
    [ -w "$common" ] || refuse "$shown_branch: cannot create the lock $lockfile ($common is not writable); nothing was changed"
    for i in $(seq 1 100); do
        if try_create_lock; then
            holding=1
            return 0
        fi
        # the create failed: the lock is held, or its holder has just released it. A lock that is gone now is the second case:
        # try again within the bounded wait, never refuse for it
        check_lock_kind "$lockfile" "$shown_branch"
        if ! owner=$(cat -- "$lockfile" 2>/dev/null); then
            empty=0
            unreadable=0
            if [ -e "$lockfile" ] && [ ! -r "$lockfile" ]; then unreadable=1; fi
            sleep 0.1
            continue
        fi
        unreadable=0
        if [ -z "$owner" ]; then
            # a run may be between creating the file and writing its pid: allow a moment
            empty=$((empty + 1))
            if [ "$empty" -ge 10 ]; then
                refuse "$shown_branch: the lock $lockfile is empty (a run was killed while creating it); if no wt.sh run is active, remove it (rm $lockfile) and run again"
            fi
        elif ! kill -0 "$owner" 2>/dev/null && [ "$(cat -- "$lockfile" 2>/dev/null || true)" = "$owner" ]; then
            # an owner that finished releases the lock before it exits, so only a lock still there with the same owner, seen after
            # the owner is gone, was left behind
            refuse "$shown_branch: $lockfile was left by a run that is gone (or that you cannot signal); if no wt.sh run is active, remove it (rm $lockfile) and run again"
        else
            empty=0
        fi
        sleep 0.1
    done
    # a lock that is still there and still unreadable is not a holder that came and went: say so
    if [ "$unreadable" -eq 1 ]; then
        refuse "$shown_branch: the lock $lockfile cannot be read; if no wt.sh run is active, remove it (rm $lockfile) and run again"
    fi
    refuse "$shown_branch: another wt.sh run holds $lockfile"
}

# ---- add -------------------------------------------------------------------------------------------------------------

claimed=0
finished=0
made_parent=0
cleanup_add() {
    [ "$claimed" -eq 1 ] && [ "$finished" -eq 0 ] || return 0
    # only the directory this run made, and only while it is still a plain directory at its own path
    if [ -d "$path" ] && [ ! -L "$path" ] && [ "$(phys "$path")" = "$path" ]; then
        if find_by_path "$path" 2>/dev/null; then
            gitr worktree remove --force -- "$path" >/dev/null 2>&1
        fi
        [ ! -d "$path" ] || rm -rf -- "$path"
    fi
    if [ "$made_parent" -eq 1 ]; then rmdir "$wtroot" 2>/dev/null; fi
    return 0
}
finish_add() {
    cleanup_add
    release_lock
}

# check_parents <shown>: the directory worktrees live in must really be inside the repository (add and rm both): no symlinked
# .claude or .claude/worktrees, so the literal <root>/.claude/worktrees/ is also the real one
check_parents() {
    local p real
    for p in "$root/.claude" "$wtroot"; do
        if exists "$p"; then
            real=$(phys "$p") || refuse "$1: $p cannot be resolved"
            [ "$real" = "$p" ] || refuse "$1: $p resolves to $real, which is not the directory it must be (a real directory under $root); nothing was changed"
        fi
    done
}

do_add() {
    local b="$branch" shown other
    shown=$(show "$b")
    [ "${#path}" -le 255 ] || refuse "$shown: the path would be ${#path} characters, over the limit of 255: $path"
    check_parents "$shown"
    take_lock
    load_worktrees

    if find_by_path "$path"; then
        if [ "${WT_BRANCH[IDX]}" = "refs/heads/$b" ]; then
            echo "already exists: $path"
            exit 0
        fi
        other="${WT_BRANCH[IDX]#refs/heads/}"
        refuse "$shown: $path is already the worktree of ${other:-a detached HEAD}"
    fi
    if find_by_branch "$b"; then
        other="${WT_PATH[IDX]}"
        [ "$IDX" -ne 0 ] || other="$other (the main working copy)"
        refuse "$shown: already checked out in $other"
    fi
    exists "$path" && refuse "$shown: $path already exists"

    local have_local=0 have_remote=0
    gitr show-ref --verify --quiet "refs/heads/$b" && have_local=1
    gitr show-ref --verify --quiet "refs/remotes/origin/$b" && have_remote=1
    local args
    if [ "$new" -eq 1 ]; then
        if [ "$have_local" -eq 1 ] || [ "$have_remote" -eq 1 ]; then refuse "$shown: the branch already exists, so --new cannot create it (drop --new to check it out)"; fi
        gitr show-ref --verify --quiet refs/remotes/origin/main || refuse "$shown: origin/main not found: run git fetch origin first"
        args=(worktree add --no-track -b "$b" -- "$path" refs/remotes/origin/main)
    elif [ "$have_local" -eq 1 ]; then
        # git reads a bare name as a tag before a branch, so a tag of the same name would be checked out in its place
        if gitr show-ref --verify --quiet "refs/tags/$b"; then refuse "$shown: a tag named $shown exists, so git cannot tell it from the branch; delete or rename the tag"; fi
        args=(worktree add -- "$path" "$b")
    elif [ "$have_remote" -eq 1 ]; then
        args=(worktree add --track -b "$b" -- "$path" "refs/remotes/origin/$b")
    else
        refuse "$shown: the branch does not exist (locally or as origin/$shown); use --new to create it from origin/main"
    fi

    [ -d "$wtroot" ] || made_parent=1
    mkdir -p -- "$wtroot" || refuse "$shown: cannot create $wtroot"
    if ! mkdir -- "$path" 2>/dev/null; then
        # another run claimed the path first: if it already registered it for this branch, that is the answer
        load_worktrees
        if find_by_path "$path" && [ "${WT_BRANCH[IDX]}" = "refs/heads/$b" ]; then
            echo "already exists: $path"
            exit 0
        fi
        refuse "$shown: $path already exists (another run may be creating it)"
    fi
    claimed=1
    local msg
    if ! msg=$(gitr "${args[@]}" 2>&1); then
        msg=$(show "$(printf '%s\n' "$msg" | tail -n 1)")
        refuse "$shown: git worktree add failed: $msg"
    fi
    finished=1
    printf '%s\n' "$path"
    exit 0
}

# ---- rm --------------------------------------------------------------------------------------------------------------

# settled <path>: waits a moment for a concurrent run's removal to finish; true when the worktree is gone for good
settled() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        load_worktrees
        if ! find_by_path "$1" && [ ! -e "$1" ] && [ ! -L "$1" ]; then
            return 0
        fi
        sleep 0.2
    done
    return 1
}

# lexnorm <absolute path>: the path with . and .. components collapsed lexically (the target may no longer exist)
lexnorm() {
    local part parts out=()
    IFS=/ read -ra parts <<<"$1"
    for part in "${parts[@]}"; do
        case "$part" in
            "" | .) ;;
            ..) [ "${#out[@]}" -eq 0 ] || unset 'out[${#out[@]}-1]' ;;
            *) out+=("$part") ;;
        esac
    done
    if [ "${#out[@]}" -eq 0 ]; then echo /; else printf '/%s' "${out[@]}"; echo; fi
}

# admin_of <path>: prints git's administrative directory of exactly this worktree, found by the gitdir file inside it (an
# absolute path, or one relative to that directory when worktree.useRelativePaths is on); false when there is none
admin_of() {
    local d g
    for d in "$common"/worktrees/*/; do
        d="${d%/}"
        if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
        [ -f "$d/gitdir" ] || continue
        g=$(<"$d/gitdir")
        case "$g" in
            /*) ;;
            *) g="$d/$g" ;;
        esac
        if [ "$(lexnorm "$g")" = "$1/.git" ]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

# drop_registration <path>: removes the git bookkeeping of exactly this worktree (no git worktree prune, which would touch
# other entries too); true when it found and removed it
drop_registration() {
    local d
    d=$(admin_of "$1") || return 1
    rm -rf -- "$d"
}

do_rm() {
    local b="$branch" shown real cwd p problems n up msg
    shown=$(show "$b")
    check_parents "$shown"
    take_lock
    load_worktrees

    # a path that is, or passes through, a symlink is never ours to delete
    if exists "$path"; then
        real=$(phys "$path") || real="(it cannot be resolved)"
        if [ "$real" != "$path" ]; then
            refuse "$shown: $path resolves to $real, which is not a plain directory under $wtroot; nothing was deleted"
        fi
    fi

    if ! find_by_branch "$b"; then
        if ! find_by_path "$path"; then
            if exists "$path"; then
                refuse "$shown: $path is not a registered worktree of this repository (git no longer lists it; a removal that failed half way leaves such a directory: delete it by hand if you are sure), so it is not ours to delete (it must be under $wtroot)"
            fi
            echo "nothing to remove: $shown has no worktree"
            exit 0
        fi
    fi
    p="${WT_PATH[IDX]}"
    if [ "$IDX" -eq 0 ] || [ "$p" = "$root" ]; then
        refuse "$shown: $p is the main working copy, never removed"
    fi
    if [ ! -d "$p" ]; then
        if settled "$p"; then
            echo "nothing to remove: $shown has no worktree"
            exit 0
        fi
        msg=$(admin_of "$p") || msg="its entry under $common/worktrees"
        refuse "$shown: registered at $p but its directory is missing; delete git's entry for it ($msg) to clear it"
    fi
    real=$(phys "$p") || refuse "$shown: $p cannot be resolved"
    # the registered path itself must be a plain directory (no symlink in it) under the literal <root>/.claude/worktrees/
    if [ "$real" != "$p" ]; then
        refuse "$shown: $p resolves to $real, which is not a plain directory under $wtroot; nothing was deleted"
    fi
    case "$p" in
        "$wtroot"/?*) ;;
        *) refuse "$shown: $p is not inside $wtroot; nothing was deleted" ;;
    esac
    [ "$real" != "$root" ] || refuse "$shown: $real is the main working copy, never removed"

    cwd=$(pwd -P)
    case "$cwd/" in
        "$real"/*) refuse "$shown: $real is the current directory (or contains it); leave it first" ;;
    esac
    if [ "${WT_LOCKED[IDX]}" -eq 1 ]; then
        refuse "$shown: $real is locked (git worktree unlock first); not removed, even with --force"
    fi

    problems=""
    if [ "${WT_DETACHED[IDX]}" -eq 1 ]; then
        problems="detached HEAD"
    fi
    if ! n=$(git -C "$real" status --porcelain -z --no-renames --untracked-files=all 2>/dev/null | tr -cd '\0' | wc -c); then
        settled "$p" && { echo "nothing to remove: $shown has no worktree"; exit 0; }
        refuse "$shown: could not read the status of $real; not removed"
    fi
    n=$((n + 0))
    if [ "$n" -gt 0 ]; then
        problems="${problems:+$problems, }$(plural "$n" "uncommitted file")"
    fi
    if ! up=$(git -C "$real" rev-list --count HEAD --not --remotes 2>/dev/null); then
        settled "$p" && { echo "nothing to remove: $shown has no worktree"; exit 0; }
        refuse "$shown: could not count the unpushed commits of $real; not removed"
    fi
    up=$((up + 0))
    if [ "$up" -gt 0 ]; then
        problems="${problems:+$problems, }$(plural "$up" "unpushed commit")"
    fi
    if [ -n "$problems" ] && [ "$force" -eq 0 ]; then
        echo "$name_of_script: $shown: not removed ($real): $problems (--force removes it anyway)" >&2
        echo "$note_remote" >&2
        exit 1
    fi

    local rargs=(worktree remove)
    [ "$force" -eq 1 ] && rargs+=(--force)
    if msg=$(gitr "${rargs[@]}" -- "$real" 2>&1); then
        echo "removed: $real"
        echo "$note_remote"
        exit 0
    fi
    # git failed: another run may have removed it, or the deletion stopped half way
    if settled "$p"; then
        echo "nothing to remove: $shown has no worktree"
        exit 0
    fi
    msg=$(show "$(printf '%s\n' "$msg" | tail -n 1)")
    if find_by_path "$p"; then
        # still registered: with its directory gone the stale entry is cleared (only this one), otherwise it is left as it was
        if [ ! -e "$p" ]; then
            drop_registration "$p" && msg="$msg (the stale registration was cleared)"
        else
            msg="$msg (the worktree is still registered)"
        fi
        refuse "$shown: git worktree remove failed: $msg"
    fi
    # git dropped the registration but could not delete everything: finish it here (never through a symlink), or say what is left
    if [ -d "$real" ] && [ ! -L "$real" ] && [ "$(phys "$real")" = "$real" ]; then
        # find does not follow symlinks; every directory gets owner access first, so a read-only one does not stop the deletion
        find "$real" -type d -exec chmod u+rwx {} \; 2>/dev/null
        if rm -rf -- "$real" 2>/dev/null && [ ! -e "$real" ]; then
            echo "removed: $real"
            echo "$note_remote"
            exit 0
        fi
    fi
    if [ -e "$real" ]; then
        refuse "$shown: git worktree remove failed: $msg; git no longer lists the worktree, but $real still holds files: delete it by hand"
    fi
    refuse "$shown: git worktree remove failed: $msg"
}

# ---- review checkouts (#129) -----------------------------------------------------------------------------------------------

# check_review_root <create>: sets RROOT, the review root ${XDG_CACHE_HOME:-$HOME/.cache}/elysium-reviews, after checking it:
# an absolute path with no symlink in it, outside the repository, a plain directory owned by the caller with mode 0700 (never
# repaired silently). With create=1 a missing root is made (mode 700); with create=0 a missing root returns 1 (nothing there).
RROOT=""
check_review_root() {
    local base comp acc="" real
    local -a parts
    if [ -n "${XDG_CACHE_HOME:-}" ]; then
        base="$XDG_CACHE_HOME"
    elif [ -n "${HOME:-}" ]; then
        base="$HOME/.cache"
    else
        refuse "review: HOME is not set, so there is no default cache directory: set XDG_CACHE_HOME to an absolute directory; nothing was changed"
    fi
    case "$base" in
        /*) ;;
        *) refuse "review: the cache directory [$(show "$base")] is not an absolute path (XDG_CACHE_HOME, or HOME when it is unset, must be absolute); nothing was changed" ;;
    esac
    while [ "${#base}" -gt 1 ] && [ "${base%/}" != "$base" ]; do base="${base%/}"; done
    [ "$base" != / ] || base=""
    RROOT="$base/elysium-reviews"
    IFS=/ read -ra parts <<<"$RROOT"
    for comp in "${parts[@]}"; do
        case "$comp" in
            "") continue ;;
            . | ..) refuse "review: $(show "$RROOT") has a . or .. component; use a plain absolute path (XDG_CACHE_HOME); nothing was changed" ;;
        esac
        acc="$acc/$comp"
        if [ -L "$acc" ]; then
            refuse "review: $(show "$acc") is a symlink, so the review root $(show "$RROOT") is not used (XDG_CACHE_HOME); nothing was changed"
        fi
    done
    case "$RROOT/" in
        "$root"/* | "$common"/*) refuse "review: the review root $(show "$RROOT") lies inside the repository $root; review checkouts must be outside it (set XDG_CACHE_HOME); nothing was changed" ;;
    esac
    if ! exists "$RROOT"; then
        [ "$1" -eq 1 ] || return 1
        mkdir -p -- "$base" || refuse "review: cannot create $(show "$base")"
        mkdir -m 700 -- "$RROOT" 2>/dev/null || [ -d "$RROOT" ] || refuse "review: cannot create the review root $(show "$RROOT")"
    fi
    if [ ! -d "$RROOT" ] || [ -L "$RROOT" ]; then refuse "review: $(show "$RROOT") is not a plain directory; nothing was changed"; fi
    real=$(phys "$RROOT") || refuse "review: $(show "$RROOT") cannot be resolved"
    [ "$real" = "$RROOT" ] || refuse "review: $(show "$RROOT") resolves to $(show "$real"), which is not the directory it must be; nothing was changed"
    if [ -z "$(find "$RROOT" -maxdepth 0 -user "$(id -u)" -perm 0700 2>/dev/null)" ]; then
        refuse "review: the review root $(show "$RROOT") is not owned by you with mode 0700; it was not changed: fix it by hand (chmod 700) or remove it"
    fi
    return 0
}

# the lock of the whole review root, taken before any per-name lock. It is created exclusively (noclobber) and holds the owner's
# pid. The directory's writability is checked first; after that a failed create followed by a read that finds no file (or can't
# read one) means the holder just released it, and the loop simply tries again within the bounded wait. A lock whose owner is
# gone is never taken over.
rholding=0
release_review_lock() {
    [ -z "$LOCK_TMP" ] || rm -f -- "$LOCK_TMP"
    [ "$rholding" -eq 1 ] && rm -f -- "$RROOT/review.lock"
    rholding=0
    return 0
}
take_review_lock() {
    local i owner empty=0 unreadable=0 lock="$RROOT/review.lock"
    [ -w "$RROOT" ] || refuse "review: cannot create the lock $lock ($RROOT is not writable); nothing was changed"
    for i in $(seq 1 100); do
        if create_lock_at "$lock"; then
            rholding=1
            return 0
        fi
        # as take_lock: a lock that is gone is retried within the wait, never refused for
        check_lock_kind "$lock" review
        if ! owner=$(cat -- "$lock" 2>/dev/null); then
            empty=0
            unreadable=0
            if [ -e "$lock" ] && [ ! -r "$lock" ]; then unreadable=1; fi
            sleep 0.1
            continue
        fi
        unreadable=0
        if [ -z "$owner" ]; then
            empty=$((empty + 1))
            [ "$empty" -lt 10 ] || refuse "review: the lock $lock is empty (a run was killed while creating it); if no wt.sh run is active, remove it (rm $lock) and run again"
        elif ! kill -0 "$owner" 2>/dev/null && [ "$(cat -- "$lock" 2>/dev/null || true)" = "$owner" ]; then
            refuse "review: $lock was left by a run that is gone (or that you cannot signal); if no wt.sh run is active, remove it (rm $lock) and run again"
        else
            empty=0
        fi
        sleep 0.1
    done
    if [ "$unreadable" -eq 1 ]; then
        refuse "review: the lock $lock cannot be read; if no wt.sh run is active, remove it (rm $lock) and run again"
    fi
    refuse "review: another wt.sh run holds $lock"
}

rdir="" rclaimed=0 rfinished=0
finish_review() {
    if [ "$rclaimed" -eq 1 ] && [ "$rfinished" -eq 0 ] && [ -d "$rdir" ] && [ ! -L "$rdir" ] && [ "$(phys "$rdir")" = "$rdir" ]; then
        if find_by_path "$rdir" 2>/dev/null; then gitr worktree remove --force -- "$rdir" >/dev/null 2>&1; fi
        [ ! -d "$rdir" ] || rm -rf -- "$rdir"
        rm -f -- "$rdir.marker"
    fi
    release_lock
    release_review_lock
}

# review_name_ok <path>: a review checkout name under the root (for this PR when given): elysium-review-<pr>-<sha7>
review_name_ok() { [[ "${1##*/}" =~ ^elysium-review-([1-9][0-9]{0,6})-[0-9a-f]{7}(-[a-z]{1,16})?$ ]]; }

do_review_add() {
    local msg head dir="$RROOT/elysium-review-$rpr-${rsha:0:7}$rsuffix"
    local -a cfg
    exists "$dir" && refuse "review $rpr: the checkout $dir already exists (review rm $rpr${rsuffix:+ --as $rlabel} removes it${rsuffix:+, and only it})"
    msg=$(gitr fetch -q --no-tags --no-recurse-submodules origin "+refs/pull/$rpr/head:refs/elysium-review/pr-$rpr" 2>&1) ||
        refuse "review $rpr: cannot fetch refs/pull/$rpr/head from origin: $(show "$(printf '%s\n' "$msg" | tail -n 1)"); nothing was created"
    head=$(gitr rev-parse --verify -q "refs/elysium-review/pr-$rpr^{commit}") || refuse "review $rpr: the fetched head of the PR cannot be read"
    # only the head the fetch just returned is accepted (a PR that moved on gets a refusal naming its new head)
    [ "$rsha" = "$head" ] || refuse "review $rpr: $rsha is not the head of PR #$rpr; its current head is $head; nothing was created"

    # nothing runs from the checkout or its tree: no hooks, fsmonitor, file transport, smudge/process filters or submodule update
    cfg=(-c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.file.allow=never -c submodule.recurse=false)
    local k f
    while IFS= read -r k; do
        f="${k#filter.}"
        f="${f%.*}"
        cfg+=(-c "filter.$f.smudge=" -c "filter.$f.process=" -c "filter.$f.clean=" -c "filter.$f.required=false")
    done < <(gitr config --name-only --get-regexp '^filter\..*\.(smudge|process|clean)$' 2>/dev/null)

    rdir="$dir"
    mkdir -- "$dir" 2>/dev/null || refuse "review $rpr: $dir already exists (another run may be creating it)"
    rclaimed=1
    if ! msg=$(GIT_LFS_SKIP_SMUDGE=1 gitr "${cfg[@]}" worktree add --detach -- "$dir" "$rsha" 2>&1); then
        refuse "review $rpr: git worktree add failed: $(show "$(printf '%s\n' "$msg" | tail -n 1)")"
    fi
    printf '%s %s\n' "$(date +%s)" "$PPID" >"$dir.marker" || refuse "review $rpr: cannot write the marker file $dir.marker"
    rfinished=1
    printf '%s\n' "$dir"
    echo "review checkout of PR #$rpr at $rsha" >&2
    exit 0
}

# remove_review_checkout <path>: removes one checkout, its registration and its marker; never follows a symlink
remove_review_checkout() {
    local p="$1" msg
    load_worktrees
    if find_by_path "$p" && [ -d "$p" ]; then
        msg=$(gitr worktree remove --force -- "$p" 2>&1) || true
    fi
    if [ -d "$p" ] && [ ! -L "$p" ] && [ "$(phys "$p")" = "$p" ]; then
        find "$p" -type d -exec chmod u+rwx {} \; 2>/dev/null
        rm -rf -- "$p" 2>/dev/null
    fi
    load_worktrees
    if find_by_path "$p"; then
        [ -e "$p" ] || drop_registration "$p" || true
    fi
    rm -f -- "$p.marker"
    load_worktrees
    if exists "$p" || find_by_path "$p"; then
        refuse "review: could not remove $p completely (${msg:+$(show "$(printf '%s\n' "$msg" | tail -n 1)")}): delete it by hand"
    fi
    echo "removed: $p"
}

# drop_review_ref <pr>: the local ref review add fetched the PR's head into
# (only when no checkout of that PR is left)
drop_review_ref() {
    local e
    for e in "$RROOT"/elysium-review-"$1"-*; do
        if [[ "${e##*/}" =~ ^elysium-review-$1-[0-9a-f]{7}(-[a-z]{1,16})?$ ]] && exists "$e"; then return 0; fi
    done
    gitr update-ref -d "refs/elysium-review/pr-$1" >/dev/null 2>&1 || true
}

do_review_rm() {
    local p e cwd
    local -a found=()
    if ! check_review_root 0; then
        drop_review_ref "$rpr"
        echo "nothing to remove: PR $rpr has no review checkout"
        exit 0
    fi
    take_review_lock
    take_lock
    load_worktrees
    for e in "$RROOT"/elysium-review-"$rpr"-*; do
        if [[ "${e##*/}" =~ ^elysium-review-$rpr-[0-9a-f]{7}(-[a-z]{1,16})?$ ]] && exists "$e" && { [ -z "$rlabel" ] || [ "${BASH_REMATCH[1]}" = "-$rlabel" ]; }; then found+=("$e"); fi
    done
    for p in "${WT_PATH[@]}"; do
        if [[ "$p" == "$RROOT"/elysium-review-"$rpr"-* ]] && [[ "${p##*/}" =~ ^elysium-review-$rpr-[0-9a-f]{7}(-[a-z]{1,16})?$ ]] && { [ -z "$rlabel" ] || [ "${BASH_REMATCH[1]}" = "-$rlabel" ]; }; then
            [[ " ${found[*]} " == *" $p "* ]] || found+=("$p")
        fi
    done
    if [ "${#found[@]}" -eq 0 ]; then
        drop_review_ref "$rpr"
        echo "nothing to remove: PR $rpr has no review checkout"
        exit 0
    fi
    cwd=$(pwd -P)
    for p in "${found[@]}"; do
        # a path that is, or passes through, a symlink is never ours to delete; the paths are checked again here, not trusted from add
        if [ -L "$p" ]; then refuse "review $rpr: $p is a symlink, not a checkout; nothing was deleted"; fi
        if exists "$p"; then
            [ -d "$p" ] || refuse "review $rpr: $p is not a directory; nothing was deleted"
            [ "$(phys "$p")" = "$p" ] || refuse "review $rpr: $p resolves to $(show "$(phys "$p")"), which is not a plain directory under $RROOT; nothing was deleted"
        fi
        case "$cwd/" in
            "$p"/*) refuse "review $rpr: $p is the current directory (or contains it); leave it first" ;;
        esac
    done
    for p in "${found[@]}"; do remove_review_checkout "$p"; done
    drop_review_ref "$rpr"
    exit 0
}

do_review_prune() {
    local e pr epoch pid now age removed=0 kept=0 line
    if ! check_review_root 0; then
        echo "nothing to prune: there is no review root"
        exit 0
    fi
    take_review_lock
    load_worktrees
    now=$(date +%s)
    for e in "$RROOT"/elysium-review-*; do
        review_name_ok "$e" || continue
        pr="${BASH_REMATCH[1]}"
        if [ -L "$e" ] || [ ! -d "$e" ]; then
            kept=$((kept + 1))
            continue
        fi
        if ! line=$(cat "$e.marker" 2>/dev/null) || ! [[ "$line" =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
            kept=$((kept + 1))
            continue
        fi
        epoch="${BASH_REMATCH[1]}"
        pid="${BASH_REMATCH[2]}"
        age=$((now - epoch))
        if [ "$age" -le 604800 ] || kill -0 "$pid" 2>/dev/null; then
            kept=$((kept + 1))
            continue
        fi
        lockfile="$common/wt-sh.review-$pr.lock"
        if ! try_create_lock; then
            kept=$((kept + 1))
            continue
        fi
        holding=1
        remove_review_checkout "$e"
        drop_review_ref "$pr"
        removed=$((removed + 1))
        release_lock
        holding=0
    done
    echo "pruned: $removed review checkout(s) removed, $kept kept"
    exit 0
}

case "$cmd" in
    review)
        trap finish_review EXIT
        trap 'exit 130' INT TERM
        case "$rmode" in
            add)
                check_review_root 1
                take_review_lock
                take_lock
                do_review_add
                ;;
            rm) do_review_rm ;;
            prune) do_review_prune ;;
        esac
        ;;
    add)
        trap finish_add EXIT
        trap 'exit 130' INT TERM
        do_add
        ;;
    rm)
        trap release_lock EXIT
        trap 'exit 130' INT TERM
        do_rm
        ;;
esac
