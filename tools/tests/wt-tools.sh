#!/usr/bin/env bash
# Tests for tools/wt.sh (issue #72): creating and removing a ticket's git worktree under .claude/worktrees/. Every case
# runs against a fresh fixture repository (with a bare "origin") under one temporary directory; nothing here touches the
# real repository's worktrees, and no case reaches GitHub (wt.sh makes no gh call: a stub gh would record one). Each test
# function and check cites the criterion or edge case it covers (#72-AC<n>, #72-AC<n>.<m>).
# Run from anywhere: tools/tests/wt-tools.sh (VERBOSE=1 also shows the output of passing cases)
# shellcheck disable=SC2016 # some checks pass strings with literal $( ) on purpose
set -uo pipefail

tools="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$tools/wt.sh"
stubs="$tools/tests/wt-stubs"
real_git="$(command -v git)"
work="$(mktemp -d /tmp/wt.XXXXXX)"
LOAD_PIDS=()
trap 'kill "${LOAD_PIDS[@]}" 2>/dev/null; chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"' EXIT
trap 'exit 130' INT TERM
# shellcheck source=lib/filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/filter.sh"
pass=0
failed=0

# Guard: every file this test writes lives under the fresh temporary directory, and git never looks above it
case "$work" in
    /tmp/wt.*) ;;
    *) echo "Refusing to run: the work directory $work is not a fresh temporary directory" >&2; exit 1 ;;
esac
work="$(cd -P "$work" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$work"
export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
mkdir -p "$work/home"

# ---- fixtures ---------------------------------------------------------------------------------------------------

n=0
repo="" root="" wtd="" origin="" sd="" head0="" wt=""

g() { "$real_git" -C "$repo" "$@"; }

# new_repo: a repository at $work/r<n> with one commit on main pushed to a bare origin, and its stub directory
new_repo() {
    n=$((n + 1))
    repo="$work/r$n"
    origin="$work/o$n.git"
    sd="$work/s$n"
    mkdir -p "$sd"
    "$real_git" init -q --bare -b main "$origin"
    "$real_git" init -q -b main "$repo"
    echo base >"$repo/file.txt"
    # the repository's own tracked .gitignore, so a missing .claude/worktrees/ entry shows up as an untracked directory
    cp "$tools/../.gitignore" "$repo/.gitignore"
    g add file.txt .gitignore
    g commit -qm "base"
    g remote add origin "$origin"
    g push -q -u origin main
    root="$repo"
    wtd="$root/.claude/worktrees"
    head0=$(g rev-parse HEAD)
}

# plain_wt <branch>: the branch off main, pushed to origin, and a worktree at the path wt.sh uses, made with plain git
plain_wt() {
    local b="$1" name="${1//\//-}"
    g branch "$b" main
    g push -q origin "$b"
    mkdir -p "$wtd"
    g worktree add -q "$wtd/$name" "$b"
    wt="$wtd/$name"
}
wcommit() { # <file> [text]: a commit in the current worktree (not pushed)
    printf '%s\n' "${2:-text}" >"$wt/$1"
    "$real_git" -C "$wt" add "$1"
    "$real_git" -C "$wt" commit -qm "add $1"
}
wpush() { "$real_git" -C "$wt" push -q origin HEAD; }

# runw <prefix> <args...>: runs wt.sh with the stubs first in PATH, in $WCWD (default the main copy); output in <prefix>.out,
# <prefix>.err and <prefix>.rc
runw() {
    local prefix="$1" homearg=()
    shift
    [ -n "${W_NO_HOME:-}" ] || homearg=("HOME=${W_HOME:-$work/home}")
    (
        cd "${WCWD:-$repo}" || exit 99
        env -i PATH="$stubs:$PATH" "${homearg[@]}" ${W_XDG:+"XDG_CACHE_HOME=$W_XDG"} GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$work" \
            GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid \
            STUB_DIR="$sd" WT_LOCK_STUB="${WT_LOCK_STUB:-}" REAL_GIT="$real_git" WT_GIT_FAIL="${WT_GIT_FAIL:-}" WT_RM_FAIL_UNDER="${WT_RM_FAIL_UNDER:-}" \
            ${W_GIT_DIR:+GIT_DIR="$W_GIT_DIR"} ${W_GIT_WORK_TREE:+GIT_WORK_TREE="$W_GIT_WORK_TREE"} ${W_TIMEOUT:+timeout "$W_TIMEOUT"} bash "$script" "$@" >"$prefix.out" 2>"$prefix.err" </dev/null
        echo $? >"$prefix.rc"
    )
}
# w <args...>: one run in the foreground; sets $out, $err and $rc
w() {
    : >"$sd/git.log"
    runw "$work/run" "$@"
    rc=$(<"$work/run.rc")
    out=$(<"$work/run.out")
    err=$(<"$work/run.err")
}

check() { # <name> <command...>: passes when the command succeeds
    local name="$1"
    shift
    filter_gate "$name" || return 0
    if "$@" >/dev/null 2>&1; then
        pass=$((pass + 1))
        [ -z "${VERBOSE:-}" ] || echo "ok    $name"
    else
        failed=$((failed + 1))
        echo "FAIL  $name"
        printf '      rc=%s\n      out: %s\n      err: %s\n' "${rc:-?}" "${out//$'\n'/ | }" "${err//$'\n'/ | }"
    fi
}
rc_is() { [ "$rc" -eq "$1" ]; }
says() { grep -qF -- "$1" <<<"$out
$err"; }
silent_on() { ! grep -qF -- "$1" <<<"$out
$err"; }
eq() { [ "$1" = "$2" ]; }
registered() { g worktree list --porcelain | grep -xF "worktree $1" >/dev/null; }
unregistered() { ! registered "$1"; }
nwt() { g worktree list --porcelain | grep -c '^worktree '; }
exists_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }
is_empty_or_absent() { [ ! -d "$1" ] || [ -z "$(ls -A "$1")" ]; }
main_untouched() { [ "$(g symbolic-ref --short HEAD)" = main ] && [ -z "$(g status --porcelain)" ] && [ "$(g rev-parse HEAD)" = "$head0" ] && [ "$(cat "$repo/file.txt")" = base ]; }
git_log_has() { grep -qE -- "$1" "$sd/git.log"; }
err_nonempty() { [ -n "$err" ]; }
err_lines_at_most() { [ "$(printf '%s\n' "$err" | grep -c '')" -le "$1" ]; }
one_line() { [ "$(printf '%s' "$err" | grep -c '')" -eq 1 ]; }

# both_runs: the two concurrent runs' exit codes and output, as $rc, $out and $err (what a failing check prints)
both_runs() {
    rc="$(cat "$work/c1.rc") $(cat "$work/c2.rc")"
    out="$(cat "$work/c1.out" "$work/c2.out")"
    err="$(cat "$work/c1.err" "$work/c2.err")"
}

# ---- #72-AC1: add -------------------------------------------------------------------------------------------------

test_ac1_add() {
    new_repo
    g branch feat/x
    w add feat/x
    check "#72-AC1 add exits 0" rc_is 0
    check "#72-AC1 prints the absolute path .claude/worktrees/feat-x (the branch with / replaced by -) and nothing else" eq "$out" "$wtd/feat-x"
    check "#72-AC1 the worktree is registered with git" registered "$wtd/feat-x"
    check "#72-AC1 the branch is checked out there" eq "$("$real_git" -C "$wtd/feat-x" symbolic-ref --short HEAD 2>/dev/null)" feat/x
    check "#72-AC1 the checkout has the branch's files" test -f "$wtd/feat-x/file.txt"
    check "#72-AC1 the main working copy's branch, commit and files are unchanged" main_untouched
    check "#72-AC1 stderr is empty on success" eq "$err" ""
    check "#72-AC1 the tracked .gitignore ignores .claude/worktrees/ (no local exclude in the fixtures)" g check-ignore -q .claude/worktrees/feat-x
    check "#72-AC1 git status in the main copy is empty after add (nothing for git add -A to stage)" eq "$(g status --porcelain)" ""

    # a branch that exists only as origin/<branch> (the ticket flow creates it on GitHub, then fetches): a local branch tracking it
    new_repo
    "$real_git" clone -q "$origin" "$work/clone$n"
    "$real_git" -C "$work/clone$n" switch -q -c feat/r
    echo r >"$work/clone$n/r.txt"
    "$real_git" -C "$work/clone$n" add r.txt
    "$real_git" -C "$work/clone$n" commit -qm r
    "$real_git" -C "$work/clone$n" push -q origin feat/r
    g fetch -q origin
    w add feat/r
    check "#72-AC1 a branch that exists only on origin: exits 0" rc_is 0
    check "#72-AC1 a branch that exists only on origin: checked out at origin's commit" eq "$("$real_git" -C "$wtd/feat-r" rev-parse HEAD 2>/dev/null)" "$(g rev-parse origin/feat/r)"
    check "#72-AC1 a branch that exists only on origin: tracks origin/feat/r" eq "$("$real_git" -C "$wtd/feat-r" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" origin/feat/r

    # --new: from origin/main, no upstream
    new_repo
    echo later >"$repo/later.txt"
    g add later.txt
    g commit -qm "local only"
    w add --new feat/n
    check "#72-AC1 --new exits 0" rc_is 0
    check "#72-AC1 --new prints the path" eq "$out" "$wtd/feat-n"
    check "#72-AC1 --new starts from origin/main, not from the local main" eq "$("$real_git" -C "$wtd/feat-n" rev-parse HEAD 2>/dev/null)" "$(g rev-parse origin/main)"
    check "#72-AC1 --new checks the new branch out" eq "$("$real_git" -C "$wtd/feat-n" symbolic-ref --short HEAD 2>/dev/null)" feat/n
    check "#72-AC1 --new sets no upstream (a push must not go to main)" bash -c '! "'"$real_git"'" -C "'"$wtd"'/feat-n" rev-parse --abbrev-ref "@{u}"'
    w add feat/n --new
    check "#72-AC1 --new after the branch works again: already exists, exit 0" rc_is 0
    check "#72-AC1 --new again says already exists" says "already exists: $wtd/feat-n"

    new_repo
    g branch feat/e
    w add --new feat/e
    check "#72-AC1 --new with a branch that exists refuses (exit 1)" rc_is 1
    check "#72-AC1 --new with a branch that exists names the branch" says feat/e
    check "#72-AC1 --new with a branch that exists creates nothing" is_empty_or_absent "$wtd"
    g update-ref -d refs/remotes/origin/main
    w add --new feat/m
    check "#72-AC1 --new without origin/main refuses (exit 1)" rc_is 1
    check "#72-AC1 --new without origin/main names origin/main" says origin/main
    check "#72-AC1 --new without origin/main creates no branch" bash -c '! "'"$real_git"'" -C "'"$repo"'" show-ref --verify --quiet refs/heads/feat/m'
}

test_ac1_1_inputs() {
    new_repo
    local b
    for b in 'x y' 'a..b' '-x' '--foo' 'a/' $'a\tb' $'a\nb' $'a\x01b' $'a\x7fb' '' ' ' 'a:b' 'a~1' 'a^b' 'a?b' 'a*b' 'a[b' 'a\b' '.a' 'a/.b' 'a//b' 'a.lock' '/a' 'a@{b' 'a;b' 'a$b'; do
        w add "$b"
        check "#72-AC1.1 refuses [$(printf '%q' "$b")] with exit 2" rc_is 2
        check "#72-AC1.1 [$(printf '%q' "$b")] makes no git call" bash -c '[ ! -s "'"$sd"'/git.log" ]'
        check "#72-AC1.1 [$(printf '%q' "$b")] creates no directory" is_empty_or_absent "$wtd"
    done
    # names the character check lets through but git rejects
    for b in 'a.' 'x.lock/y' '@' 'a/b.lock'; do
        w add "$b"
        check "#72-AC1.1 git's own rules (check-ref-format) refuse [$b] with exit 2" rc_is 2
        check "#72-AC1.1 [$b] reaches no worktree call" bash -c '! grep -q worktree "'"$sd"'/git.log"'
    done
    w add -- --foo
    check "#72-AC1.1 add -- --foo is a leading dash: exit 2" rc_is 2
    w add
    check "#72-AC1.1 add without a branch: exit 2" rc_is 2
    check "#72-AC1.1 add without a branch prints the usage" says "Usage:"
    w add a b
    check "#72-AC1.1 two branches: exit 2" rc_is 2
    w add --force x
    check "#72-AC1.1 an option add doesn't have: exit 2" rc_is 2
    w
    check "#72-AC1.1 no command: exit 2" rc_is 2
    check "#72-AC1.1 the usage shows add [--new] <branch>" says "add [--new] <branch>"
    check "#72-AC1.1 the usage shows rm <branch> [--force]" says "rm <branch> [--force]"
    w frob x
    check "#72-AC1.1 an unknown command: exit 2" rc_is 2

    g branch feat/opt
    w add feat/opt
    check "#72-AC1.1 a valid branch is handed to git after --" git_log_has 'worktree add.* -- '
}

test_ac1_2_boundaries() {
    new_repo
    g branch a
    w add a
    check "#72-AC1.2 a 1-character branch works" rc_is 0
    check "#72-AC1.2 a 1-character branch is at .claude/worktrees/a" eq "$out" "$wtd/a"
    local long200 long_ok long_over len
    long200=$(printf 'b%.0s' $(seq 1 200))
    g branch "$long200"
    w add "$long200"
    check "#72-AC1.2 a 200-character branch works" rc_is 0
    check "#72-AC1.2 a 200-character branch gets its worktree" registered "$wtd/$long200"
    len=${#wtd}
    long_ok=$(printf 'c%.0s' $(seq 1 $((255 - len - 1))))
    long_over=$(printf 'd%.0s' $(seq 1 $((256 - len - 1))))
    g branch "$long_ok"
    w add "$long_ok"
    check "#72-AC1.2 a path of exactly 255 characters works" rc_is 0
    w add "$long_over"
    check "#72-AC1.2 a path of 256 characters is refused (exit 1)" rc_is 1
    check "#72-AC1.2 the refusal names the limit" says 255
    check "#72-AC1.2 the refusal names the branch" says "${long_over:0:20}"
    check "#72-AC1.2 nothing is created for it" unregistered "$wtd/$long_over"
    check "#72-AC1.2 no directory is left for it" test ! -e "$wtd/$long_over"
}

test_ac1_3_state() {
    new_repo
    g worktree add -q -b feat/o "$work/hand$n"
    w add feat/o
    check "#72-AC1.3 a branch checked out in another worktree refuses (exit 1)" rc_is 1
    check "#72-AC1.3 it names the other worktree's path" says "$work/hand$n"
    check "#72-AC1.3 it creates nothing" is_empty_or_absent "$wtd"
    w add main
    check "#72-AC1.3 the branch checked out in the main copy refuses (exit 1)" rc_is 1
    check "#72-AC1.3 it names the main copy" says "$root"

    new_repo
    g branch feat/p
    mkdir -p "$wtd/feat-p"
    echo keep >"$wtd/feat-p/f"
    w add feat/p
    check "#72-AC1.3 a target path that already exists refuses (exit 1)" rc_is 1
    check "#72-AC1.3 it names the path" says "$wtd/feat-p"
    check "#72-AC1.3 what was there stays" eq "$(cat "$wtd/feat-p/f" 2>/dev/null)" keep
    check "#72-AC1.3 it is not registered" unregistered "$wtd/feat-p"

    new_repo
    w add feat/nope
    check "#72-AC1.3 a branch that doesn't exist refuses (exit 1)" rc_is 1
    check "#72-AC1.3 it says the branch doesn't exist" says "does not exist"
    check "#72-AC1.3 it points at --new" says "--new"
    check "#72-AC1.3 it creates nothing" is_empty_or_absent "$wtd"

    new_repo
    g branch feat/i
    w add feat/i
    echo mine >"$wtd/feat-i/mine.txt"
    local list_before list_after
    list_before=$(g worktree list --porcelain)
    w add feat/i
    list_after=$(g worktree list --porcelain)
    check "#72-AC1.3 a second add exits 0" rc_is 0
    check "#72-AC1.3 a second add says already exists: <path>" says "already exists: $wtd/feat-i"
    check "#72-AC1.3 a second add prints the path as its stdout" eq "$out" "already exists: $wtd/feat-i"
    check "#72-AC1.3 a second add changes nothing in git" eq "$list_after" "$list_before"
    check "#72-AC1.3 a second add leaves the worktree's files alone" test -f "$wtd/feat-i/mine.txt"
    w add feat/i
    check "#72-AC1.7 a third add repeats the answer" eq "$out" "already exists: $wtd/feat-i"

    new_repo
    g branch a-b
    g branch a/b
    w add a-b
    w add a/b
    check "#72-AC1.3 two branches mapping to the same path: the second refuses (exit 1)" rc_is 1
    check "#72-AC1.3 it names the branch that holds the path" says a-b
    check "#72-AC1.3 the first worktree is still there" registered "$wtd/a-b"
}

test_ac1_5_concurrency() {
    local i rcs
    for i in 1 2 3 4 5; do
        new_repo
        g branch feat/c
        (runw "$work/c1" add feat/c) &
        (runw "$work/c2" add feat/c) &
        wait
        both_runs
        rcs="$rc"
        check "#72-AC1.5 [$i] two adds for one branch: one exit 0, the other 0 or 1 ($rcs)" bash -c 'case "'"$rcs"'" in "0 0" | "0 1" | "1 0") true ;; *) false ;; esac'
        check "#72-AC1.5 [$i] exactly one worktree was created" eq "$(nwt)" 2
        check "#72-AC1.5 [$i] its checkout is complete" test -f "$wtd/feat-c/file.txt"
        check "#72-AC1.5 [$i] no other directory is left under .claude/worktrees" eq "$(ls -A "$wtd")" feat-c
        check "#72-AC1.5 [$i] a loser with exit 1 gives one line naming the problem" bash -c 'for k in 1 2; do if [ "$(cat "'"$work"'/c$k.rc")" = 1 ]; then [ -s "'"$work"'/c$k.err" ] || exit 1; fi; done'
    done
    for i in 1 2 3; do
        new_repo
        (runw "$work/c1" add --new feat/q) &
        (runw "$work/c2" add --new feat/q) &
        wait
        both_runs
        rcs="$rc"
        check "#72-AC1.5 [new $i] two adds with --new: not both refused ($rcs)" bash -c 'case "'"$rcs"'" in "0 0" | "0 1" | "1 0") true ;; *) false ;; esac'
        check "#72-AC1.5 [new $i] exactly one worktree was created" eq "$(nwt)" 2
        check "#72-AC1.5 [new $i] the winner's checkout is complete" test -f "$wtd/feat-q/file.txt"
        check "#72-AC1.5 [new $i] no other directory is left" eq "$(ls -A "$wtd")" feat-q
    done
    # the directory wt.sh makes to claim the path may be emptied again by git while it adds the worktree: still one winner
    for i in 1 2 3; do
        new_repo
        g branch feat/e
        (WT_GIT_FAIL=add-empties-dir runw "$work/c1" add feat/e) &
        (sleep 0.25 && WT_GIT_FAIL=add-empties-dir runw "$work/c2" add feat/e) &
        wait
        both_runs
        check "#72-AC1.5 [claim $i] git empties the claimed directory: one run adds it, the other finds it or is refused (0 0 or 0 1; $rc)" bash -c 'case "'"$rc"'" in "0 0" | "0 1" | "1 0") true ;; *) false ;; esac'
        check "#72-AC1.5 [claim $i] exactly one worktree was created" eq "$(nwt)" 2
        check "#72-AC1.5 [claim $i] its checkout is complete" test -f "$wtd/feat-e/file.txt"
        check "#72-AC1.5 [claim $i] no other directory is left" eq "$(ls -A "$wtd")" feat-e
    done
    # a lock left by an add that was killed: refused by name, nothing created
    new_repo
    g branch feat/sl
    local dead lock="$repo/.git/wt-sh.feat-sl.lock"
    true &
    dead=$!
    wait "$dead"
    echo "$dead" >"$lock"
    w add feat/sl
    check "#72-AC1.5 a lock whose owner is gone: add refuses (exit 1)" rc_is 1
    check "#72-AC1.5 a lock whose owner is gone: the refusal names the lock path" says "$lock"
    check "#72-AC1.5 a lock whose owner is gone: nothing is created" is_empty_or_absent "$wtd"
    rm -f "$lock"
    w add feat/sl
    check "#72-AC1.5 once the lock is removed, add works (exit 0)" rc_is 0
    check "#72-AC1.5 add leaves no lock behind" test ! -e "$lock"

    # one lock per name, shared by add and rm: a run waits for the other kind's run, then goes on
    local holder rel t_end
    for holder in add rm; do
        new_repo
        if [ "$holder" = add ]; then g branch feat/sh; else plain_wt feat/sh; fi
        rm -f "$work/released"
        lock="$repo/.git/wt-sh.feat-sh.lock"
        sleep 3 &
        dead=$!
        echo "$dead" >"$lock"
        ( sleep 1; date +%s.%N >"$work/released"; rm -f "$lock" ) &
        if [ "$holder" = add ]; then w rm feat/sh; else w add feat/sh; fi
        t_end=$(date +%s.%N)
        rel=$(cat "$work/released" 2>/dev/null || echo 9999999999)
        wait
        check "#72-AC1.5 a lock held for the same name blocks the other command until it is released ($holder held it): exit 0" rc_is 0
        check "#72-AC1.5 a lock held for the same name blocks the other command until it is released ($holder held it): it finished after the release" bash -c '[ "$(echo "'"$t_end"' >= '"$rel"'" | bc)" = 1 ]'
    done

    if [ "$(id -u)" -ne 0 ]; then
        new_repo
        g branch feat/ro
        chmod 555 "$repo/.git"
        local t0 t1
        t0=$(date +%s)
        w add feat/ro
        t1=$(date +%s)
        chmod 755 "$repo/.git"
        check "#72-AC1.5 an unwritable .git: add refuses (exit 1)" rc_is 1
        check "#72-AC1.5 an unwritable .git: names the lock path" says "$repo/.git/wt-sh.feat-ro.lock"
        check "#72-AC1.5 an unwritable .git: says it cannot create it, not that another run holds it" says "cannot create"
        check "#72-AC1.5 an unwritable .git: not the other-run message" silent_on "another wt.sh run"
        check "#72-AC1.5 an unwritable .git: no 10 s wait" bash -c '[ '"$((t1 - t0))"' -lt 5 ]'
        check "#72-AC1.5 an unwritable .git: nothing is created" is_empty_or_absent "$wtd"
    fi

    # a lock file left empty (a run killed between creating it and writing its pid)
    new_repo
    g branch feat/em
    lock="$repo/.git/wt-sh.feat-em.lock"
    : >"$lock"
    t0=$(date +%s)
    w add feat/em
    t1=$(date +%s)
    check "#72-AC1.5 an empty lock file: add refuses (exit 1)" rc_is 1
    check "#72-AC1.5 an empty lock file: names the lock path" says "$lock"
    check "#72-AC1.5 an empty lock file: says it is empty" says "is empty"
    check "#72-AC1.5 an empty lock file: refuses within a few seconds" bash -c '[ '"$((t1 - t0))"' -lt 5 ]'
    check "#72-AC1.5 an empty lock file: nothing is created" is_empty_or_absent "$wtd"
    if [ "$(id -u)" -ne 0 ]; then
        echo 1 >"$lock"
        chmod 000 "$lock"
        w add feat/em
        chmod 644 "$lock"
        check "#72-AC1.5 an unreadable lock file: add refuses (exit 1)" rc_is 1
        check "#72-AC1.5 an unreadable lock file: names the lock path and says unreadable (#168-AC1.10: after the wait, as the cause)" says "$lock cannot be read"
    fi
    rm -f "$lock"
}

test_ac1_6_partial() {
    new_repo
    g branch feat/f
    mkdir -p "$wtd/other"
    echo mine >"$wtd/other/f"
    WT_GIT_FAIL=add-partial w add feat/f
    check "#72-AC1.6 a failed git worktree add exits 1" rc_is 1
    check "#72-AC1.6 the failure is reported (stderr is not empty)" err_nonempty
    check "#72-AC1.6 no directory is left for the branch" test ! -e "$wtd/feat-f"
    check "#72-AC1.6 a directory that was there before is not touched" eq "$(cat "$wtd/other/f" 2>/dev/null)" mine
    check "#72-AC1.6 nothing is registered" eq "$(nwt)" 1

    new_repo
    g branch feat/f
    WT_GIT_FAIL=add-partial w add feat/f
    check "#72-AC1.6 with no .claude/worktrees before: nothing is left under it" is_empty_or_absent "$wtd"
    w add feat/f
    check "#72-AC1.6 the add works once git does" rc_is 0
}

test_ac1_9_environment() {
    new_repo
    g branch feat/a
    g branch feat/b
    w add feat/a
    WCWD="$wtd/feat-a" w add feat/b
    check "#72-AC1.9 from inside another worktree: exit 0" rc_is 0
    check "#72-AC1.9 from inside another worktree the path is under the main copy's .claude/worktrees" eq "$out" "$wtd/feat-b"
    check "#72-AC1.9 worktrees never nest" test ! -e "$wtd/feat-a/.claude"
    mkdir -p "$repo/sub/dir"
    g branch feat/c
    WCWD="$repo/sub/dir" w add feat/c
    check "#72-AC1.9 from a subdirectory of the main copy: the same root" eq "$out" "$wtd/feat-c"
    check "#72-AC1.9 nothing was made under the subdirectory" test ! -e "$repo/sub/dir/.claude"
    WCWD="$work" w add feat/c
    check "#72-AC1.9 outside any repository: refuses (exit 1)" rc_is 1
    check "#72-AC1.9 outside any repository: says it is not in a git repository" says "not in a git repository"
}

# a tag called origin/main or origin/<branch> must not be taken for the remote-tracking ref
test_ac1_decoy_tags() {
    local other
    new_repo
    other=$(g commit-tree -m decoy "$(g rev-parse 'main^{tree}')")
    g tag origin/main "$other"
    w add --new feat/n
    check "#72-AC1.3 a tag named origin/main: add --new exits 0" rc_is 0
    check "#72-AC1.3 a tag named origin/main: starts from refs/remotes/origin/main, not the tag" eq "$("$real_git" -C "$wtd/feat-n" rev-parse HEAD 2>/dev/null)" "$(g rev-parse refs/remotes/origin/main)"

    new_repo
    "$real_git" clone -q "$origin" "$work/clone$n"
    "$real_git" -C "$work/clone$n" switch -q -c feat/r
    echo r >"$work/clone$n/r.txt"
    "$real_git" -C "$work/clone$n" add r.txt
    "$real_git" -C "$work/clone$n" commit -qm r
    "$real_git" -C "$work/clone$n" push -q origin feat/r
    g fetch -q origin
    other=$(g commit-tree -m decoy "$(g rev-parse 'main^{tree}')")
    g tag origin/feat/r "$other"
    w add feat/r
    check "#72-AC1.3 a tag named origin/feat/r: add of a remote-only branch exits 0" rc_is 0
    check "#72-AC1.3 a tag named origin/feat/r: checked out at the remote-tracking commit, not the tag" eq "$("$real_git" -C "$wtd/feat-r" rev-parse HEAD 2>/dev/null)" "$(g rev-parse refs/remotes/origin/feat/r)"
    check "#72-AC1.3 a tag named origin/feat/r: still tracks origin/feat/r" eq "$("$real_git" -C "$wtd/feat-r" rev-parse --symbolic-full-name '@{u}' 2>/dev/null)" refs/remotes/origin/feat/r

    # a tag named like the branch makes git's own name lookup ambiguous: refuse, never check out the tag's commit
    new_repo
    g branch feat/t
    other=$(g commit-tree -m decoy "$(g rev-parse 'main^{tree}')")
    g tag feat/t "$other"
    w add feat/t
    check "#72-AC1.3 a tag named like the local branch: add refuses (exit 1)" rc_is 1
    check "#72-AC1.3 a tag named like the local branch: says a tag has that name" says "a tag named feat/t"
    check "#72-AC1.3 a tag named like the local branch: nothing is created" is_empty_or_absent "$wtd"
}

# git's own environment (GIT_DIR, GIT_WORK_TREE, as inside a hook) points at the main copy, never at a worktree
test_ac1_9_git_environment() {
    new_repo
    plain_wt feat/g
    wcommit unpushed.txt
    W_GIT_DIR="$repo/.git" W_GIT_WORK_TREE="$repo" w rm feat/g
    check "#72-AC2.9 GIT_DIR and GIT_WORK_TREE set: a worktree with an unpushed commit still refuses (exit 1)" rc_is 1
    check "#72-AC2.9 GIT_DIR and GIT_WORK_TREE set: the refusal counts the commit" says "1 unpushed commit"
    check "#72-AC2.9 GIT_DIR and GIT_WORK_TREE set: the worktree stays" registered "$wt"

    new_repo
    plain_wt feat/h
    echo dirty >"$wt/file.txt"
    W_GIT_DIR="$repo/.git" W_GIT_WORK_TREE="$repo" w rm feat/h
    check "#72-AC2.9 GIT_DIR and GIT_WORK_TREE set: a dirty worktree still refuses (exit 1)" rc_is 1
    check "#72-AC2.9 GIT_DIR and GIT_WORK_TREE set: the refusal counts the file" says "1 uncommitted file"

    new_repo
    g branch feat/a
    W_GIT_DIR="$repo/.git" W_GIT_WORK_TREE="$repo" w add feat/a
    check "#72-AC1.9 GIT_DIR and GIT_WORK_TREE set: add exits 0" rc_is 0
    check "#72-AC1.9 GIT_DIR and GIT_WORK_TREE set: the branch is checked out in the new worktree" eq "$("$real_git" -C "$wtd/feat-a" symbolic-ref --short HEAD 2>/dev/null)" feat/a
    check "#72-AC1.9 GIT_DIR and GIT_WORK_TREE set: the main copy is untouched" main_untouched
}

test_ac1_10_observability() {
    new_repo
    g worktree add -q -b feat/o "$work/hand$n"
    mkdir -p "$wtd/feat-p"
    g branch feat/p
    local case_
    for case_ in "feat/o" "feat/nope" "feat/p" "main"; do
        w add "$case_"
        check "#72-AC1.10 refusal for [$case_] is one line" one_line
        check "#72-AC1.10 refusal for [$case_] names the branch" says "$case_"
        check "#72-AC1.10 refusal for [$case_] exits 1" rc_is 1
    done
    w add 'x y'
    check "#72-AC1.10 a malformed name's refusal is one line naming the name" one_line
    check "#72-AC1.10 a malformed name's refusal says why" says "x y"
}

test_ac1_8_permissions() {
    new_repo
    g branch feat/g
    : >"$sd/gh.log"
    w add feat/g
    check "#72-AC1.8 add makes no gh call" test ! -s "$sd/gh.log"
    check "#72-AC1.8 add makes no network git call" bash -c '! grep -E "(^| )(fetch|pull|push|ls-remote|clone)( |$)" "'"$sd"'/git.log"'
    WT_GIT_FAIL=network w add --new feat/h
    check "#72-AC1.8 add works with the network down" rc_is 0
}

# ---- #72-AC2: rm --------------------------------------------------------------------------------------------------

test_ac2_clean() {
    new_repo
    plain_wt feat/c
    local sha
    sha=$(g rev-parse feat/c)
    w rm feat/c
    check "#72-AC2 a clean pushed worktree is removed: exit 0" rc_is 0
    check "#72-AC2 the directory is gone" test ! -e "$wtd/feat-c"
    check "#72-AC2 git no longer lists it" unregistered "$wtd/feat-c"
    check "#72-AC2 the branch itself stays" eq "$(g rev-parse feat/c)" "$sha"
    check "#72-AC2 it says what it removed" says "removed: $wtd/feat-c"
    check "#72-AC2 the main copy is untouched" main_untouched

    new_repo
    plain_wt feat/d
    echo changed >"$wt/file.txt"
    w rm feat/d
    check "#72-AC2 a tracked file changed: refuses (exit 1)" rc_is 1
    check "#72-AC2 a tracked file changed: says 1 uncommitted file" says "1 uncommitted file"
    check "#72-AC2 a tracked file changed: the worktree stays" registered "$wt"
    check "#72-AC2 a tracked file changed: the change stays" eq "$(cat "$wt/file.txt")" changed
    w rm --force feat/d
    check "#72-AC2 --force removes a dirty worktree (exit 0)" rc_is 0
    check "#72-AC2 --force: the directory is gone" test ! -e "$wt"
    check "#72-AC2 --force: git no longer lists it" unregistered "$wt"

    new_repo
    plain_wt feat/e
    echo changed >"$wt/file.txt"
    w rm feat/e --force
    check "#72-AC2 --force after the branch works too" rc_is 0

    new_repo
    plain_wt feat/f
    : >"$sd/gh.log"
    w rm feat/f
    check "#72-AC2.8 rm makes no gh call" test ! -s "$sd/gh.log"
}

test_ac2_2_boundaries() {
    new_repo
    plain_wt feat/u
    echo one >"$wt/new.txt"
    w rm feat/u
    check "#72-AC2.2 exactly one untracked file refuses (exit 1)" rc_is 1
    check "#72-AC2.2 one untracked file: says 1 uncommitted file" says "1 uncommitted file"
    check "#72-AC2.2 one untracked file: the worktree stays" registered "$wt"
    check "#72-AC2.2 one untracked file: the file stays" test -f "$wt/new.txt"

    new_repo
    plain_wt feat/p
    wcommit one.txt
    w rm feat/p
    check "#72-AC2.2 exactly one unpushed commit refuses (exit 1)" rc_is 1
    check "#72-AC2.2 one unpushed commit: says 1 unpushed commit" says "1 unpushed commit"
    check "#72-AC2.2 one unpushed commit: the worktree stays" registered "$wt"
    wpush
    w rm feat/p
    check "#72-AC2.2 the same commit once pushed: removed (exit 0)" rc_is 0

    new_repo
    plain_wt feat/two
    wcommit a.txt
    wcommit b.txt
    w rm feat/two
    check "#72-AC2.2 two unpushed commits: plural" says "2 unpushed commits"
    w rm --force feat/two
    check "#72-AC2.2 --force removes a worktree with unpushed commits (exit 0)" rc_is 0
    check "#72-AC2.2 --force: the unpushed commits stay reachable from the branch" eq "$(g rev-list --count main..feat/two)" 2

    new_repo
    plain_wt feat/i
    echo "node_modules/" >"$wt/.gitignore"
    "$real_git" -C "$wt" add .gitignore
    "$real_git" -C "$wt" commit -qm ignore
    wpush
    mkdir -p "$wt/node_modules/pkg"
    echo junk >"$wt/node_modules/pkg/index.js"
    w rm feat/i
    check "#72-AC2.2 a worktree with only ignored files counts as clean (exit 0)" rc_is 0
    check "#72-AC2.2 ignored files: the directory is gone" test ! -e "$wt"
}

test_ac2_3_state() {
    new_repo
    w rm feat/none
    check "#72-AC2.3 a branch with no worktree: exit 0" rc_is 0
    check "#72-AC2.3 a branch with no worktree: says nothing to remove" says "nothing to remove"

    # a squash-merged branch: remote branch deleted, its commits in origin/main
    new_repo
    plain_wt feat/s
    wcommit s.txt
    wpush
    g merge -q --ff-only feat/s
    g push -q origin main
    g push -q origin :feat/s
    g fetch -q --prune origin
    w rm feat/s
    check "#72-AC2.3 remote branch deleted, commits all in origin/main: counts as pushed (exit 0)" rc_is 0
    check "#72-AC2.3 that worktree is gone" test ! -e "$wt"

    new_repo
    plain_wt feat/t
    wcommit t.txt
    wpush
    g push -q origin :feat/t
    g fetch -q --prune origin
    w rm feat/t
    check "#72-AC2.3 remote branch deleted, commits in no remote: refuses (exit 1)" rc_is 1
    check "#72-AC2.3 that refusal counts the commit" says "1 unpushed commit"

    new_repo
    plain_wt feat/d
    "$real_git" -C "$wt" checkout -q --detach
    w rm feat/d
    check "#72-AC2.3 a detached HEAD worktree refuses (exit 1)" rc_is 1
    check "#72-AC2.3 a detached HEAD worktree: says detached" says "detached"
    check "#72-AC2.3 a detached HEAD worktree: stays" registered "$wt"
    w rm --force feat/d
    check "#72-AC2.3 a detached HEAD worktree: --force removes it (exit 0)" rc_is 0
    check "#72-AC2.3 a detached HEAD worktree: gone" test ! -e "$wt"

    new_repo
    plain_wt feat/l
    g worktree lock --reason test "$wt"
    w rm feat/l
    check "#72-AC2 a locked worktree refuses (exit 1)" rc_is 1
    check "#72-AC2 a locked worktree: says locked" says "locked"
    w rm --force feat/l
    check "#72-AC2 --force never removes a locked worktree (exit 1)" rc_is 1
    check "#72-AC2 --force and locked: says locked" says "locked"
    check "#72-AC2 a locked worktree stays registered" registered "$wt"
    check "#72-AC2 a locked worktree's directory stays" test -f "$wt/file.txt"

    new_repo
    plain_wt feat/w
    WCWD="$wt" w rm feat/w
    check "#72-AC2 the caller's current directory refuses (exit 1)" rc_is 1
    check "#72-AC2 current directory: says so" says "current directory"
    check "#72-AC2 current directory: the worktree stays" test -f "$wt/file.txt"
    WCWD="$wt" w rm --force feat/w
    check "#72-AC2 --force never removes the current directory (exit 1)" rc_is 1
    mkdir -p "$wt/sub/deep"
    WCWD="$wt/sub/deep" w rm --force feat/w
    check "#72-AC2 a directory below the worktree counts as inside (exit 1)" rc_is 1
    check "#72-AC2 below the worktree: it stays" registered "$wt"
    w rm feat/w
    check "#72-AC2 from outside it can go (exit 0)" rc_is 0
}

test_ac2_1_inputs() {
    new_repo
    plain_wt feat/k
    local b
    for b in '/tmp/x' "$wt" './feat-k' '../x' '.claude/worktrees/feat-k' 'x y' '-x' 'a..b' 'a/' '' $'a\tb'; do
        w rm "$b"
        check "#72-AC2.1 rm [$(printf '%q' "$b")] (a path or a bad name) exits 2" rc_is 2
        check "#72-AC2.1 rm [$(printf '%q' "$b")] makes no git call" bash -c '[ ! -s "'"$sd"'/git.log" ]'
    done
    check "#72-AC2.1 the worktree is still there" registered "$wt"
    w rm
    check "#72-AC2.1 rm without a branch: exit 2" rc_is 2
    w rm a b
    check "#72-AC2.1 rm with two branches: exit 2" rc_is 2
    w rm --new feat/k
    check "#72-AC2.1 rm with an option it doesn't have: exit 2" rc_is 2
    w rm -- --foo
    check "#72-AC2.1 rm -- --foo: exit 2" rc_is 2
    check "#72-AC2.1 the worktree is still there after all of it" registered "$wt"
}

test_ac2_5_concurrency() {
    local i
    for i in 1 2 3 4 5; do
        new_repo
        plain_wt feat/r
        (runw "$work/c1" rm feat/r) &
        (runw "$work/c2" rm feat/r) &
        wait
        both_runs
        check "#72-AC2.5 [$i] both rm runs exit 0" bash -c '[ "$(cat "'"$work"'/c1.rc")" = 0 ] && [ "$(cat "'"$work"'/c2.rc")" = 0 ]'
        check "#72-AC2.5 [$i] exactly one says removed" eq "$(cat "$work/c1.out" "$work/c2.out" | grep -c '^removed: ')" 1
        check "#72-AC2.5 [$i] the other says nothing to remove" eq "$(cat "$work/c1.out" "$work/c2.out" | grep -c 'nothing to remove')" 1
        check "#72-AC2.5 [$i] the worktree is gone" test ! -e "$wt"
        check "#72-AC2.5 [$i] git doesn't list it" unregistered "$wt"
    done

    # a lock left by a run that was killed: never taken over (two runs could both take it); refused, naming the lock
    new_repo
    plain_wt feat/st
    local dead lock="$repo/.git/wt-sh.feat-st.lock"
    true &
    dead=$!
    wait "$dead"
    echo "$dead" >"$lock"
    w rm feat/st
    check "#72-AC2.5 a lock whose owner is gone: rm refuses (exit 1)" rc_is 1
    check "#72-AC2.5 a lock whose owner is gone: the refusal names the lock path" says "$lock"
    check "#72-AC2.5 a lock whose owner is gone: it says to remove it" says "remove it"
    check "#72-AC2.5 a lock whose owner is gone: the lock is not taken over" eq "$(cat "$lock")" "$dead"
    check "#72-AC2.5 a lock whose owner is gone: the worktree stays" registered "$wt"
    rm -f "$lock"
    w rm feat/st
    check "#72-AC2.5 once the lock is removed, rm works (exit 0)" rc_is 0
}

test_ac2_6_partial() {
    new_repo
    plain_wt feat/a
    g worktree add -q -b feat/stale "$work/stale$n"
    rm -rf "$work/stale$n"
    WT_GIT_FAIL=remove-after-delete w rm feat/a
    check "#72-AC2.6 a failure while deleting exits 1" rc_is 1
    check "#72-AC2.6 never a registered entry with a missing directory" bash -c '! { "'"$real_git"'" -C "'"$repo"'" worktree list --porcelain | grep -xF "worktree '"$wt"'" >/dev/null; } || [ -d "'"$wt"'" ]'
    check "#72-AC2.6 the entry it removed is gone from git" unregistered "$wt"
    check "#72-AC2.6 another worktree's stale entry is not pruned (only what it removed)" registered "$work/stale$n"
    check "#72-AC2.6 the failure is reported" says "failed"

    if [ "$(id -u)" -ne 0 ]; then
        new_repo
        plain_wt feat/b
        echo "junk/" >"$wt/.gitignore"
        "$real_git" -C "$wt" add .gitignore
        "$real_git" -C "$wt" commit -qm ignore
        wpush
        mkdir -p "$wt/junk"
        echo x >"$wt/junk/f"
        chmod 555 "$wt/junk"
        w rm feat/b
        chmod -R u+rwx "$wt/junk" 2>/dev/null
        check "#72-AC2.6 a real deletion failure (a read-only ignored directory) is finished by wt.sh: exit 0" rc_is 0
        check "#72-AC2.6 a real deletion failure: the directory is gone, never left unregistered with files" test ! -e "$wt"
        check "#72-AC2.6 a real deletion failure: git no longer lists it" unregistered "$wt"
        check "#72-AC2.6 a real deletion failure: it says what it removed" says "removed: $wt"

        # the deletion cannot be finished: git dropped the registration, the files are still there; say so, and say so again on a retry
        new_repo
        plain_wt feat/k
        WT_GIT_FAIL=remove-keep-dir WT_RM_FAIL_UNDER="$wt" w rm feat/k
        check "#72-AC2.6 a deletion that cannot be finished exits 1" rc_is 1
        check "#72-AC2.6 a deletion that cannot be finished: says the directory still holds files" says "$wt still holds files"
        check "#72-AC2.6 a deletion that cannot be finished: tells to delete it by hand" says "delete it by hand"
        check "#72-AC2.6 a deletion that cannot be finished: the directory stays" test -f "$wt/file.txt"
        check "#72-AC2.6 a deletion that cannot be finished: it is not registered" unregistered "$wt"
        w rm feat/k
        check "#72-AC2.6 the retry refuses (exit 1)" rc_is 1
        check "#72-AC2.6 the retry says git no longer lists the directory" says "git no longer lists it"
        check "#72-AC2.6 the retry tells to delete it by hand" says "delete it by hand"
        check "#72-AC2.6 the retry deletes nothing" test -f "$wt/file.txt"
        w rm --force feat/k
        check "#72-AC2.6 the retry with --force refuses too (exit 1)" rc_is 1

        # the half-done deletion never follows a link inside the worktree: a read-only directory outside stays as it was
        local mode
        for mode in rm force; do
            new_repo
            plain_wt feat/lk
            echo "junk/" >"$wt/.gitignore"
            "$real_git" -C "$wt" add .gitignore
            "$real_git" -C "$wt" commit -qm ignore
            wpush
            mkdir -p "$wt/junk" "$work/out$n/sub"
            echo precious >"$work/out$n/keep"
            echo precious >"$work/out$n/sub/keep2"
            ln -s "$work/out$n" "$wt/junk/lnk"
            echo x >"$wt/junk/f"
            chmod 555 "$work/out$n/sub" "$work/out$n"
            chmod 555 "$wt/junk"
            if [ "$mode" = rm ]; then w rm feat/lk; else w rm --force feat/lk; fi
            chmod -R u+rwx "$wt/junk" 2>/dev/null
            check "#72-AC3 half-done deletion ($mode): finished (exit 0)" rc_is 0
            check "#72-AC3 half-done deletion ($mode): the worktree is gone" test ! -e "$wt"
            check "#72-AC3 half-done deletion ($mode): the outside directory's mode is unchanged" eq "$(stat -c %a "$work/out$n")" 555
            check "#72-AC3 half-done deletion ($mode): the outside subdirectory's mode is unchanged" eq "$(stat -c %a "$work/out$n/sub")" 555
            check "#72-AC3 half-done deletion ($mode): the outside files stay" eq "$(cat "$work/out$n/keep" "$work/out$n/sub/keep2" | tr '\n' ' ')" "precious precious "
            chmod -R u+rwx "$work/out$n"
        done
    else
        echo "note: running as root, so the permission-based deletion failure case is skipped"
    fi

    # worktree.useRelativePaths (git 2.48 and later): the admin directory's gitdir file holds a relative path
    new_repo
    g config worktree.useRelativePaths true
    plain_wt feat/rel
    if grep -q '^\.\./' "$repo/.git/worktrees/feat-rel/gitdir"; then
        WT_GIT_FAIL=remove-after-delete w rm feat/rel
        check "#72-AC2.6 relative worktree paths: a failure while deleting exits 1" rc_is 1
        check "#72-AC2.6 relative worktree paths: no registered entry with a missing directory" unregistered "$wt"
        check "#72-AC2.6 relative worktree paths: the admin directory is gone" test ! -e "$repo/.git/worktrees/feat-rel"
    else
        echo "note: this git writes absolute worktree paths, so the useRelativePaths case is skipped"
    fi

    # another run's removal finishes while git reports a failure: the worktree is gone for good, so there is nothing to remove
    new_repo
    plain_wt feat/set
    WT_GIT_FAIL=remove-then-fail w rm feat/set
    check "#72-AC2.5 git fails but the worktree is gone for good: exit 0" rc_is 0
    check "#72-AC2.5 git fails but the worktree is gone for good: says nothing to remove" says "nothing to remove"
    check "#72-AC2.5 git fails but the worktree is gone for good: the directory is gone" test ! -e "$wt"

    # registered but its directory is missing: refuses, and names the one entry to delete (never the repository-wide prune)
    new_repo
    g worktree add -q -b gone "$wtd/gone"
    rm -rf "$wtd/gone"
    w rm gone
    check "#72-AC2.6 a registered worktree whose directory is missing refuses (exit 1)" rc_is 1
    check "#72-AC2.6 a missing directory: names the entry in git's worktrees directory" says "$repo/.git/worktrees/gone"
    check "#72-AC2.6 a missing directory: does not advise the repository-wide prune" silent_on "prune"
    check "#72-AC2.6 a missing directory: the entry stays" registered "$wtd/gone"
}

test_ac2_7_idempotence() {
    new_repo
    plain_wt feat/i
    w rm feat/i
    w rm feat/i
    check "#72-AC2.7 a second rm of a removed worktree exits 0" rc_is 0
    check "#72-AC2.7 a second rm says nothing to remove" says "nothing to remove"
    w rm feat/i
    check "#72-AC2.7 a third rm repeats it" says "nothing to remove"
}

test_ac2_9_environment() {
    new_repo
    plain_wt feat/o
    g remote set-url origin "$work/does-not-exist.git"
    wcommit local.txt
    w rm feat/o
    check "#72-AC2.9 with an unreachable origin an unpushed commit still refuses (exit 1)" rc_is 1
    check "#72-AC2.9 the refusal says the check uses the remote-tracking refs present locally" says "remote-tracking refs present locally"
    new_repo
    plain_wt feat/n
    g remote set-url origin "$work/does-not-exist.git"
    WT_GIT_FAIL=network w rm feat/n
    check "#72-AC2.9 with the network down a pushed worktree is removed (exit 0)" rc_is 0
    check "#72-AC2.9 rm makes no network git call" bash -c '! grep -E "(^| )(fetch|pull|push|ls-remote|clone)( |$)" "'"$sd"'/git.log"'
    check "#72-AC2.9 the removal says the check used the remote-tracking refs present locally" says "remote-tracking refs present locally"
}

test_ac2_10_observability() {
    new_repo
    plain_wt feat/m
    wcommit committed.txt
    echo TOPSECRETCONTENT >"$wt/secret-name.txt"
    echo more >"$wt/more.txt"
    echo changed >"$wt/file.txt"
    w rm feat/m
    check "#72-AC2.10 the refusal lists what blocks it: 3 uncommitted files, 1 unpushed commit" says "3 uncommitted files, 1 unpushed commit"
    check "#72-AC2.10 the refusal names the branch" says feat/m
    check "#72-AC2.10 the refusal never shows file contents" silent_on TOPSECRETCONTENT
    check "#72-AC2.10 the refusal never shows file names" silent_on secret-name
    check "#72-AC2.10 the refusal exits 1" rc_is 1
    check "#72-AC2.10 the refusal is the reason line plus the note (at most 2 lines)" err_lines_at_most 2
}

# ---- #72-AC3: path safety -----------------------------------------------------------------------------------------

test_ac3_symlinks() {
    new_repo
    mkdir -p "$work/outside$n"
    echo precious >"$work/outside$n/keep"
    mkdir -p "$wtd"
    ln -s "$work/outside$n" "$wtd/feat-l"
    w rm feat/l
    check "#72-AC3.1 a symlink to a directory outside refuses (exit 1)" rc_is 1
    check "#72-AC3.10 a symlink out: prints the resolved path" says "$work/outside$n"
    check "#72-AC3.10 a symlink out: prints the directory it must be under" says "$wtd"
    check "#72-AC3.1 a symlink out: deletes nothing there" eq "$(cat "$work/outside$n/keep")" precious
    check "#72-AC3.1 a symlink out: the link stays" test -L "$wtd/feat-l"
    local first
    first="$out|$err|$rc"
    w rm feat/l
    check "#72-AC3.7 the refusal repeats identically" eq "$out|$err|$rc" "$first"
    w rm --force feat/l
    check "#72-AC3.1 --force does not change it (exit 1)" rc_is 1
    check "#72-AC3.1 --force: still deletes nothing" eq "$(cat "$work/outside$n/keep")" precious

    new_repo
    mkdir -p "$wtd"
    ln -s "$root" "$wtd/feat-l"
    w rm feat/l
    check "#72-AC3.1 a symlink to the repository root refuses (exit 1)" rc_is 1
    check "#72-AC3.10 a symlink to the root: prints the resolved path" says "$root"
    check "#72-AC3.1 a symlink to the root: the repository is intact" test -d "$root/.git"
    check "#72-AC3.1 a symlink to the root: the files are intact" test -f "$root/file.txt"

    new_repo
    plain_wt feat/sib
    ln -s "$wt" "$wtd/feat-l"
    w rm feat/l
    check "#72-AC3.1 a symlink to another worktree's directory refuses (exit 1)" rc_is 1
    check "#72-AC3.1 a symlink to a sibling: the sibling stays registered" registered "$wt"
    check "#72-AC3.1 a symlink to a sibling: its files stay" test -f "$wt/file.txt"
    check "#72-AC3.1 a symlink to a sibling: the link stays" test -L "$wtd/feat-l"

    new_repo
    mkdir -p "$work/outside$n"
    echo precious >"$work/outside$n/keep"
    mkdir -p "$root/.claude"
    ln -s "$work/outside$n" "$root/.claude/worktrees"
    g branch feat/x
    w add feat/x
    check "#72-AC3 add refuses when .claude/worktrees is a symlink out (exit 1)" rc_is 1
    check "#72-AC3 add via a symlinked .claude/worktrees creates nothing outside" eq "$(ls -A "$work/outside$n")" keep
}

# a worktree registered at a path other than the one its branch name gives, reached through a symlinked .claude or
# .claude/worktrees: rm compares with the literal <root>/.claude/worktrees/, never a resolved one
test_ac3_rm_symlinked_parents() {
    local elsewhere

    new_repo
    g worktree add -q -b nested "$root/sub"
    mkdir -p "$root/.claude"
    ln -s .. "$root/.claude/worktrees"
    w rm nested
    check "#72-AC3.1 .claude/worktrees -> .. : rm refuses (exit 1)" rc_is 1
    check "#72-AC3.10 .claude/worktrees -> .. : the refusal names the symlinked directory and where it resolves" says "$root/.claude/worktrees resolves to $root"
    check "#72-AC3.1 .claude/worktrees -> .. : the worktree at <root>/sub stays registered" registered "$root/sub"
    check "#72-AC3.1 .claude/worktrees -> .. : its files stay" test -f "$root/sub/file.txt"
    w rm --force nested
    check "#72-AC3.1 .claude/worktrees -> .. , --force: still refuses (exit 1)" rc_is 1
    check "#72-AC3.1 .claude/worktrees -> .. , --force: still there" test -f "$root/sub/file.txt"

    new_repo
    elsewhere="$work/elsewhere$n"
    mkdir -p "$elsewhere/worktrees"
    g worktree add -q -b v "$elsewhere/worktrees/other"
    ln -s "$elsewhere" "$root/.claude"
    w rm v
    check "#72-AC3.1 .claude -> /elsewhere: rm refuses (exit 1)" rc_is 1
    check "#72-AC3.10 .claude -> /elsewhere: the refusal names the symlinked directory and where it resolves" says "$root/.claude resolves to $elsewhere"
    check "#72-AC3.1 .claude -> /elsewhere: the worktree stays registered" registered "$elsewhere/worktrees/other"
    check "#72-AC3.1 .claude -> /elsewhere: its files stay" test -f "$elsewhere/worktrees/other/file.txt"
    w rm --force v
    check "#72-AC3.1 .claude -> /elsewhere, --force: still refuses (exit 1)" rc_is 1
    check "#72-AC3.1 .claude -> /elsewhere, --force: still there" test -f "$elsewhere/worktrees/other/file.txt"

    new_repo
    elsewhere="$work/elsewhere$n"
    mkdir -p "$elsewhere" "$root/.claude"
    g worktree add -q -b v "$elsewhere/other"
    ln -s "$elsewhere" "$root/.claude/worktrees"
    w rm v
    check "#72-AC3.1 .claude/worktrees -> /elsewhere: rm refuses (exit 1)" rc_is 1
    check "#72-AC3.10 .claude/worktrees -> /elsewhere: the refusal names the symlinked directory and where it resolves" says "$root/.claude/worktrees resolves to $elsewhere"
    check "#72-AC3.1 .claude/worktrees -> /elsewhere: the worktree stays registered" registered "$elsewhere/other"
    check "#72-AC3.1 .claude/worktrees -> /elsewhere: its files stay" test -f "$elsewhere/other/file.txt"
    w rm --force v
    check "#72-AC3.1 .claude/worktrees -> /elsewhere, --force: still refuses (exit 1)" rc_is 1
    check "#72-AC3.1 .claude/worktrees -> /elsewhere, --force: still there" test -f "$elsewhere/other/file.txt"

    # feat/b is registered under another name (foo), and foo was replaced by a symlink to a sibling worktree
    new_repo
    plain_wt feat/v
    echo precious >"$wt/uncommitted.txt"
    g worktree add -q -b feat/b "$wtd/foo"
    rm -rf "$wtd/foo"
    ln -s "$wtd/feat-v" "$wtd/foo"
    w rm feat/b --force
    check "#72-AC3.1 a registered path that is a symlink to a sibling worktree: refuses (exit 1)" rc_is 1
    check "#72-AC3.10 that refusal prints the resolved path" says "$wtd/feat-v"
    check "#72-AC3.10 that refusal prints the directory it must be under" says "$wtd"
    check "#72-AC3.1 the sibling stays registered" registered "$wtd/feat-v"
    check "#72-AC3.1 the sibling's committed files stay" test -f "$wtd/feat-v/file.txt"
    check "#72-AC3.1 the sibling's uncommitted file stays" eq "$(cat "$wtd/feat-v/uncommitted.txt")" precious
    check "#72-AC3.1 the link stays" test -L "$wtd/foo"
}

# rm --force deletes the links inside a worktree and never what they point at
test_ac3_links_inside() {
    new_repo
    plain_wt feat/li
    mkdir -p "$work/outside$n"
    echo precious >"$work/outside$n/keep"
    echo precious >"$work/outside$n/keep-file"
    ln -s "$work/outside$n" "$wt/dirlink"
    ln -s "$work/outside$n/keep-file" "$wt/filelink"
    ln -s "$root" "$wt/rootlink"
    ln -s "$work/missing$n" "$wt/dangling"
    mkdir -p "$wt/sub"
    ln -s "$work/outside$n" "$wt/sub/nested"
    w rm --force feat/li
    check "#72-AC3 links inside a worktree: rm --force exits 0" rc_is 0
    check "#72-AC3 links inside a worktree: the worktree is gone" test ! -e "$wt"
    check "#72-AC3 links inside a worktree: never follows a link to a directory outside (its file stays)" eq "$(cat "$work/outside$n/keep")" precious
    check "#72-AC3 links inside a worktree: a link to a file leaves the file" eq "$(cat "$work/outside$n/keep-file")" precious
    check "#72-AC3 links inside a worktree: a nested link leaves its target's directory intact" test -d "$work/outside$n"
    check "#72-AC3 links inside a worktree: a link to the repository root leaves the main copy intact" test -d "$root/.git"
    check "#72-AC3 links inside a worktree: the main copy's files stay" test -f "$root/file.txt"
    check "#72-AC3 links inside a worktree: the main copy is untouched" main_untouched
    check "#72-AC3 links inside a worktree: git no longer lists it" unregistered "$wt"
}

test_ac3_outside_and_unregistered() {
    new_repo
    g worktree add -q -b hand "$work/hand$n"
    w rm hand
    check "#72-AC3.1 a worktree registered outside .claude/worktrees refuses (exit 1)" rc_is 1
    check "#72-AC3.10 outside: prints the path it resolved" says "$work/hand$n"
    check "#72-AC3.10 outside: prints the directory it must be under" says "$wtd"
    check "#72-AC3.1 outside: it stays registered" registered "$work/hand$n"
    check "#72-AC3.1 outside: its files stay" test -f "$work/hand$n/file.txt"
    w rm --force hand
    check "#72-AC3.1 outside, --force: still refuses (exit 1)" rc_is 1
    check "#72-AC3.1 outside, --force: still there" test -f "$work/hand$n/file.txt"

    new_repo
    mkdir -p "$wtd/feat-u"
    echo mine >"$wtd/feat-u/f"
    w rm feat/u
    check "#72-AC3.3 a directory under .claude/worktrees that git doesn't know refuses (exit 1)" rc_is 1
    check "#72-AC3.3 unregistered: says it is not a registered worktree" says "not a registered worktree"
    check "#72-AC3.10 unregistered: prints the resolved path" says "$wtd/feat-u"
    check "#72-AC3.3 unregistered: its content stays" eq "$(cat "$wtd/feat-u/f")" mine
    w rm --force feat/u
    check "#72-AC3.3 unregistered, --force: still refuses (exit 1)" rc_is 1
    check "#72-AC3.3 unregistered, --force: its content stays" eq "$(cat "$wtd/feat-u/f")" mine

    new_repo
    w rm main
    check "#72-AC3 the main copy's branch refuses (exit 1)" rc_is 1
    check "#72-AC3 the main copy: says it is the main working copy" says "main working copy"
    check "#72-AC3 the main copy: untouched" main_untouched
    w rm --force main
    check "#72-AC3 the main copy, --force: refuses (exit 1)" rc_is 1
    check "#72-AC3 the main copy, --force: untouched" main_untouched

    new_repo
    : >"$sd/realpath.log"
    plain_wt feat/rp
    w rm feat/rp
    check "#72-AC3.9 the removal never calls realpath (cd -P and pwd -P instead)" test ! -s "$sd/realpath.log"
    check "#72-AC3.9 the script has no realpath call" bash -c '! grep -q "realpath" "'"$script"'"'
}

# ---- #72-AC4: documentation, CI and lint --------------------------------------------------------------------------------

test_ac4_docs() {
    local ticket_flow="$tools/../.claude/skills/ticket-flow/SKILL.md" pr_review="$tools/../.claude/skills/pr-review/SKILL.md" wf="$tools/../Docs/workflow.md"
    local usage
    usage=$(bash "$script" 2>&1)
    check "#72-AC4 the usage shows add [--new] <branch>" grep -qF "add [--new] <branch>" <<<"$usage"
    check "#72-AC4 the usage shows rm <branch> [--force]" grep -qF "rm <branch> [--force]" <<<"$usage"
    check "#72-AC4 ticket-flow tells to add the worktree with tools/wt.sh add" grep -qF "tools/wt.sh add" "$ticket_flow"
    check "#72-AC4 ticket-flow tells to remove it with tools/wt.sh rm" grep -qF "tools/wt.sh rm" "$ticket_flow"
    # review checkouts moved to `wt.sh review` (#129): still outside the repository, never under .claude/worktrees
    check "#72-AC4 pr-review does not put a review checkout under .claude/worktrees" bash -c '! grep -qF "tools/wt.sh add" "'"$pr_review"'"'
    check "#72-AC4 workflow.md's review rule does not send the reviewer to tools/wt.sh add" bash -c '! grep -F "The review breaks a rule on purpose" "'"$wf"'" | grep -F "tools/wt.sh add" >/dev/null'
    check "#72-AC4 workflow.md lists detached HEAD among rm's refusals" bash -c 'grep -F "tools/wt.sh rm" "'"$wf"'" | grep -F "detached HEAD" >/dev/null'
    check "#72-AC4 workflow.md names tools/wt.sh add" grep -qF "tools/wt.sh add" "$wf"
    check "#72-AC4 workflow.md names tools/wt.sh rm" grep -qF "tools/wt.sh rm" "$wf"
    check "#72-AC4 workflow.md lists tools/tests/wt-tools.sh" grep -qF "tools/tests/wt-tools.sh" "$wf"
    check "#72-AC4 tools/tests/wt-tools.sh is in the set tools/tests/run-all.sh runs in the gate job" grep -qE "^parallel=\(([^)]* )?wt-tools[ )]" "$tools/tests/run-all.sh"
}

# ---- #129: review checkouts outside the repository ------------------------------------------------------------------------

RW="" PRSHA=""
# review_env: the default review root of the fixture's temporary HOME
review_env() {
    RW="$work/home/.cache/elysium-reviews"
    chmod -R u+rwx "$work/home/.cache" 2>/dev/null
    rm -rf -- "$work/home/.cache"
}
# pr_head <pr> [text]: a commit that exists only on origin, as refs/pull/<pr>/head (the local clone has to fetch it); sets PRSHA
pr_head() {
    local tree
    tree=$("$real_git" -C "$origin" rev-parse 'main^{tree}')
    PRSHA=$("$real_git" -C "$origin" commit-tree -p main -m "pr $1 ${2:-}" "$tree")
    "$real_git" -C "$origin" update-ref "refs/pull/$1/head" "$PRSHA"
}
# pr_trap <pr>: a PR head whose tree carries a .gitattributes filter and a .gitmodules file; the main repository's config
# defines the filter and its hooks directory has a post-checkout hook, each of which would leave a marker file if it ran
pr_trap() {
    local mk="$work/mk$n-$1"
    "$real_git" clone -q "$origin" "$mk"
    printf '* filter=evil\n' >"$mk/.gitattributes"
    printf '[submodule "x"]\n\tpath = x\n\turl = %s\n' "$origin" >"$mk/.gitmodules"
    echo content >"$mk/data.txt"
    "$real_git" -C "$mk" add -A
    "$real_git" -C "$mk" commit -qm trap
    PRSHA=$("$real_git" -C "$mk" rev-parse HEAD)
    "$real_git" -C "$mk" push -q origin "HEAD:refs/pull/$1/head"
    g config filter.evil.smudge "touch $work/filter-ran"
    g config filter.evil.process "touch $work/filter-ran"
    printf '#!/bin/sh\ntouch %s\n' "$work/hook-ran" >"$repo/.git/hooks/post-checkout"
    chmod +x "$repo/.git/hooks/post-checkout"
}
rev_dir() { printf '%s/elysium-review-%s-%s' "$RW" "$1" "${2:0:7}"; }
marker_of() { printf '%s/%s.marker' "$RW" "$(basename "$1")"; }
set_marker() { # <dir> <age in days> [pid]
    printf '%s %s\n' "$(($(date +%s) - $2 * 86400))" "${3:-999999}" >"$(marker_of "$1")"
}
mode_of() { find "$1" -maxdepth 0 -printf '%m' 2>/dev/null; }
detached_at() { [ "$("$real_git" -C "$1" rev-parse HEAD)" = "$2" ] && ! "$real_git" -C "$1" symbolic-ref -q HEAD >/dev/null; }
no_checkouts() { ! ls "$RW"/elysium-review-* >/dev/null 2>&1; }
no_review_locks() { [ ! -e "$RW/review.lock" ] && ! ls "$repo"/.git/wt-sh.review-*.lock >/dev/null 2>&1; }
git_lists() { g worktree list --porcelain | grep -xF "worktree $1" >/dev/null; }

test_129_ac1_add() {
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    local d
    d=$(rev_dir 7 "$PRSHA")
    check "#129-AC1 add: exit 0 and the first output line is the path elysium-review-<pr>-<sha7> under the root" bash -c '[ '"$rc"' -eq 0 ] && [ "$(head -1 <<<"$1")" = "'"$d"'" ]' _ "$out"
    check "#129-AC1 the checkout is detached at the commit" detached_at "$d" "$PRSHA"
    check "#129-AC1 git lists it as a worktree" git_lists "$d"
    check "#129-AC1 the root is created with mode 700" eq "$(mode_of "$RW")" 700
    check "#129-AC1 the root is outside the repository" bash -c 'case "'"$RW"'/" in "'"$repo"'/"*) false ;; *) true ;; esac'
    check "#129-AC1.10 the output names the path and the commit" bash -c 'grep -qF "'"$d"'" <<<"$1" && grep -qF "'"$PRSHA"'" <<<"$1"' _ "$out
$err"
    check "#129-AC1 nothing is made under .claude/worktrees" test ! -e "$wtd"
    check "#129-AC1 a marker file is written for prune" test -s "$(marker_of "$d")"
    check "#129-AC1 the main copy is unchanged" main_untouched
    check "#129-AC1 add runs git with hooks, fsmonitor and file protocol switched off" bash -c 'grep -q "core.hooksPath=/dev/null" "'"$sd"'/git.log" && grep -q "core.fsmonitor=false" "'"$sd"'/git.log" && grep -q "protocol.file.allow=never" "'"$sd"'/git.log"'

    w review add 7 "$PRSHA"
    check "#129-AC1.2 the same PR and commit again is refused, naming the checkout" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "'"$d"'" <<<"$1"' _ "$err"
    check "#129-AC1.2 ... and it is still the only checkout" eq "$(nwt)" 2
}

test_129_ac1_1_inputs() {
    new_repo
    review_env
    pr_head 7
    local bad
    for bad in 0 007 12345678 x "" -1 "1 2"; do
        w review add "$bad" "$PRSHA"
        check "#129-AC1.1 review add '$bad' <sha>: bad PR number, exit 2, nothing created" bash -c '[ '"$rc"' -eq 2 ] && [ ! -e "'"$RW"'" ]'
        w review rm "$bad"
        check "#129-AC2.1 review rm '$bad': refused before anything is touched (exit 2)" bash -c '[ '"$rc"' -eq 2 ] && [ ! -e "'"$RW"'" ] && [ ! -s "'"$sd"'/git.log" ]'
    done
    local up="${PRSHA^^}"
    for bad in "${PRSHA:0:7}" "$up" "${PRSHA:0:39}" "${PRSHA}0" "zzzz"; do
        w review add 7 "$bad"
        check "#129-AC1.1 sha '$bad' is not a full lower-case 40-character hex: exit 2, nothing created" bash -c '[ '"$rc"' -eq 2 ] && [ ! -e "'"$RW"'" ]'
    done
    w review add 7 0000000000000000000000000000000000000000
    check "#129-AC1.1 a well-formed SHA that is unknown: exit 1, no checkout" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(nwt)"' -eq 1 ]'
    local mine="$PRSHA"
    pr_head 9
    w review add 7 "$PRSHA"
    check "#129-AC1.1 a SHA that belongs to another PR: exit 1, no checkout" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(nwt)"' -eq 1 ]'
    w review add 8 "$mine"
    check "#129-AC1.1 a PR number with no refs/pull head: exit 1" rc_is 1
    w review
    check "#129-AC1.1 review with no mode: usage, exit 2" rc_is 2
    w review add 7
    check "#129-AC1.1 review add with no SHA: exit 2" rc_is 2
    w review frob 7
    check "#129-AC1.1 an unknown review mode: exit 2" rc_is 2
    w review rm
    check "#129-AC2.1 review rm with no PR: exit 2" rc_is 2
    w review prune 7
    check "#129-AC2.4 review prune takes no argument: exit 2" rc_is 2
}

test_129_ac1_3_state() {
    local other
    new_repo
    review_env
    pr_head 7
    other="$work/elsewhere$n"
    mkdir -p "$other" "$work/home/.cache"
    ln -s "$other" "$RW"
    w review add 7 "$PRSHA"
    check "#129-AC1.3 a root that is a symlink is refused, nothing written through it" bash -c '[ '"$rc"' -eq 1 ] && [ -z "$(ls -A "'"$other"'")" ]'
    check "#129-AC1.3 ... the refusal names the root" says "$RW"
    unlink "$RW"
    mv "$work/home/.cache" "$work/cache-real$n"
    ln -s "$work/cache-real$n" "$work/home/.cache"
    w review add 7 "$PRSHA"
    check "#129-AC1.3 a parent of the root that is a symlink is refused, nothing created behind it" bash -c '[ '"$rc"' -eq 1 ] && [ ! -e "'"$work"'/cache-real'"$n"'/elysium-reviews" ]'
    unlink "$work/home/.cache"
    mv "$work/cache-real$n" "$work/home/.cache"

    W_XDG="$repo/cache" w review add 7 "$PRSHA"
    check "#129-AC1.3 a root inside the repository is refused, nothing created there" bash -c '[ '"$rc"' -eq 1 ] && [ ! -e "'"$repo"'/cache/elysium-reviews" ]'
    mkdir -p "$RW"
    chmod 755 "$RW"
    w review add 7 "$PRSHA"
    check "#129-AC1.3 a root that is not mode 700 is refused" rc_is 1
    check "#129-AC1.3 ... and its mode is never tightened silently" eq "$(mode_of "$RW")" 755
    w review rm 7
    check "#129-AC2.8 rm refuses a root that is not mode 700 as well" rc_is 1
    chmod 700 "$RW"
    w review add 7 "$PRSHA"
    check "#129-AC1.2 an existing root with mode 700 is used" rc_is 0
}

test_129_ac1_5_concurrency() {
    local i rcs
    for i in 1 2 3; do
        new_repo
        review_env
        pr_head 7
        (runw "$work/c1" review add 7 "$PRSHA") &
        (runw "$work/c2" review add 7 "$PRSHA") &
        wait
        both_runs
        rcs="$rc"
        check "#129-AC1.5 [$i] two adds of one checkout: one exit 0, the other 0 or 1 ($rcs)" bash -c 'case "'"$rcs"'" in "0 0" | "0 1" | "1 0") true ;; *) false ;; esac'
        check "#129-AC1.5 [$i] exactly one checkout is registered and complete" bash -c '[ '"$(nwt)"' -eq 2 ] && [ -f "'"$(rev_dir 7 "$PRSHA")"'/file.txt" ]'
        check "#129-AC1.5 [$i] both locks are released" no_review_locks
    done
    new_repo
    review_env
    pr_head 7
    mkdir -p "$RW"
    chmod 700 "$RW"
    local dead
    true &
    dead=$!
    wait "$dead"
    echo "$dead" >"$RW/review.lock"
    w review add 7 "$PRSHA"
    check "#129-AC1.5 review.lock left by a run that is gone: refused, naming the lock, not taken over" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "'"$RW"'/review.lock" <<<"$1" && [ "$(cat "'"$RW"'/review.lock")" = "'"$dead"'" ]' _ "$err"
    check "#129-AC1.5 ... review.lock is taken first: no per-name lock was created" bash -c '! ls "'"$repo"'"/.git/wt-sh.review-*.lock >/dev/null 2>&1'
    unlink "$RW/review.lock"
    echo "$dead" >"$repo/.git/wt-sh.review-7.lock"
    w review add 7 "$PRSHA"
    check "#129-AC1.5 the per-name lock (review-<pr>) of a gone run: refused, naming it" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "wt-sh.review-7.lock" <<<"$1"' _ "$err"
    check "#129-AC1.5 ... and review.lock is released on the refusal" test ! -e "$RW/review.lock"
}

test_129_ac1_6_partial() {
    new_repo
    review_env
    pr_head 7
    WT_GIT_FAIL=network w review add 7 "$PRSHA"
    check "#129-AC1.6 a failing fetch: exit 1, no checkout directory, no registration" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(nwt)"' -eq 1 ]'
    check "#129-AC1.6 ... no checkout directory" no_checkouts
    WT_GIT_FAIL=add-partial w review add 7 "$PRSHA"
    check "#129-AC1.6 a checkout that fails half way leaves no directory and no registration" bash -c '[ '"$rc"' -eq 1 ] && [ ! -e "'"$(rev_dir 7 "$PRSHA")"'" ] && [ '"$(nwt)"' -eq 1 ]'
    check "#129-AC1.6 ... and no marker" bash -c '! ls "'"$RW"'"/*.marker >/dev/null 2>&1'
    check "#129-AC1.6 ... and no lock" no_review_locks
    w review add 7 "$head0"
    check "#129-AC1.6 a SHA that is not the PR's head (main's) is refused, naming the head; one fetch, no other network call" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "'"$PRSHA"'" <<<"$1" && [ "$(grep -cE "(^| )fetch( |$)" "'"$sd"'/git.log")" -eq 1 ] && ! grep -qE "(^| )ls-remote( |$)" "'"$sd"'/git.log"' _ "$err"
    w review add 7 "$PRSHA"
    check "#129-AC1.7 after the failures a plain run works" rc_is 0
}

test_129_ac1_8_permissions() {
    new_repo
    review_env
    pr_trap 7
    w review add 7 "$PRSHA"
    check "#129-AC1.8 add succeeds on a PR whose tree has a .gitattributes filter and a .gitmodules file" bash -c '[ '"$rc"' -eq 0 ] && [ -f "'"$(rev_dir 7 "$PRSHA")"'/data.txt" ]'
    check "#129-AC1.8 no repository hook ran during add" test ! -e "$work/hook-ran"
    check "#129-AC1.8 no smudge or process filter ran during add" test ! -e "$work/filter-ran"
    check "#129-AC1.8 no submodule was initialised or cloned" bash -c '[ ! -e "'"$repo"'/.git/modules" ] && [ ! -e "'"$(rev_dir 7 "$PRSHA")"'/x/.git" ]'
}

test_129_ac1_9_environment() {
    new_repo
    review_env
    pr_head 7
    local x="$work/xdg $n"
    mkdir -p "$x"
    W_XDG="$x" w review add 7 "$PRSHA"
    check "#129-AC1.9 XDG_CACHE_HOME set: the root is <XDG_CACHE_HOME>/elysium-reviews" bash -c '[ '"$rc"' -eq 0 ] && [ "$(head -1 <<<"$1")" = "'"$x"'/elysium-reviews/elysium-review-7-'"${PRSHA:0:7}"'" ]' _ "$out"
    check "#129-AC1.9 ... and the default root was not touched" test ! -e "$work/home/.cache"
    W_XDG="$x" w review rm 7
    check "#129-AC2.9 rm uses the same root" bash -c '[ '"$rc"' -eq 0 ] && grep -q "^removed: " <<<"$1"' _ "$out"
    mkdir -p "$work/home with spaces"
    W_HOME="$work/home with spaces" w review add 7 "$PRSHA"
    check "#129-AC1.9 a HOME with spaces works" bash -c '[ '"$rc"' -eq 0 ] && [ -d "'"$work"'/home with spaces/.cache/elysium-reviews/elysium-review-7-'"${PRSHA:0:7}"'" ]'
    W_XDG="relative/cache" w review add 7 "$PRSHA"
    check "#129-AC1.9 a relative XDG_CACHE_HOME is refused (exit 1), nothing created" bash -c '[ '"$rc"' -eq 1 ] && grep -q "XDG_CACHE_HOME" <<<"$1" && [ ! -e "'"$repo"'/relative" ]' _ "$err"
    W_XDG="relative/cache" w review rm 7
    check "#129-AC2.9 rm refuses a relative XDG_CACHE_HOME too" rc_is 1
    W_NO_HOME=1 w review add 7 "$PRSHA"
    check "#129-AC1.9 HOME unset: refused, naming XDG_CACHE_HOME" bash -c '[ '"$rc"' -eq 1 ] && grep -q "XDG_CACHE_HOME" <<<"$1"' _ "$err"
    W_NO_HOME=1 w review prune
    check "#129-AC2.9 prune with HOME unset is refused too" rc_is 1
}

test_129_ac2_rm() {
    new_repo
    review_env
    pr_head 7
    local sha1="$PRSHA" d1 d2 sha2 sha70
    pr_head 7 again
    sha2="$PRSHA"
    # two checkouts for PR 7 (the head moved once) and one for PR 70, whose name starts like PR 7's
    "$real_git" -C "$origin" update-ref refs/pull/7/head "$sha1"
    w review add 7 "$sha1"
    "$real_git" -C "$origin" update-ref refs/pull/7/head "$sha2"
    w review add 7 "$sha2"
    pr_head 70
    sha70="$PRSHA"
    w review add 70 "$sha70"
    d1=$(rev_dir 7 "$sha1")
    d2=$(rev_dir 7 "$sha2")
    echo dirty >"$d1/uncommitted.txt"
    echo keep >"$work/outside-file"
    ln -s "$work" "$d1/link-out"
    ln -s "$work/outside-file" "$d2/link-file"
    w review rm 7
    check "#129-AC2 rm removes every checkout of the PR (two SHAs), uncommitted files and links inside included: exit 0" bash -c '[ '"$rc"' -eq 0 ] && [ ! -e "'"$d1"'" ] && [ ! -e "'"$d2"'" ]'
    check "#129-AC2 ... and their registrations (main copy and PR 70 remain)" eq "$(nwt)" 2
    check "#129-AC2.10 the output lists each path removed" bash -c 'grep -qF "removed: '"$d1"'" <<<"$1" && grep -qF "removed: '"$d2"'" <<<"$1"' _ "$out"
    check "#129-AC2.8 a link inside a checkout is never followed: the outside targets are unchanged" bash -c '[ "$(cat "'"$work"'/outside-file")" = keep ] && [ -d "'"$work"'/home" ]'
    check "#129-AC2 another PR's checkout (PR 70) is untouched" detached_at "$(rev_dir 70 "$sha70")" "$sha70"
    check "#129-AC2 the markers of the removed checkouts are gone, PR 70's stays" bash -c '! ls "'"$RW"'"/elysium-review-7-*.marker >/dev/null 2>&1 && [ -f "'"$(marker_of "$(rev_dir 70 "$sha70")")"'" ]'
    check "#129-AC2 rm also deletes the local ref add fetched for the PR" bash -c '! "'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-7 >/dev/null'
    check "#129-AC2 ... and keeps PR 70's ref" bash -c '"'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-70 >/dev/null'
    w review rm 7
    check "#129-AC2.2 a PR with no checkout: exit 0, nothing to remove" bash -c '[ '"$rc"' -eq 0 ] && grep -qF "nothing to remove" <<<"$1"' _ "$out"
    check "#129-AC2.7 a second rm changes nothing else" test -d "$(rev_dir 70 "$sha70")"

    new_repo
    review_env
    w review rm 7
    check "#129-AC2.2 no root at all: exit 0, nothing to remove, the root is not created" bash -c '[ '"$rc"' -eq 0 ] && grep -qF "nothing to remove" <<<"$1" && [ ! -e "'"$RW"'" ]' _ "$out"
}

test_129_ac2_3_state() {
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    local d
    d=$(rev_dir 7 "$PRSHA")
    plain_wt feat/neighbour
    rm -rf "$d"
    w review rm 7
    check "#129-AC2.3 a registration whose directory is already gone is cleared (exit 0)" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(git_lists "$d" && echo yes || echo no)"' = no ]'
    check "#129-AC2.3 ... only that worktree's admin entry: the neighbour's registration stays" git_lists "$wt"
    check "#129-AC2.3 ... and the marker is gone" test ! -e "$(marker_of "$d")"
}

test_129_ac2_6_partial() {
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    local d
    d=$(rev_dir 7 "$PRSHA")
    WT_GIT_FAIL=remove-keep-dir w review rm 7
    check "#129-AC2.6 git drops the registration but not the directory: the rest is deleted here, exit 0" bash -c '[ '"$rc"' -eq 0 ] && [ ! -e "'"$d"'" ] && [ '"$(nwt)"' -eq 1 ]'
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    d=$(rev_dir 7 "$PRSHA")
    WT_GIT_FAIL=remove-after-delete w review rm 7
    check "#129-AC2.6 git deletes the directory but fails: only that registration is cleared, exit 0" bash -c '[ '"$rc"' -eq 0 ] && [ ! -e "'"$d"'" ] && [ '"$(nwt)"' -eq 1 ]'
}

test_129_ac2_8_permissions() {
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    local d victim="$work/victim$n"
    d=$(rev_dir 7 "$PRSHA")
    mkdir -p "$victim"
    echo precious >"$victim/data"
    rm -rf "$d"
    ln -s "$victim" "$d"
    w review rm 7
    check "#129-AC2.8 a symlink swapped into the root after add is refused (exit 1), the target untouched" bash -c '[ '"$rc"' -eq 1 ] && [ "$(cat "'"$victim"'/data")" = precious ] && [ -L "'"$d"'" ]'
    check "#129-AC2.8 ... the refusal names the path" says "$d"
    unlink "$d"
    rm -rf "$RW"
    ln -s "$victim" "$RW"
    w review rm 7
    check "#129-AC2.8 a root swapped for a symlink is refused, the target untouched" bash -c '[ '"$rc"' -eq 1 ] && [ "$(cat "'"$victim"'/data")" = precious ]'
}

test_129_ac2_4_prune() {
    new_repo
    review_env
    local d6 d8 dl dp dn alive
    pr_head 6
    w review add 6 "$PRSHA"
    d6=$(rev_dir 6 "$PRSHA")
    pr_head 8
    w review add 8 "$PRSHA"
    d8=$(rev_dir 8 "$PRSHA")
    pr_head 9
    w review add 9 "$PRSHA"
    dl=$(rev_dir 9 "$PRSHA")
    pr_head 10
    w review add 10 "$PRSHA"
    dp=$(rev_dir 10 "$PRSHA")
    pr_head 11
    w review add 11 "$PRSHA"
    dn=$(rev_dir 11 "$PRSHA")
    sleep 60 &
    alive=$!
    set_marker "$d6" 6
    set_marker "$d8" 8
    set_marker "$dl" 9
    set_marker "$dp" 9 "$alive"
    unlink "$(marker_of "$dn")"
    # the directory's own time is old or recent: only the marker counts
    touch -d '30 days ago' "$d6"
    touch "$d8"
    echo "$$" >"$repo/.git/wt-sh.review-9.lock"
    w review prune
    check "#129-AC2.4 prune: exit 0" rc_is 0
    check "#129-AC2.4 a checkout whose marker is 8 days old is removed (the directory's own mtime is recent)" test ! -e "$d8"
    check "#129-AC2.4 ... with its registration and marker" bash -c '[ '"$(git_lists "$d8" && echo yes || echo no)"' = no ] && [ ! -e "'"$(marker_of "$d8")"'" ]'
    check "#129-AC2.4 a checkout whose marker is 6 days old is kept (the directory's own mtime is 30 days old)" test -d "$d6"
    check "#129-AC2.4 a checkout whose lock is held is never pruned" test -d "$dl"
    check "#129-AC2.4 a checkout whose marker pid is alive is never pruned" test -d "$dp"
    check "#129-AC2.4 a checkout with no marker is kept (its age is unknown)" test -d "$dn"
    check "#129-AC2.10 prune lists each path removed" bash -c 'grep -qF "removed: '"$d8"'" <<<"$1" && ! grep -qF "'"$d6"'" <<<"$1"' _ "$out"
    kill "$alive" 2>/dev/null
    unlink "$repo/.git/wt-sh.review-9.lock"
    w review prune
    check "#129-AC2 prune also deletes the ref of the PR it pruned, and keeps the others" bash -c '! "'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-8 >/dev/null && "'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-6 >/dev/null'
    check "#129-AC2.7 a second prune with nothing older exits 0 and keeps the rest" bash -c '[ '"$rc"' -eq 0 ] && [ -d "'"$d6"'" ]'
    check "#129-AC2.4 prune's own lock is released" test ! -e "$RW/review.lock"
}

test_129_ac1_head() {
    new_repo
    review_env
    pr_head 7
    local old="$PRSHA" tree child
    tree=$("$real_git" -C "$origin" rev-parse 'main^{tree}')
    child=$("$real_git" -C "$origin" commit-tree -p "$old" -m child "$tree")
    "$real_git" -C "$origin" update-ref refs/pull/7/head "$child"
    w review add 7 "$old"
    check "#129-AC1 an older commit of the PR is refused, naming the current head, nothing created" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "'"$child"'" <<<"$1" && [ '"$(nwt)"' -eq 1 ]' _ "$err"
    check "#129-AC1 ... and the output shows no checkout path" test ! -d "$(rev_dir 7 "$old")"
    w review add 7 "$child"
    check "#129-AC1 the current head is accepted" bash -c '[ '"$rc"' -eq 0 ] && [ -d "'"$(rev_dir 7 "$child")"'" ]'
}

test_129_ac2_links_modes() {
    # a link to a directory outside the root, inside a read-only checkout: the chmod step must not follow it (find -L would
    # make the outside directory writable); with git's own removal failing, that step is the one that runs
    local mode fault
    for mode in rm prune; do
        for fault in remove-keep-dir ""; do
            new_repo
            review_env
            pr_head 7
            w review add 7 "$PRSHA"
            local d outside="$work/outside$n"
            d=$(rev_dir 7 "$PRSHA")
            mkdir -p "$outside/sub"
            echo keep >"$outside/sub/f"
            chmod 500 "$outside/sub" "$outside"
            ln -s "$outside" "$d/link-out"
            chmod -R a-w "$d" 2>/dev/null
            if [ "$mode" = rm ]; then
                WT_GIT_FAIL="$fault" w review rm 7
            else
                set_marker "$d" 9
                WT_GIT_FAIL="$fault" w review prune
            fi
            check "#129-AC2.8 [$mode${fault:+, git removal fails}] a read-only checkout with a link to a 500 directory is removed" bash -c '[ ! -e "'"$d"'" ]'
            check "#129-AC2.8 [$mode${fault:+, git removal fails}] the directory behind the link keeps its mode (never chmodded through the link)" bash -c '[ "$(find "'"$outside"'" -maxdepth 0 -printf %m)" = 500 ] && [ "$(find "'"$outside"'/sub" -maxdepth 0 -printf %m)" = 500 ] && [ "$(cat "'"$outside"'/sub/f")" = keep ]'
            chmod -R u+rwx "$outside"
        done
    done
}

test_129_ac1_5_lock_order() {
    # review.lock is taken before the per-name lock: while the per-name lock is held by someone else, add already holds review.lock
    new_repo
    review_env
    pr_head 7
    sleep 30 &
    local holder=$! i
    mkdir -p "$RW"
    chmod 700 "$RW"
    echo "$holder" >"$repo/.git/wt-sh.review-7.lock"
    (runw "$work/c1" review add 7 "$PRSHA") &
    local runner=$!
    for i in $(seq 1 50); do
        [ -s "$RW/review.lock" ] && break
        sleep 0.1
    done
    check "#129-AC1.5 add holds review.lock while it waits for the per-name lock" test -s "$RW/review.lock"
    unlink "$repo/.git/wt-sh.review-7.lock"
    wait "$runner"
    kill "$holder" 2>/dev/null
    check "#129-AC1.5 ... and goes on once the per-name lock is free" bash -c '[ "$(cat "'"$work"'/c1.rc")" = 0 ] && [ -d "'"$(rev_dir 7 "$PRSHA")"'" ]'
    check "#129-AC1.5 ... releasing both locks" no_review_locks
}

test_129_labels() {
    new_repo
    review_env
    pr_head 7
    local sha="$PRSHA" dn dc ds
    dn=$(rev_dir 7 "$sha")
    dc="$dn-code"
    ds="$dn-security"
    w review add 7 "$sha" --as code
    check "#129-AC1 add --as code: the path is elysium-review-<pr>-<sha7>-code, detached at the commit" bash -c '[ '"$rc"' -eq 0 ] && [ "$(head -1 <<<"$1")" = "'"$dc"'" ]' _ "$out"
    check "#129-AC1 ... detached at the commit, with its own marker" bash -c '"'"$real_git"'" -C "'"$dc"'" rev-parse HEAD | grep -x "'"$sha"'" >/dev/null && [ -s "'"$(marker_of "$dc")"'" ]'
    w review add 7 "$sha" --as security
    check "#129-AC1.2 the same PR and SHA with another label is a separate checkout" bash -c '[ '"$rc"' -eq 0 ] && [ -d "'"$dc"'" ] && [ -d "'"$ds"'" ]'
    w review add 7 "$sha"
    check "#129-AC1.2 ... and so is the same PR and SHA with no label" bash -c '[ '"$rc"' -eq 0 ] && [ -d "'"$dn"'" ]'
    w review add 7 "$sha" --as code
    check "#129-AC1.2 the same PR, SHA and label again is refused, naming the checkout" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "'"$dc"'" <<<"$1"' _ "$err"
    check "#129-AC1.2 ... and the hint removes only that label's checkout: review rm 7 --as code" grep -qF "review rm 7 --as code" <<<"$err"
    w review add 7 "$sha"
    check "#129-AC1.2 ... without a label the hint is plain review rm 7" bash -c 'grep -qF "review rm 7 removes" <<<"$1" && ! grep -qF -- "--as" <<<"$1"' _ "$err"
    local bad
    for bad in Code code1 "" toolonglabelname123 -x "a b" "c/d"; do
        w review add 7 "$sha" --as "$bad"
        check "#129-AC1.2 an invalid label '$bad' is refused (exit 2)" rc_is 2
        w review rm 7 --as "$bad"
        check "#129-AC2.1 review rm with an invalid label '$bad': exit 2, nothing touched" bash -c '[ '"$rc"' -eq 2 ] && [ -d "'"$dc"'" ]'
    done
    w review add 7 "$sha" --as
    check "#129-AC1.2 --as without a label: exit 2" rc_is 2
    w review add 7 --as code "$sha" extra
    check "#129-AC1.2 a stray argument: exit 2" rc_is 2
    w review rm 7 --as code
    check "#129-AC2 rm --as code removes only that label's checkout" bash -c '[ '"$rc"' -eq 0 ] && [ ! -e "'"$dc"'" ] && [ -d "'"$ds"'" ] && [ -d "'"$dn"'" ] && [ ! -e "'"$(marker_of "$dc")"'" ]'
    check "#129-AC2 ... and the fetched ref stays while a checkout of the PR is left" bash -c '"'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-7 >/dev/null'
    w review rm 7 --as docs
    check "#129-AC2.2 rm --as with no such checkout: exit 0, nothing to remove, the others stay" bash -c '[ '"$rc"' -eq 0 ] && grep -qF "nothing to remove" <<<"$1" && [ -d "'"$ds"'" ]' _ "$out"
    w review rm 7
    check "#129-AC2 rm without --as removes every checkout of the PR, labelled or not" bash -c '[ '"$rc"' -eq 0 ] && [ ! -e "'"$ds"'" ] && [ ! -e "'"$dn"'" ]'
    check "#129-AC2 ... and now the fetched ref is deleted" bash -c '! "'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-7 >/dev/null'
}

test_129_labels_prune() {
    new_repo
    review_env
    pr_head 7
    local sha="$PRSHA" dc ds
    dc="$(rev_dir 7 "$sha")-code"
    ds="$(rev_dir 7 "$sha")-security"
    w review add 7 "$sha" --as code
    w review add 7 "$sha" --as security
    set_marker "$dc" 9
    set_marker "$ds" 1
    w review prune
    check "#129-AC2.4 prune works per checkout: the old labelled one goes, the young one stays" bash -c '[ ! -e "'"$dc"'" ] && [ -d "'"$ds"'" ]'
    check "#129-AC2 ... the ref stays while a checkout of the PR is left" bash -c '"'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-7 >/dev/null'
    set_marker "$ds" 9
    w review prune
    check "#129-AC2 once prune removed the last one the ref is deleted" bash -c '[ ! -e "'"$ds"'" ] && ! "'"$real_git"'" -C "'"$repo"'" rev-parse -q --verify refs/elysium-review/pr-7 >/dev/null'
}

# ---- #168: the lock is retried when its holder releases it mid-check ------------------------------------------------------

# load: CPU load for a test, as many busy loops as cores; stop_load ends them (and the suite's EXIT trap, on any exit)
start_load() {
    local i
    for ((i = 0; i < $(nproc); i++)); do
        (while :; do :; done) &
        LOAD_PIDS+=($!)
    done
}
stop_load() {
    kill "${LOAD_PIDS[@]}" 2>/dev/null
    wait "${LOAD_PIDS[@]}" 2>/dev/null
    LOAD_PIDS=()
}

test_168_ac2_unwritable() {
    [ "$(id -u)" -ne 0 ] || { echo "note: skipped as root (a directory without write permission is writable to root)"; return 0; }
    new_repo
    g branch feat/ro
    chmod 555 "$repo/.git"
    local t0 t1
    t0=$(date +%s)
    w add feat/ro
    t1=$(date +%s)
    chmod 755 "$repo/.git"
    check "#168-AC2 an unwritable lock directory is refused up front: exit 1, 'not writable', the lock named, nothing changed" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "not writable" <<<"$1" && grep -qF "wt-sh.feat-ro.lock" <<<"$1"' _ "$err"
    check "#168-AC2 ... before the first try: no wait" bash -c '[ '"$((t1 - t0))"' -lt 3 ]'
    check "#168-AC2 ... nothing created" is_empty_or_absent "$wtd"
    new_repo
    review_env
    pr_head 7
    w review add 7 "$PRSHA"
    check "#168-AC2 (control) a writable directory works" rc_is 0
}

test_168_ac1_5_repeat() {
    # twenty rounds in a row of twelve parallel runs on one name under CPU load (add on odd rounds, rm of an existing worktree on
    # even ones): only exit 0 or a refusal that names the real cause, never "cannot be read" or "not writable"
    local round k bad=0 fails=0 pids=() cmd why=""
    start_load
    for round in $(seq 1 20); do
        new_repo
        cmd=add
        if [ $((round % 2)) -eq 0 ]; then
            plain_wt feat/q
            cmd="rm"
        else
            g branch feat/q
        fi
        pids=()
        for k in $(seq 1 12); do
            (runw "$work/p$k" "$cmd" feat/q) &
            pids+=($!)
        done
        wait "${pids[@]}"
        for k in $(seq 1 12); do
            rc=$(<"$work/p$k.rc")
            case "$rc" in
                0) ;;
                1) grep -qF "already exists" "$work/p$k.err" || grep -qF "another wt.sh run holds" "$work/p$k.err" || grep -qF "already checked out" "$work/p$k.err" || bad=1 ;;
                *) bad=1 ;;
            esac
            if grep -qE "cannot be read|not writable|cannot create the lock|is empty" "$work/p$k.err"; then bad=1; fi
            if [ "$bad" -ne 0 ] && [ -z "$why" ]; then why="[round $round, $cmd, run $k: rc=$rc: $(head -c 200 "$work/p$k.err")]"; fi
        done
        if [ -e "$repo/.git/wt-sh.feat-q.lock" ]; then bad=1; why="$why [round $round: the lock is left]"; fi
        if [ "$bad" -ne 0 ]; then fails=$((fails + 1)); fi
        bad=0
    done
    stop_load
    check "#168-AC1.5 twenty rounds in a row of twelve parallel runs on one name under CPU load: no wrong refusal, the lock released ($fails bad rounds$why)" eq "$fails" 0
}

# bg_run <name> <args...>: runs wt.sh in the background in the current repository, with the lock stub of $WT_LOCK_STUB if set
bg_run() {
    local prefix="$work/$1"
    shift
    (W_TIMEOUT=40 runw "$prefix" "$@") &
    BG_PIDS+=($!)
}
BG_PIDS=()

test_168_ac1_2_waits() {
    # four ten-second waits, side by side, each in its own repository
    [ "$(id -u)" -ne 0 ] || { echo "note: skipped as root (an unreadable lock needs a non-root user)"; return 0; }
    local t0 t1 e
    BG_PIDS=()
    t0=$(date +%s)
    # 1: a lock that vanishes between the failed create and the read, on every one of the 100 tries
    new_repo; g branch feat/v; V_REPO="$repo"
    WT_LOCK_STUB=vanish bg_run v add feat/v
    # 2: the same for the review lock
    new_repo; pr_head 7; R_RW="$work/xdg-r$n/elysium-reviews"
    mkdir -p "$R_RW"; chmod 700 "$R_RW"
    W_XDG="$work/xdg-r$n" WT_LOCK_STUB=vanish bg_run r review add 7 "$PRSHA"
    # 3: empty reads of different holders, each followed by a vanished lock: they never add up to "is empty"
    new_repo; g branch feat/f
    WT_LOCK_STUB=flaky bg_run f add feat/f
    # 4: a review lock that stays unreadable
    new_repo; pr_head 8; U_RW="$work/xdg-u$n/elysium-reviews"
    mkdir -p "$U_RW"; chmod 700 "$U_RW"
    echo 1 >"$U_RW/review.lock"; chmod 000 "$U_RW/review.lock"
    W_XDG="$work/xdg-u$n" bg_run u review add 8 "$PRSHA"
    wait "${BG_PIDS[@]}"
    t1=$(date +%s)
    chmod 644 "$U_RW/review.lock"
    e=$(<"$work/v.err")
    check "#168-AC1.2 a lock that vanishes on every one of the 100 tries ends with the 'another wt.sh run holds' refusal (exit 1)" bash -c '[ "$(cat "'"$work"'/v.rc")" -eq 1 ] && grep -qF "another wt.sh run holds" <<<"$1" && ! grep -qE "cannot be read|not writable|cannot create|is empty" <<<"$1"' _ "$e"
    check "#168-AC1.4 ... after the full wait (8 to 25 s with the other waits alongside)" bash -c '[ '"$((t1 - t0))"' -ge 8 ] && [ '"$((t1 - t0))"' -le 25 ]'
    check "#168-AC1.2 nothing was created for it" bash -c '[ ! -e "'"$V_REPO"'/.claude/worktrees" ] || [ -z "$(ls -A "'"$V_REPO"'/.claude/worktrees")" ]'
    check "#168-AC1.2 the same for the review lock: the 'holds' refusal, never 'cannot create'" bash -c '[ "$(cat "'"$work"'/r.rc")" -eq 1 ] && grep -qF "another wt.sh run holds" "'"$work"'/r.err" && ! grep -qE "cannot be read|not writable|cannot create|is empty" "'"$work"'/r.err"'
    check "#168-AC1.2 ... and no review checkout was made" bash -c '! ls "'"$R_RW"'"/elysium-review-* >/dev/null 2>&1'
    check "#168-AC1.2 an empty read followed by a vanished lock, over and over, never adds up to 'is empty' (the count restarts when the lock is gone)" bash -c '[ "$(cat "'"$work"'/f.rc")" -eq 1 ] && grep -qF "another wt.sh run holds" "'"$work"'/f.err" && ! grep -qF "is empty" "'"$work"'/f.err"'
    check "#168-AC1.10 a review lock that is still there and unreadable after the wait ends with 'cannot be read', naming the lock" bash -c '[ "$(cat "'"$work"'/u.rc")" -eq 1 ] && grep -qF "cannot be read" "'"$work"'/u.err" && grep -qF "'"$U_RW"'/review.lock" "'"$work"'/u.err"'
}

test_168_ac1_8_symlink() {
    # a symlinked lock is refused by name, at once, and never followed: not even when the target is no regular file (noclobber
    # would write into /dev/null, and a FIFO blocks a read), and the refusal is the symlink one, not "holds" after a wait
    local kind lock target which fifo
    for which in name review; do
        for kind in dead devnull fifo; do
            new_repo
            if [ "$which" = name ]; then
                g branch feat/sl
                lock="$repo/.git/wt-sh.feat-sl.lock"
            else
                review_env
                pr_head 7
                mkdir -p "$RW"
                chmod 700 "$RW"
                lock="$RW/review.lock"
            fi
            target="$work/lock-target$n"
            case "$kind" in
                dead)
                    true &
                    local gone=$!
                    wait "$gone"
                    echo "$gone" >"$target"
                    ;;
                devnull) target=/dev/null ;;
                fifo) mkfifo "$target" ;;
            esac
            ln -s "$target" "$lock"
            local t0 t1
            t0=$(date +%s)
            if [ "$which" = name ]; then W_TIMEOUT=20 w add feat/sl; else W_TIMEOUT=20 w review add 7 "$PRSHA"; fi
            t1=$(date +%s)
            check "#168-AC1.8 [$which lock -> $kind] a symlinked lock is refused by name ('is a symlink', exit 1) without waiting" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "is a symlink" <<<"$1" && grep -qF "'"$lock"'" <<<"$1" && [ '"$((t1 - t0))"' -lt 5 ]' _ "$err"
            check "#168-AC1.8 [$which lock -> $kind] it is never followed: the target is untouched and the link is still there" bash -c '[ -L "'"$lock"'" ] && { [ "'"$kind"'" != dead ] || [ "$(cat "'"$target"'")" = "'"$gone"'" ]; } && { [ "'"$kind"'" != devnull ] || [ ! -s /dev/null ]; }'
            check "#168-AC1.8 [$which lock -> $kind] nothing was created" bash -c '[ "'"$which"'" = review ] && ! ls "'"$RW"'"/elysium-review-* >/dev/null 2>&1 || { [ "'"$which"'" = name ] && { [ ! -e "'"$wtd"'" ] || [ -z "$(ls -A "'"$wtd"'")" ]; }; }'
            unlink "$lock"
        done
    done
    # a FIFO (not a link) at the lock path: refused, not read
    new_repo
    g branch feat/ff
    fifo="$repo/.git/wt-sh.feat-ff.lock"
    mkfifo "$fifo"
    W_TIMEOUT=20 w add feat/ff
    check "#168-AC1.8 a FIFO at the lock path is refused as no regular file, without blocking" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "not a regular file" <<<"$1"' _ "$err"
    unlink "$fifo"
}

test_168_ac1_8_temp_file() {
    # the temporary file the pid is written to is created exclusively under a random name (mktemp): no predictable name to plant
    # a link at or to leave a stale file at, and it never outlives the run
    local src lockp
    new_repo
    g branch feat/t1
    WT_LOCK_STUB=record w add feat/t1
    lockp="$repo/.git/wt-sh.feat-t1.lock"
    src=$(awk -v l="$lockp" '$2 == l {print $1}' "$sd/lnlog" | head -1)
    check "#168-AC1.8 add succeeds and the lock is created by linking a temporary file" bash -c '[ '"$rc"' -eq 0 ] && [ -n "'"$src"'" ]'
    check "#168-AC1.8 the temporary file has no predictable name (not <lock>.<pid>.tmp)" bash -c '! [[ "'"$src"'" =~ \.[0-9]+\.tmp$ ]] && [[ "'"$src"'" == "'"$lockp"'".* ]]'
    check "#168-AC1.8 no temporary file or lock is left behind" bash -c '! ls "'"$repo"'"/.git/wt-sh.* >/dev/null 2>&1'
    # a symlink planted at the old predictable name does not matter any more: sweep a range of pids
    new_repo
    g branch feat/t2
    lockp="$repo/.git/wt-sh.feat-t2.lock"
    local k decoy="$work/decoy-fifo$n"
    mkfifo "$decoy"
    for k in $(seq "$(($$ - 200))" "$(($$ + 3000))"); do ln -s "$decoy" "$lockp.$k.tmp"; done
    WT_LOCK_STUB=record W_TIMEOUT=30 w add feat/t2
    src=$(awk -v l="$lockp" '$2 == l {print $1}' "$sd/lnlog" | head -1)
    check "#168-AC1.8 planted links at <lock>.<pid>.tmp are not used: the lock is linked from another, regular file, and the run succeeds" bash -c '[ '"$rc"' -eq 0 ] && [ -n "'"$src"'" ] && [ ! -L "'"$src"'" ] && ! [ -L "'"$lockp"'" ]'
    # a stale temporary file of an earlier run never blocks a create
    new_repo
    g branch feat/t3
    lockp="$repo/.git/wt-sh.feat-t3.lock"
    : >"$lockp.stale"
    for k in $(seq "$(($$ - 200))" "$(($$ + 3000))"); do : >"$lockp.$k.tmp"; done
    w add feat/t3
    check "#168-AC1.8 stale temporary files next to the lock never block a create: add succeeds without waiting" rc_is 0
    # a run killed between the temporary file and the link leaves nothing
    new_repo
    g branch feat/t4
    (WT_LOCK_STUB=hang W_TIMEOUT=60 runw "$work/h" add feat/t4) &
    local bgp=$! i
    for i in $(seq 1 100); do [ -s "$sd/ln.pid" ] && break; sleep 0.1; done
    check "#168-AC1.8 (setup) the run reached the link step" test -s "$sd/ln.pid"
    kill -TERM "$(cat "$sd/ln.pid")" 2>/dev/null
    kill "$(cat "$sd/ln.sleep")" 2>/dev/null
    wait "$bgp"
    check "#168-AC1.8 a run killed after the temporary file was made leaves no temporary file behind" bash -c '! ls "'"$repo"'"/.git/wt-sh.feat-t4.lock.* >/dev/null 2>&1'
}

test_168_ac1_10_last_try() {
    # the lock is gone when read and has been re-created by the next holder by the time the run looks again, on the last try as on
    # every other: that is a holder, not an unreadable lock
    new_repo
    g branch feat/lt
    WT_LOCK_STUB=recreate W_TIMEOUT=40 w add feat/lt
    check "#168-AC1.10 a lock that is readable when looked at again ends with the 'holds' refusal, not 'cannot be read' (per-name lock)" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "another wt.sh run holds" <<<"$1" && ! grep -qF "cannot be read" <<<"$1"' _ "$err"
    new_repo
    pr_head 7
    mkdir -p "$work/xdg-lt$n/elysium-reviews"
    chmod 700 "$work/xdg-lt$n/elysium-reviews"
    W_XDG="$work/xdg-lt$n" WT_LOCK_STUB=recreate W_TIMEOUT=40 w review add 7 "$PRSHA"
    check "#168-AC1.10 the same for the review lock" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "another wt.sh run holds" <<<"$1" && ! grep -qF "cannot be read" <<<"$1"' _ "$err"
}

# ---- #129-AC3: the docs ----------------------------------------------------------------------------------------------------

test_129_ac3_docs() {
    local pr_review="$tools/../.claude/skills/pr-review/SKILL.md" wf="$tools/../Docs/workflow.md" usage
    usage=$(bash "$script" 2>&1)
    check "#129-AC1 the usage shows review add <pr> <sha> [--as <label>]" grep -qF "review add <pr> <sha> [--as <label>]" <<<"$usage"
    check "#129-AC2 the usage shows review rm <pr> [--as <label>] and review prune" bash -c 'grep -qF "review rm <pr> [--as <label>]" <<<"$1" && grep -qF "review prune" <<<"$1"' _ "$usage"
    check "#129-AC3 pr-review uses tools/wt.sh review add" grep -qF "tools/wt.sh review add" "$pr_review"
    check "#129-AC3 pr-review uses tools/wt.sh review rm" grep -qF "tools/wt.sh review rm" "$pr_review"
    check "#129-AC3 pr-review has no hand-made checkout under /tmp" bash -c '! grep -qF "worktree add --detach" "$1" && ! grep -qF "/tmp}/tmp/review-pr" "$1"' _ "$pr_review"
    check "#129-AC3 pr-review says review commands run against that path while the session stays in the main copy" grep -qi "session stays in the main" "$pr_review"
    check "#129-AC3 pr-review names the labels: --as code, --as security and --as docs" bash -c 'grep -qF -- "--as code" "$1" && grep -qF -- "--as security" "$1" && grep -qF -- "--as docs" "$1"' _ "$pr_review"
    check "#129-AC3 workflow.md rule 9 names --as" grep -qF -- "--as" "$wf"
    check "#129-AC3 workflow.md names tools/wt.sh review add and review rm" bash -c 'grep -qF "tools/wt.sh review add" "$1" && grep -qF "tools/wt.sh review rm" "$1"' _ "$wf"
}

test_lint() {
    if command -v shellcheck >/dev/null; then
        check "#72-AC4 shellcheck: script, test file and stubs" shellcheck -x "$script" "$tools/tests/wt-tools.sh" "$stubs/git" "$stubs/gh" "$stubs/realpath" "$stubs/rm" "$stubs/cat" "$stubs/ln"
    else
        echo "note: shellcheck is not installed here; run it on the script, test file and stubs (CI image has it)"
    fi
}

all_tests=(test_ac1_add test_ac1_1_inputs test_ac1_2_boundaries test_ac1_3_state test_ac1_5_concurrency test_ac1_6_partial test_ac1_9_environment test_ac1_decoy_tags test_ac1_9_git_environment \
    test_ac1_10_observability test_ac1_8_permissions test_ac2_clean test_ac2_2_boundaries test_ac2_3_state test_ac2_1_inputs test_ac2_5_concurrency \
    test_ac2_6_partial test_ac2_7_idempotence test_ac2_9_environment test_ac2_10_observability test_ac3_symlinks test_ac3_rm_symlinked_parents test_ac3_links_inside test_ac3_outside_and_unregistered \
    test_ac4_docs test_129_ac1_add test_129_ac1_1_inputs test_129_ac1_3_state test_129_ac1_5_concurrency test_129_ac1_6_partial \
    test_129_ac1_head test_129_ac1_8_permissions test_129_ac1_9_environment test_129_ac2_rm test_129_ac2_3_state test_129_ac2_6_partial test_129_ac2_8_permissions \
    test_129_ac2_4_prune test_129_ac2_links_modes test_129_ac1_5_lock_order test_129_labels test_129_labels_prune test_168_ac1_2_waits test_168_ac2_unwritable test_168_ac1_8_symlink test_168_ac1_8_temp_file test_168_ac1_10_last_try test_168_ac1_5_repeat test_129_ac3_docs test_lint)
# with arguments, only those test functions run (while iterating on one fix)
[ "$#" -eq 0 ] || all_tests=("$@")
for fn in "${all_tests[@]}"; do
    echo "== $fn"
    filter_run "$fn"
done

echo
echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
