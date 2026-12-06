#!/usr/bin/env bash
# Tests for tools/progress.sh (issue #149): the per-worktree progress note. Every case runs against a fresh fixture
# repository with a worktree under .claude/worktrees/, all inside one temporary directory; nothing touches the real
# repository, no case reaches GitHub, and docker is a stub. Each check cites the criterion it covers (#149-AC<n>[.<m>]).
# Run from anywhere: tools/tests/progress-tools.sh (VERBOSE=1 also shows the output of passing cases)
# shellcheck disable=SC2016,SC1010 # some checks pass strings with literal $( ) and backticks on purpose; `done` is a subcommand here, quoted or not
set -uo pipefail

tools="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$tools/progress.sh"
stubs="$tools/tests/progress-stubs"
real_git="$(command -v git)"
real_mv="$(command -v mv)"
work="$(mktemp -d /tmp/progress.XXXXXX)"
trap 'chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"' EXIT
# shellcheck source=lib/filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/filter.sh"
pass=0
failed=0

case "$work" in
    /tmp/progress.*) ;;
    *) echo "Refusing to run: the work directory $work is not a fresh temporary directory" >&2; exit 1 ;;
esac
work="$(cd -P "$work" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$work"
export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
mkdir -p "$work/home"

# ---- fixtures ---------------------------------------------------------------------------------------------------

n=0
repo="" wt="" sd="" note=""

g() { "$real_git" -C "$repo" "$@"; }
gw() { "$real_git" -C "$wt" "$@"; }

# new_wt <branch>: a repository with one commit on main, and the branch checked out in a worktree under .claude/worktrees/
new_wt() {
    local b="$1"
    n=$((n + 1))
    repo="$work/r$n"
    sd="$work/s$n"
    mkdir -p "$sd"
    : >"$sd/containers"
    : >"$sd/networks"
    "$real_git" init -q -b main "$repo"
    echo base >"$repo/file.txt"
    cp "$tools/../.gitignore" "$repo/.gitignore"
    g add file.txt .gitignore
    g commit -qm "base"
    mkdir -p "$repo/.claude/worktrees"
    g worktree add -q -b "$b" "$repo/.claude/worktrees/${b//\//-}"
    wt="$repo/.claude/worktrees/${b//\//-}"
    note="$wt/.progress.md"
}
wcommit() { # [subject]: a commit in the worktree
    n=$((n + 1))
    printf '%s\n' "change $n" >"$wt/f$n.txt"
    gw add "f$n.txt"
    gw commit -qm "${1:-commit $n}"
}
short() { gw rev-parse --short HEAD; }

# runp <prefix> <args...>: runs progress.sh in $PCWD (default the worktree) with the stubs first in PATH
runp() {
    local prefix="$1"
    shift
    (
        cd "${PCWD:-$wt}" || exit 99
        env -i PATH="$stubs:$PATH" HOME="$work/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$work" \
            GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid \
            STUB_DIR="$sd" REAL_MV="$real_mv" PROGRESS_LOCK_TRIES="${PROGRESS_LOCK_TRIES:-3}" \
            PROGRESS_MV_FAIL="${PROGRESS_MV_FAIL:-}" PROGRESS_DOCKER_FAIL="${PROGRESS_DOCKER_FAIL:-}" \
            bash "$script" "$@" >"$prefix.out" 2>"$prefix.err" </dev/null
        echo $? >"$prefix.rc"
    )
}
p() { # <args...>: one run in the foreground; sets $out, $err and $rc
    runp "$work/run" "$@"
    rc=$(<"$work/run.rc")
    out=$(<"$work/run.out")
    err=$(<"$work/run.err")
}

check() { # <name> <command...>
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
has_line() { grep -qxF -- "$1" "$note"; }
has_text() { grep -qF -- "$1" "$note"; }
lacks_text() { ! grep -qF -- "$1" "$note"; }
matches() { grep -qE -- "$1" "$note"; }
count_lines() { [ "$(grep -cE -- "$1" "$note")" -eq "$2" ]; }
no_temp_files() { [ -z "$(find "$wt" -maxdepth 1 -name '.progress.md.*' -o -maxdepth 1 -name '*.tmp' | sed -n 1p)" ]; }
no_note() { [ ! -e "$note" ] && [ ! -L "$note" ]; }
# section <name>: the lines under "## <name>" up to the next heading
section() { awk -v s="## $1" '$0 == s { on = 1; next } /^## / { on = 0 } on' "$note"; }
section_is() { eq "$(section "$1")" "$2"; }
ts_re='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'

# ---- #149-AC1: init -----------------------------------------------------------------------------------------------

test_ac1_init() {
    new_wt feat/progress
    p init --issue 149
    check "#149-AC1 init exits 0" rc_is 0
    check "#149-AC1 init creates .progress.md at the worktree root" test -f "$note"
    check "#149-AC1 the note carries the ticket number given with --issue" has_line "Ticket: #149"
    check "#149-AC1 the note carries the branch" has_line "Branch: feat/progress"
    check "#149-AC1 the four sections, in order: Done, Next, Decisions, Running" eq "$(grep '^## ' "$note" | tr '\n' ' ')" "## Done ## Next ## Decisions ## Running "
    check "#149-AC1 init says which file it wrote" says ".progress.md"
    check "#149-AC1 the note is git-ignored (nothing to commit)" eq "$(gw status --porcelain)" ""

    p init --issue 149
    check "#149-AC1.3 a second init refuses (exit 1)" rc_is 1
    check "#149-AC1.3 and names the existing note" says ".progress.md"
    printf 'custom\n' >>"$note"
    cp "$note" "$work/before"
    p init --issue 5
    check "#149-AC1.3 an existing note is never overwritten" eq "$(cat "$note")" "$(cat "$work/before")"
    check "#149-AC1.3 a different --issue does not override an existing note (exit 1)" rc_is 1

    # the number is never read from the branch name: digits in a name (a number first, or after the type) are no ticket
    for b in feat/149-slug 12-slug fix/404-page feat/2fa-login hotfix/db-lock chore/tidy; do
        new_wt "$b"
        p init
        check "#149-AC1 init on $b without --issue refuses with exit 1" rc_is 1
        check "#149-AC1 and names the branch $b" says "$b"
        check "#149-AC1 and says to pass --issue <n>" says "--issue <n>"
        check "#149-AC1 and writes no note, so never a bare #" no_note
    done
    new_wt fix/404-page
    p init --issue 8
    check "#149-AC1 --issue gives the number on a digit-leading slug (fix/404-page): #8, not #404" has_line "Ticket: #8"
    check "#149-AC1 and the note holds no #404" lacks_text "#404"
    new_wt feat/y
    for bad in '' abc 0 -1 '1;x' '1 2' '007x' '12345678901234567890' '$(touch X)' '#5' '5.0'; do
        p init --issue "$bad"
        check "#149-AC1 --issue [$bad] is refused" bash -c '[ "'"$rc"'" -eq 1 ] || [ "'"$rc"'" -eq 2 ]'
        check "#149-AC1 --issue [$bad] writes no note, and never a bare #" no_note
    done
    p init --issue
    check "#149-AC1 --issue without a value is a usage error (exit 2)" rc_is 2
    p init extra
    check "#149-AC1 an unknown argument is a usage error (exit 2)" rc_is 2
    p
    check "#149-AC1 no command is a usage error (exit 2)" rc_is 2
    check "#149-AC1 and the usage names the commands" says "init"
    p frobnicate
    check "#149-AC1 an unknown command is a usage error (exit 2)" rc_is 2
}

test_ac1_1_inputs() {
    new_wt feat/149-in
    PCWD="$repo" p init --issue 149
    check "#149-AC1.1 run from the main working copy it refuses (exit 1)" rc_is 1
    check "#149-AC1.1 and says to use a worktree under .claude/worktrees/" says ".claude/worktrees/"
    check "#149-AC1.1 and writes no note in the main copy" test ! -e "$repo/.progress.md"
    PCWD="$repo" p done "x"
    check "#149-AC1.1 done from the main copy refuses too (exit 1)" rc_is 1
    PCWD="$repo" p show
    check "#149-AC1.1 show from the main copy refuses too (exit 1)" rc_is 1

    mkdir -p "$wt/sub/deeper"
    PCWD="$wt/sub/deeper" p init --issue 149
    check "#149-AC1.1 from a subdirectory of the worktree init succeeds" rc_is 0
    check "#149-AC1.1 and writes at the worktree root" test -f "$note"
    check "#149-AC1.1 and not in the subdirectory" test ! -e "$wt/sub/deeper/.progress.md"
    PCWD="$wt/sub" p done "from sub"
    check "#149-AC1.1 done from a subdirectory writes to the root note" has_text "from sub"

    new_wt feat/149-det
    gw checkout -q --detach
    p init --issue 149
    check "#149-AC1.1 on a detached HEAD init refuses (exit 1)" rc_is 1
    check "#149-AC1.1 and says detached" says "detached"
    check "#149-AC1.1 and writes no note" no_note

    mkdir -p "$work/plain"
    PCWD="$work/plain" p init --issue 149
    check "#149-AC1.1 outside any repository it refuses (exit 1)" rc_is 1
    new_wt feat/149-other
    "$real_git" -C "$repo" worktree add -q -b feat/outside "$work/outside-wt" 2>/dev/null
    PCWD="$work/outside-wt" p init --issue 149
    check "#149-AC1.1 a worktree that is not under .claude/worktrees/ is refused (exit 1)" rc_is 1
    check "#149-AC1.1 and gets no note" test ! -e "$work/outside-wt/.progress.md"
}

test_ac1_files() {
    new_wt feat/149-link
    echo precious >"$work/target"
    ln -s "$work/target" "$note"
    p init --issue 149
    check "#149-AC1 a symlinked .progress.md is refused (exit 1)" rc_is 1
    check "#149-AC1 and says symlink" says "symlink"
    check "#149-AC1 and the link's target is untouched" eq "$(cat "$work/target")" precious
    p done "x"
    check "#149-AC1 done refuses a symlinked note (exit 1)" rc_is 1
    check "#149-AC1 and the target is still untouched" eq "$(cat "$work/target")" precious
    p show
    check "#149-AC1 show refuses a symlinked note (exit 1)" rc_is 1
    ln -sf "$work/nowhere" "$note"
    p init --issue 149
    check "#149-AC1 a dangling symlink is refused too (exit 1)" rc_is 1
    check "#149-AC1 and nothing is created through it" test ! -e "$work/nowhere"

    new_wt feat/149-tracked
    echo tracked >"$note"
    gw add -f .progress.md
    gw commit -qm "oops, tracked"
    rm "$note"
    p init --issue 149
    check "#149-AC1 a tracked .progress.md draws a warning" says "tracked"
    check "#149-AC1 and the warning says to untrack it" says "git rm --cached"
    check "#149-AC1 init still writes the note (exit 0)" rc_is 0
    new_wt feat/149-fresh
    p init --issue 149
    check "#149-AC1 no warning when the file is not tracked" silent_on "tracked"
}

# ---- #149-AC2: done, next, decide, running -------------------------------------------------------------------------------

test_ac2_done() {
    new_wt feat/149-done
    p init --issue 149
    wcommit "feat: first"
    p done "tests added"
    check "#149-AC2 done exits 0" rc_is 0
    check "#149-AC2 done appends the entry: UTC time, short SHA, text" matches "^- $ts_re $(short): tests added\$"
    check "#149-AC2 and the entry is in the Done section" eq "$(section Done | grep -c "tests added")" 1
    wcommit "feat: second"
    p done "second step"
    check "#149-AC2 a second done keeps the first and appends after it" eq "$(section Done | sed -n 's/^- [^ ]* [^ ]*: //p' | tr '\n' ,)" "tests added,second step,"
    check "#149-AC2 the second entry carries the new HEAD's short SHA" matches "^- $ts_re $(short): second step\$"
    check "#149-AC2 the other sections are untouched" eq "$(grep '^## ' "$note" | tr '\n' ' ')" "## Done ## Next ## Decisions ## Running "
    check "#149-AC2 the entry records the commit subject for a later check (AC3.3)" has_text "feat: second"

    p next "write the PR"
    check "#149-AC2 next sets the section" section_is Next "- write the PR"
    p next "second next"
    check "#149-AC2 next replaces the previous content" section_is Next "- second next"
    p decide "use a lock file"
    check "#149-AC2 decide sets the section" section_is Decisions "- use a lock file"
    p decide "other decision"
    check "#149-AC2 decide replaces" section_is Decisions "- other decision"
    check "#149-AC2 the Done entries survive next and decide" eq "$(section Done | grep -c '^- ')" 2
    p running container:web network:net1
    check "#149-AC2 running sets one line per entry" eq "$(section Running)" $'- container:web\n- network:net1'
    p running container:db
    check "#149-AC2 running replaces the previous entries" eq "$(section Running)" "- container:db"
    p running --clear
    check "#149-AC2 running --clear empties Running" eq "$(section Running)" ""
    check "#149-AC2 --clear exits 0" rc_is 0
    check "#149-AC2 the Running heading is still there after --clear" has_line "## Running"
    check "#149-AC2 no temp file is left behind" no_temp_files
    check "#149-AC2 no lock file is left behind" bash -c '! ls "'"$(gw rev-parse --absolute-git-dir)"'"/progress-sh*.lock'
}

test_ac2_1_inputs() {
    new_wt feat/149-text
    p init --issue 149
    for cmd in done next decide; do
        p "$cmd" ""
        check "#149-AC2.1 $cmd with empty text is refused (exit 1)" rc_is 1
        p "$cmd" "   "
        check "#149-AC2.1 $cmd with blank text is refused" rc_is 1
        p "$cmd" $'\x1b[0m\r'
        check "#149-AC2.1 $cmd with only control sequences is refused" rc_is 1
        p "$cmd"
        check "#149-AC2.1 $cmd with no text is a usage error (exit 2)" rc_is 2
    done
    check "#149-AC2.1 refused texts leave the note without entries" eq "$(section Done)$(section Next)$(section Decisions)" ""

    rm -f "$wt/PWNED"
    p done 'a | b `touch PWNED` $(touch PWNED) ${HOME} "q" '"'s' \\n"
    check "#149-AC2.1 done stores |, backticks, \$( ) and quotes literally" has_text 'a | b `touch PWNED` $(touch PWNED) ${HOME} "q" '"'s' \\n"
    check "#149-AC2.1 and never evaluates them" test ! -e "$wt/PWNED"
    p next 'x `touch PWNED` $(touch PWNED)'
    p decide 'x `touch PWNED` $(touch PWNED)'
    check "#149-AC2.1 next and decide never evaluate either" test ! -e "$wt/PWNED"
    check "#149-AC2.1 and the nothing runs from the repository directory either" test ! -e "$repo/PWNED"

    p done $'line one\n## Next\nline three'
    check "#149-AC2.1 text with newlines is stored, every line of it" has_text "line three"
    check "#149-AC2.1 a heading inside the text cannot add a section" eq "$(grep -c '^## ' "$note")" 4
    check "#149-AC2.1 the lines after the first are indented" has_line "  ## Next"
    p next $'a\n## Running\n- container:fake'
    check "#149-AC2.1 a forged Running entry in next text is no entry" eq "$(section Running)" ""

    p done $'colour \x1b[31mred\x1b[0m title \x1b]0;evil\x07 cr\r end \xc2\x9b'
    check "#149-AC2.1 escape sequences and controls are stripped from the text" has_text "colour red title  cr end "
    check "#149-AC2.1 no ESC or CR byte reaches the file" bash -c '! grep -qP "[\x00-\x08\x0b-\x1f\x7f]" "'"$note"'"'
    check "#149-AC2.1 the note is still valid UTF-8 text" bash -c 'iconv -f UTF-8 -t UTF-8 "'"$note"'" >/dev/null'

    p running 'volume:x'
    check "#149-AC2.1 running refuses an entry that is not container: or network: (exit 1)" rc_is 1
    for bad in 'container:' 'container:a b' 'container:a/b' 'container:$(x)' 'network:a;b' 'container' ':x' 'Container:x' $'container:a\nnetwork:b' 'container:é'; do
        p running "$bad"
        check "#149-AC2.1 running refuses [$bad]" rc_is 1
    done
    p running container:ok-1.a_b network:Net.2
    check "#149-AC2.1 names with letters, digits . _ - are accepted" eq "$(section Running)" $'- container:ok-1.a_b\n- network:Net.2'
    p running container:bad name
    check "#149-AC2.1 one bad entry among several leaves the previous Running untouched" eq "$(section Running)" $'- container:ok-1.a_b\n- network:Net.2'
    p running
    check "#149-AC2.1 running with no entries is a usage error (exit 2)" rc_is 2
    p running --clear container:x
    check "#149-AC2.1 --clear with entries is a usage error (exit 2)" rc_is 2
}

test_ac2_2_boundaries() {
    new_wt feat/149-many
    p init --issue 149
    local i
    for i in $(seq 1 200); do
        p done "entry $i"
    done
    check "#149-AC2.2 200 Done entries are kept" eq "$(section Done | grep -c '^- ')" 200
    check "#149-AC2.2 in the order they were written" eq "$(section Done | sed -n 's/^- [^ ]* [^ ]*: entry //p' | sed -n '1p;100p;200p' | tr '\n' ' ')" "1 100 200 "
    check "#149-AC2.2 the order is strictly 1 to 200" eq "$(section Done | sed -n 's/^- [^ ]* [^ ]*: entry //p' | tr '\n' ' ')" "$(seq 1 200 | tr '\n' ' ')"
    p show
    check "#149-AC2.2 show still works with 200 entries" rc_is 0
}

test_ac2_3_state() {
    new_wt feat/149-dirty
    p init --issue 149
    wcommit "feat: base"
    p done "clean"
    check "#149-AC2.3 a clean tree: no uncommitted note" lacks_text "uncommitted: clean"
    echo more >>"$wt/file.txt"
    p done "dirty tracked"
    check "#149-AC2.3 uncommitted changes are noted: HEAD <sha> + uncommitted" matches "^- $ts_re HEAD $(short) \+ uncommitted: dirty tracked\$"
    gw checkout -q -- file.txt
    echo new >"$wt/untracked.txt"
    p done "dirty untracked"
    check "#149-AC2.3 an untracked file counts as uncommitted" matches "^- $ts_re HEAD $(short) \+ uncommitted: dirty untracked\$"
    rm "$wt/untracked.txt"
    p done "clean again"
    check "#149-AC2.3 back to clean: the plain form again" matches "^- $ts_re $(short): clean again\$"
    check "#149-AC2.3 the note itself (ignored) does not make the tree dirty" lacks_text "uncommitted: clean again"
}

test_ac2_4_time() {
    new_wt feat/149-time
    p init --issue 149
    TZ=Asia/Tokyo p done "tz"
    check "#149-AC2.4 the time is UTC ISO 8601 with a Z" matches "^- $ts_re [0-9a-f]+: tz\$"
    local t now
    t=$(sed -n 's/^- \([^ ]*\) .*: tz$/\1/p' "$note")
    now=$(date -u +%s)
    check "#149-AC2.4 and it is the current time (within a minute)" bash -c '[ $(( '"$now"' - $(date -u -d "'"$t"'" +%s) )) -lt 60 ]'
}

test_ac2_5_concurrency() {
    new_wt feat/149-conc
    p init --issue 149
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        PROGRESS_LOCK_TRIES=600 runp "$work/c$i" done "parallel $i" &
    done
    wait
    rc="$(cat "$work"/c?.rc "$work"/c??.rc | tr '\n' ' ')"
    err="$(cat "$work"/c?.err "$work"/c??.err)"
    check "#149-AC2.5 twelve writes at once: all exit 0" bash -c 'cat '"$work"'/c?.rc '"$work"'/c??.rc | sort -u | tr -d "\n" | grep -x 0 >/dev/null'
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        check "#149-AC2.5 the write 'parallel $i' is in the file" has_text "parallel $i"
    done
    check "#149-AC2.5 exactly twelve entries" eq "$(section Done | grep -c '^- ')" 12
    check "#149-AC2.5 no lock or temp file is left" no_temp_files

    local lock
    lock="$(gw rev-parse --absolute-git-dir)/progress-sh.lock"
    echo "$$" >"$lock"
    cp "$note" "$work/before"
    p done "blocked"
    check "#149-AC2.5 a lock held by a live run makes a write give up (exit 1)" rc_is 1
    check "#149-AC2.5 and names the lock" says "progress-sh.lock"
    check "#149-AC2.5 the note is unchanged" eq "$(cat "$note")" "$(cat "$work/before")"
    check "#149-AC2.5 the other run's lock is left in place" test -e "$lock"
    echo 999999 >"$lock"
    p done "stale"
    check "#149-AC2.5 a lock left by a dead run is refused by name, never taken over (exit 1)" rc_is 1
    check "#149-AC2.5 and says how to remove it" says "rm "
    rm -f "$lock"
    p done "after"
    check "#149-AC2.5 once the lock is gone, writes work again" rc_is 0
}

test_ac2_6_partial() {
    new_wt feat/149-fail
    p init --issue 149
    p done "keep me"
    cp "$note" "$work/before"
    PROGRESS_MV_FAIL=1 p done "lost"
    check "#149-AC2.6 a failed rename fails the write (exit 1)" rc_is 1
    check "#149-AC2.6 and the old note is intact, byte for byte" eq "$(cat "$note")" "$(cat "$work/before")"
    check "#149-AC2.6 and no temp file is left" no_temp_files
    check "#149-AC2.6 and the lock is released" bash -c '! ls "'"$(gw rev-parse --absolute-git-dir)"'"/progress-sh*.lock'
    PROGRESS_MV_FAIL=1 p next "lost"
    check "#149-AC2.6 the same for next" eq "$(cat "$note")" "$(cat "$work/before")"
    PROGRESS_MV_FAIL=1 p running container:x
    check "#149-AC2.6 and for running" eq "$(cat "$note")" "$(cat "$work/before")"
    if [ "$(id -u)" -ne 0 ]; then
        chmod a-w "$wt"
        p done "read-only"
        chmod u+w "$wt"
        check "#149-AC2.6 a read-only worktree directory: the write fails (exit 1)" rc_is 1
        check "#149-AC2.6 and the old note is intact" eq "$(cat "$note")" "$(cat "$work/before")"
        check "#149-AC2.6 and no temp file is left" no_temp_files
    fi
    new_wt feat/149-fail-init
    PROGRESS_MV_FAIL=1 p init --issue 149
    check "#149-AC2.6 a failed init writes no note (exit 1)" rc_is 1
    check "#149-AC2.6 and leaves no temp file" no_temp_files
    check "#149-AC2.6 and no note" no_note
    new_wt feat/149-nonote
    p done "x"
    check "#149-AC2 done without a note refuses (exit 1) and says to run init" says "run init"
    p next "x"
    check "#149-AC2 next without a note refuses (exit 1)" rc_is 1
    check "#149-AC2 and creates none" no_note
}

# ---- #149-AC3: show and check ---------------------------------------------------------------------------------------------

test_ac3_show() {
    new_wt feat/149-show
    p show
    check "#149-AC3.1 show without a note exits 1" rc_is 1
    check "#149-AC3.1 and says: no progress note; run init" says "no progress note; run init"
    p check
    check "#149-AC3.1 check without a note exits 1" rc_is 1
    check "#149-AC3.1 and says the same" says "no progress note; run init"
    p init --issue 149
    wcommit "feat: s"
    p done "shown entry"
    p show
    check "#149-AC3 show exits 0" rc_is 0
    check "#149-AC3 show prints the note, byte for byte" eq "$out" "$(cat "$note")"
    check "#149-AC3 show prints the entry with its SHA" says "$(short): shown entry"
}

test_ac3_check() {
    new_wt feat/149-check
    p init --issue 149
    p check
    check "#149-AC3 check on a fresh note (no Done entry, nothing running) passes (exit 0)" rc_is 0
    wcommit "feat: one"
    p done "one"
    wcommit "feat: two"
    p check
    check "#149-AC3 the last Done SHA is in the branch: check passes (exit 0)" rc_is 0
    check "#149-AC3 and calls no docker when nothing is running" bash -c '[ ! -s "'"$sd"'/docker.log" ]'
    p done "two"
    gw reset -q --hard HEAD~2
    p check
    check "#149-AC3 the last Done SHA is not in the branch: check exits 1" rc_is 1
    check "#149-AC3 and names the SHA" says "$(sed -n 's/^- [^ ]* \([0-9a-f]*\): two$/\1/p' "$note")"
    check "#149-AC3 and says it is not in the branch" says "not in the branch"

    new_wt feat/149-check2
    p init --issue 149
    wcommit "feat: tip"
    p done "at tip"
    gw reset -q --hard HEAD~1
    wcommit "feat: other work"
    p check
    check "#149-AC3 a SHA on another line of history, with a different message, fails (exit 1)" rc_is 1
}

test_ac3_3_rewritten() {
    new_wt feat/149-rebase
    p init --issue 149
    wcommit "feat: keeps its message"
    p done "before rebase"
    local old
    old=$(short)
    GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" gw commit -q --amend --no-edit --date "2020-01-01T00:00:00Z"
    check "#149-AC3.3 (fixture) the SHA changed" bash -c '[ "'"$old"'" != "'"$(short)"'" ]'
    p check
    check "#149-AC3.3 a SHA that is no longer reachable, with its commit message still on the branch, is reported, not an error (exit 0)" rc_is 0
    check "#149-AC3.3 and the report names the old SHA" says "$old"
    check "#149-AC3.3 and says it was rewritten or merged" says "no longer reachable"

    new_wt feat/149-merged
    p init --issue 149
    wcommit "feat: merged work"
    p done "merged one"
    # main takes the same work under another SHA (a squash or cherry-pick) and the branch merges it back
    GIT_COMMITTER_DATE="2021-01-01T00:00:00Z" g cherry-pick "$(gw rev-parse HEAD)" >"$work/cp.log" 2>&1
    gw reset -q --hard main
    p check
    check "#149-AC3.3 the same after a reset onto main, which holds the commit under a new SHA (exit 0)" rc_is 0
    check "#149-AC3.3 and it is reported" says "no longer reachable"
}

test_ac3_3_long_history() {
    # a long history: grep -q on a pipe from git log ends early and git dies of SIGPIPE (141), which pipefail reports
    new_wt feat/149-long
    p init --issue 149
    local i base
    base=$(gw rev-parse HEAD)
    {
        for i in $(seq 1 20000); do
            printf 'commit refs/heads/history\ncommitter t <t@example.invalid> %s +0000\ndata 40\n' "$((1000000 + i))"
            printf 'history commit number %018d\n' "$i"
            [ "$i" -ne 1 ] || printf 'from %s\n' "$base"
            printf '\n'
        done
    } >"$work/stream"
    check "#149-AC3.3 (fixture) the 20000-commit history is imported" bash -c '"'"$real_git"'" -C "'"$wt"'" fast-import --quiet <"'"$work"'/stream"'
    gw reset -q --hard history
    check "#149-AC3.3 (fixture) the branch has at least 20000 commits" bash -c '[ "$("'"$real_git"'" -C "'"$wt"'" rev-list --count HEAD)" -ge 20000 ]'
    wcommit "feat: tip subject"
    p done "at the tip"
    GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" gw commit -q --amend --no-edit --date "2020-01-01T00:00:00Z"
    p check
    check "#149-AC3.3 with 20000 commits behind the tip, a rewritten SHA is still reported, not an error (exit 0)" rc_is 0
    check "#149-AC3.3 and reported" says "no longer reachable"
    p check
    p check
    check "#149-AC3.3 repeatedly" rc_is 0
}

test_ac2_unwritable_gitdir() {
    new_wt feat/149-nowrite
    p init --issue 149
    cp "$note" "$work/before"
    local gd
    gd="$(gw rev-parse --absolute-git-dir)"
    if [ "$(id -u)" -ne 0 ]; then
        chmod a-w "$gd"
        p done "x"
        chmod u+w "$gd"
        check "#149-AC2.5 an unwritable git directory is refused up front (exit 1)" rc_is 1
        check "#149-AC2.5 and says it is not writable" says "not writable"
        check "#149-AC2.5 and the note is unchanged" eq "$(cat "$note")" "$(cat "$work/before")"
    fi
}

test_ac3_decoy_tag() {
    new_wt feat/149-decoy
    p init --issue 149
    wcommit "feat: gone"
    p done "work"
    local old
    old=$(sed -n 's/^- [^ ]* \([0-9a-f]*\): work$/\1/p' "$note")
    gw reset -q --hard HEAD~1
    gw tag "$old" HEAD
    gw branch "${old}x" HEAD 2>/dev/null
    p check
    check "#149-AC3 a tag named like the Done SHA does not make a commit that is gone count (exit 1)" rc_is 1
    check "#149-AC3 and the SHA is reported as not in the branch" says "not in the branch"
}

test_ac2_leftover_temp() {
    new_wt feat/149-leftover
    p init --issue 149
    wcommit "feat: x"
    printf 'copy of the note\n' >"$wt/.progress.md.AbC123"
    check "#149-AC2.6 a temp file left by a killed write is git-ignored" eq "$(gw status --porcelain)" ""
    p done "after a kill"
    check "#149-AC2.6 and does not make the next entry read uncommitted" matches "^- $ts_re $(short): after a kill\$"
}

test_ac3_running() {
    new_wt feat/149-run
    p init --issue 149
    printf 'web\ndb\n' >"$sd/containers"
    printf 'net1\nbridge\n' >"$sd/networks"
    p running container:web network:net1
    p check
    check "#149-AC3 running entries that exist: check passes (exit 0)" rc_is 0
    check "#149-AC3 check asked docker ps -a for containers" bash -c 'grep -qE "^ps -a" "'"$sd"'/docker.log"'
    check "#149-AC3 check asked docker network ls for networks" bash -c 'grep -qE "^network ls" "'"$sd"'/docker.log"'

    p running container:web container:gone
    p check
    check "#149-AC3 a container that is absent from docker ps -a: check exits 1" rc_is 1
    check "#149-AC3 and names it" says "container:gone"
    check "#149-AC3 and does not name the one that exists" silent_on "container:web"
    p running network:net1 network:gone-net
    p check
    check "#149-AC3 a network that is absent from docker network ls: check exits 1" rc_is 1
    check "#149-AC3 and names it" says "network:gone-net"
    p running container:gone network:gone-net
    p check
    check "#149-AC3 both stale entries are reported together" bash -c 'grep -q "container:gone" <<<"'"$err$out"'" && grep -q "network:gone-net" <<<"'"$err$out"'"'

    printf 'web-2\n' >"$sd/containers"
    p running container:web
    p check
    check "#149-AC3 a name is matched whole, not as a prefix of another container (web vs web-2)" rc_is 1
    printf 'other-web\n' >"$sd/containers"
    p check
    check "#149-AC3 nor as a suffix (web vs other-web)" rc_is 1
    printf 'web\n' >"$sd/networks"
    printf 'other\n' >"$sd/containers"
    p running container:web
    p check
    check "#149-AC3 a container name is not looked up among networks" rc_is 1
    printf 'web\n' >"$sd/containers"
    printf 'other\n' >"$sd/networks"
    p running network:web
    p check
    check "#149-AC3 and a network name is not looked up among containers" rc_is 1
    p running container:web
    printf 'web\n' >"$sd/containers"
    PROGRESS_DOCKER_FAIL=1 p check
    check "#149-AC3 docker failing is reported (exit 1), not treated as 'all present'" rc_is 1
    check "#149-AC3 and says docker could not be asked" says "docker"
}

test_ac3_data_not_code() {
    new_wt feat/149-hostile
    p init --issue 149
    : >"$sd/containers"
    local evil
    for evil in 'container:$(touch PWNED)' 'container:a b' 'container:`touch PWNED`' 'network:x;touch PWNED' 'container:'; do
        rm -f "$sd/docker.log" "$wt/PWNED"
        # a hand-edited note: the entry is written straight into the file
        printf '## Done\n## Next\n## Decisions\n## Running\n- %s\n' "$evil" >"$work/body"
        { printf 'Ticket: #1\nBranch: feat/149-hostile\n'; cat "$work/body"; } >"$note"
        p check
        check "#149-AC3 a hand-edited entry [$evil] fails the check (exit 1)" rc_is 1
        check "#149-AC3 and says it is invalid" says "invalid"
        check "#149-AC3 and nothing was executed" test ! -e "$wt/PWNED"
        check "#149-AC3 and docker was never given the entry" bash -c '! grep -qF "PWNED" "'"$sd"'/docker.log" 2>/dev/null'
    done
    { printf 'Ticket: #1\nBranch: feat/149-hostile\n## Done\n- not a valid entry line\n$(touch PWNED)\n## Next\n## Decisions\n## Running\n'; } >"$note"
    p check
    check "#149-AC3 a Done line that is not an entry does not run anything" test ! -e "$wt/PWNED"
    printf 'web\n' >"$sd/containers"
    { printf 'Ticket: #1\nBranch: feat/149-hostile\n## Done\n## Next\n## Decisions\n## Running\n- container:--all\n'; } >"$note"
    rm -f "$sd/docker.log"
    p check
    check "#149-AC3 an entry that looks like a docker option is matched as a name, after --, never as an option" bash -c '! grep -qE -- "--all" "'"$sd"'/docker.log"'
    check "#149-AC3 and it is reported as absent (exit 1)" rc_is 1
    check "#149-AC3 progress.sh passes names to grep after --" grep -qE 'grep .*-- ' "$script"
}

# ---- #149-AC4: documentation ---------------------------------------------------------------------------------------------

test_ac4_docs() {
    local wf="$tools/../Docs/workflow.md"
    check "#149-AC4 workflow.md names tools/progress.sh" grep -qF "tools/progress.sh" "$wf"
    check "#149-AC4 workflow.md names its init, done and check commands" bash -c 'grep -F "tools/progress.sh" "'"$wf"'" | grep -F "init" >/dev/null && grep -F "tools/progress.sh" "'"$wf"'" | grep -F "check" >/dev/null'
    check "#149-AC4 workflow.md lists tools/tests/progress-tools.sh" grep -qF "tools/tests/progress-tools.sh" "$wf"
    check "#149-AC4 workflow.md lists tools/tests/text-lib.sh" grep -qF "tools/tests/text-lib.sh" "$wf"
    check "#149-AC4 tools/tests/progress-tools.sh is in the set run-all.sh runs in the gate job" grep -qE "^parallel=\(([^)]* )?progress-tools[ )]" "$tools/tests/run-all.sh"
    check "#149-AC4 tools/tests/text-lib.sh is in that set too" grep -qE "^parallel=\(([^)]* )?text-lib[ )]" "$tools/tests/run-all.sh"
}

test_lint() {
    if command -v shellcheck >/dev/null; then
        check "#149-AC1 shellcheck: script, library, test file and stubs" shellcheck -x "$script" "$tools/text-lib.sh" "$tools/tests/progress-tools.sh" "$stubs/docker" "$stubs/mv"
    else
        echo "note: shellcheck is not installed here; run it on the script, library, test file and stubs (CI image has it)"
    fi
}

all_tests=(test_ac1_init test_ac1_1_inputs test_ac1_files test_ac2_done test_ac2_1_inputs test_ac2_2_boundaries test_ac2_3_state test_ac2_4_time \
    test_ac2_5_concurrency test_ac2_6_partial test_ac3_show test_ac3_check test_ac3_3_rewritten test_ac3_3_long_history test_ac3_decoy_tag test_ac2_unwritable_gitdir test_ac2_leftover_temp test_ac3_running test_ac3_data_not_code test_ac4_docs test_lint)
[ "$#" -eq 0 ] || all_tests=("$@")
for fn in "${all_tests[@]}"; do
    echo "== $fn"
    filter_run "$fn"
done

echo
echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
