#!/usr/bin/env bash
# Pipe lint (issue #177): no tracked shell under tools/ and no workflow run step ends a pipe with an early-exit command
# (`grep -q`, `grep -m`, `head`). Such a command exits before it has read all its input; under `set -o pipefail` the producer
# then dies of SIGPIPE and the pipe fails even though the answer was right (the false red `gate` of PR #176). Read the whole
# input instead: a here-string, `grep ... >/dev/null`, `sed -n 1p`, `awk 'NR==1'`, `[[ ... == *...* ]]`.
#
# Usage:
#   tools/tests/pipe-lint.sh                run the fixture cases, then lint the tracked files (what run-all.sh runs)
#   tools/tests/pipe-lint.sh --scan <file>...  lint only these files: prints `file:line: text` per hit, exit 1 on any hit
# TEST_FILTER selects fixture cases (tools/tests/lib/filter.sh); a filtered run skips the scan of the tree.
#
# The hit rules live in tools/tests/lib/pipe-lint.awk; the fixtures are tools/tests/pipe-lint-fixtures/*.fixture (not shell
# files, so the tree scan leaves them alone).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
awkfile="$here/lib/pipe-lint.awk"

# the linter: prints `file:line: text` for every hit in the given files, exit 1 when there is one
scan() {
    local f rc=0 out
    for f in "$@"; do
        out="$(awk -v file="$f" -f "$awkfile" "$f")" || return 2
        if [ -n "$out" ]; then
            printf '%s\n' "$out"
            rc=1
        fi
    done
    return "$rc"
}

if [ "${1:-}" = "--scan" ]; then
    shift
    scan "$@"
    exit $?
fi

# shellcheck source=lib/filter.sh
source "$here/lib/filter.sh"
pass=0
failed=0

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
    fi
}

fx="$here/pipe-lint-fixtures"
flagged() { # <fixture> [<count>]: the lint exits 1 and names file:line, once per hit (default 1)
    local f="$fx/$1.fixture" out rc
    out="$(bash "$here/pipe-lint.sh" --scan "$f")"
    rc=$?
    [ "$rc" -eq 1 ] || return 1
    [ "$(grep -c "^$f:[0-9]*: " <<<"$out")" -eq "${2:-1}" ]
}
passes() { # <fixture>: the lint exits 0 and prints nothing
    local out rc
    out="$(bash "$here/pipe-lint.sh" --scan "$fx/$1.fixture")"
    rc=$?
    [ "$rc" -eq 0 ] && [ -z "$out" ]
}
hit_lines() { bash "$here/pipe-lint.sh" --scan "$fx/$1.fixture" | cut -d: -f2 | tr '\n' ' '; }

test_ac2_flagged() {
    check "#177-AC2.1 flagged: a pipe into grep -q" flagged flag-grep-q
    check "#177-AC2.1 flagged: -q inside a flag cluster (-Fxq)" flagged flag-grep-Fxq
    check "#177-AC2.1 flagged: --quiet" flagged flag-quiet
    check "#177-AC2.1 flagged: --silent" flagged flag-silent
    check "#177-AC2.1 flagged: grep -m1" flagged flag-m1
    check "#177-AC2.1 flagged: grep --max-count" flagged flag-max-count
    check "#177-AC2.1 flagged: head -1" flagged flag-head
    check "#177-AC2.1 flagged: a pipe continued on the next line" flagged flag-next-line
    check "#177-AC2.1 flagged: a line that starts with the pipe" flagged flag-leading-pipe
    check "#177-AC2.1 flagged: head inside a command substitution in double quotes" flagged flag-substitution
    check "#177-AC2.1 flagged: a negated pipe" flagged flag-negated
    check "#177-AC2.1 flagged: a workflow run step" flagged flag-workflow
    check "#177-AC2.1 flagged: a pipe inside a bash -c string of a suite" flagged flag-bash-c
}

test_ac2_passing() {
    check "#177-AC2.1 passes: grep -q on a file" passes pass-file
    check "#177-AC2.1 passes: grep -q on a here-string" passes pass-here-string
    check "#177-AC2.1 passes: head on a file" passes pass-head-file
    check "#177-AC2.1 passes: grep to /dev/null" passes pass-devnull
    check "#177-AC2.1 passes: sed -n 1p" passes pass-sed
    check "#177-AC2.1 passes: the forms inside a comment (also a comment ending in a pipe)" passes pass-comment
    check "#177-AC2.1 passes: || and \\| are no pipe, and head inside a pattern is no command" passes pass-or
    check "#177-AC2.1 passes: other grep flags" passes pass-other-flags
}

test_ac2_boundaries() {
    check "#177-AC2.2 an empty file passes" passes empty
    check "#177-AC2.2 a file with three hits lists all three" flagged three-hits 3
    check "#177-AC2.2 each hit names its own line" test "$(hit_lines three-hits)" = "1 3 5 "
}

test_ac2_observability() {
    check "#177-AC2.10 a hit prints file:line and the offending text" test "$(bash "$here/pipe-lint.sh" --scan "$fx/one-hit.fixture")" = "$fx/one-hit.fixture:2: $(sed -n 2p "$fx/one-hit.fixture")"
}

test_ac2_tree() {
    # the tracked shell under tools/ (.sh files and extensionless scripts that start with a shell shebang) and the workflows
    local files=() f first
    while IFS= read -r f; do
        case "$f" in
            .github/workflows/*.yml) files+=("$f") ;;
            *.sh) files+=("$f") ;;
            *.*) ;;
            *)
                first="$(sed -n 1p "$root/$f")"
                case "$first" in '#!'*sh*) files+=("$f") ;; esac
                ;;
        esac
    done < <(git -C "$root" ls-files tools '.github/workflows')
    check "#177-AC2 the lint finds files to scan (tools and the workflows)" test "${#files[@]}" -gt 20
    local out
    out="$(cd "$root" && scan "${files[@]}")"
    [ -z "$out" ] || printf '%s\n' "$out"
    check "#177-AC1 no tracked shell or workflow step ends a pipe with grep -q, grep -m or head (hits are listed above)" test -z "$out"
}

for fn in test_ac2_flagged test_ac2_passing test_ac2_boundaries test_ac2_observability test_ac2_tree; do
    echo "== $fn"
    filter_run "$fn"
done

filter_report "$pass" "$failed" || exit 1
if [ "$failed" -gt 0 ]; then
    echo "pipe-lint: $failed failed"
    exit 1
fi
echo "pipe-lint: ok ($pass checks, no early-exit command ends a pipe)"
