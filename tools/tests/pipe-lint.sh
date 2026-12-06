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
    check "#177-AC2.1 flagged: a hit followed by a quoted ' #' (not a comment)" flagged flag-quoted-hash-after
    check "#177-AC2.1 flagged: a quoted ' #' before the pipe (not a comment)" flagged flag-quoted-hash-before
    check "#177-AC2.1 flagged: an environment prefix (LC_ALL=C grep -q)" flagged flag-env-prefix
    check "#177-AC2.1 flagged: several VAR=value prefixes" flagged flag-env-prefix-var
    check "#177-AC2.1 flagged: a flag after the pattern (grep x -q)" flagged flag-after-pattern
    check "#177-AC2.1 flagged: |& as the pipe" flagged flag-pipe-amp
    check "#177-AC2.1 flagged: command grep" flagged flag-command
    check "#177-AC2.1 flagged: egrep" flagged flag-egrep
    check "#177-AC2.1 flagged: fgrep" flagged flag-fgrep
    check "#177-AC2.1 flagged: the grouping form with braces" flagged flag-group
    check "#177-AC2.1 flagged: a ( attached to the command word" flagged flag-paren-attached
    check "#177-AC2.1 flagged: timeout 5 grep -q" flagged flag-timeout
    check "#177-AC2.1 flagged: timeout -k 5 10 grep -q (an option with a value)" flagged flag-timeout-k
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
    check "#177-AC2.1 passes: a real trailing comment, \$# and \${#v}" passes pass-trailing-comment
    check "#177-AC2.1 passes: a -m after || is not a flag of the grep" passes pass-or-after-pattern
    check "#177-AC2.1 passes: case a|head) is no pipe" passes pass-case-head
    check "#177-AC2.1 passes: the line after a YAML run: | is not a pipe continuation" passes pass-yaml-run
    check "#177-AC2.1 passes: an environment prefix with no pipe" passes pass-env-prefix-no-pipe
}

test_ac2_boundaries() {
    check "#177-AC2.2 an empty file passes" passes empty
    check "#177-AC2.2 a file with three hits lists all three" flagged three-hits 3
    check "#177-AC2.2 each hit names its own line" test "$(hit_lines three-hits)" = "1 3 5 "
}

test_ac2_observability() {
    check "#177-AC2.10 a hit prints file:line and the offending text" test "$(bash "$here/pipe-lint.sh" --scan "$fx/one-hit.fixture")" = "$fx/one-hit.fixture:2: $(sed -n 2p "$fx/one-hit.fixture")"
}

not() { ! "$@"; }
# tree_verdict <scan exit status> <scan output>: the tree is clean only when the scan exited 0 and printed nothing
tree_verdict() { [ "$1" -eq 0 ] && [ -z "$2" ]; }

# tree_check <name> <file>...: the tree check. The scan runs outside check (which hides its output) so its hits are printed
# above the FAIL line; the verdict is a check named <name>, and the function returns that verdict
tree_check() {
    local name="$1" out rc
    shift
    out="$(cd "$root" && scan "$@")"
    rc=$?
    [ -z "$out" ] || printf '%s\n' "$out"
    check "$name" tree_verdict "$rc" "$out"
    tree_verdict "$rc" "$out"
}
# is_scan_target <tracked path>: a file the tree scan reads as shell or as a workflow or action
is_scan_target() {
    case "$1" in
        .github/workflows/*.yml | .github/actions/*.yml | .github/actions/*.yaml | .github/actions/*/*.yml | .github/actions/*/*.yaml | .github/actions/*/*/*.yml | .github/actions/*/*/*.yaml) return 0 ;;
        *.sh) return 0 ;;
    esac
    return 1
}
# hit_output <exit status>: what the suite prints when the tree scan reports a hit (or none) with that status
hit_output() {
    ( stub_rc="$1"
      scan() { [ "$stub_rc" -ne 1 ] || echo "tools/x.sh:3: the hit text"; return "$stub_rc"; }
      tree_check "#177-AC2.10 probe" x ) 2>&1
}
hit_before_fail() {
    local o h f
    o="$(hit_output 1)"
    h="$(grep -n 'tools/x.sh:3: the hit text' <<<"$o" | cut -d: -f1)"
    f="$(grep -n '^FAIL' <<<"$o" | cut -d: -f1)"
    [ -n "$h" ] && [ -n "$f" ] && [ "$h" -lt "$f" ]
}
clean_prints_no_hit() {
    local o
    o="$(hit_output 0)"
    [ -z "$o" ]
}
# stub_tree <exit status>: tree_check with a scan that prints nothing and exits with the status
stub_tree() { ( stub_rc="$1"; scan() { return "$stub_rc"; }; tree_check "#177-AC2 stub" x ); }
# the lint's own exit status and its ok line
scan_rc() { bash "$here/pipe-lint.sh" --scan "$@" >/dev/null 2>&1; echo $?; }
ok_lines() { env -u CI -u GITHUB_ACTIONS TEST_FILTER='#177-AC2.2 an empty file passes' bash "$here/pipe-lint.sh" 2>&1 | grep -c '^pipe-lint: ok'; }

test_ac2_clean_and_closed() {
    check "#177-AC2.10 a clean run prints exactly one ok line" test "$(ok_lines)" = 1
    check "#177-AC2.10 a run with hits prints no ok line" test "$(bash "$here/pipe-lint.sh" --scan "$fx/one-hit.fixture" | grep -c '^pipe-lint: ok')" = 0
    check "#177-AC2 a file the lint cannot read is exit 2, never a pass" test "$(scan_rc "$fx/no-such-file.fixture")" = 2
    check "#177-AC2 a missing file after a clean one still fails closed" test "$(scan_rc "$fx/empty.fixture" "$fx/no-such-file.fixture")" = 2
    check "#177-AC2 the tree check fails when the scan itself fails (exit above 1)" not tree_verdict 2 ""
    check "#177-AC2 the tree check fails on a hit (exit 1 and its text)" not tree_verdict 1 "tools/x.sh:1: the offending line"
    check "#177-AC2 the tree check passes on exit 0 and no text" tree_verdict 0 ""
    check "#177-AC2 the verdict needs exit 0: exit 1 with no text is no pass" not tree_verdict 1 ""
    check "#177-AC2 the tree check runs the scan and applies the verdict: a clean scan passes" stub_tree 0
    check "#177-AC2 the tree check fails when the scan it runs exits 2" not stub_tree 2
    check "#177-AC2 the tree check fails when the scan it runs exits 1 with no text" not stub_tree 1
    check "#177-AC2.10 the tree check prints the file:line of a hit above its FAIL line" hit_before_fail
    check "#177-AC2.10 a clean tree check prints no hit text and no FAIL line" clean_prints_no_hit
    check "#177-AC2 a top-level .github/actions/*.yaml is scanned like a .yml" is_scan_target .github/actions/x.yaml
    check "#177-AC2 a top-level .github/actions/*.yml is scanned" is_scan_target .github/actions/x.yml
    check "#177-AC2 a nested action.yaml is scanned" is_scan_target .github/actions/release-image/action.yaml
    check "#177-AC2 a .md under .github/actions is not scanned" not is_scan_target .github/actions/README.md
}

test_ac2_tree() {
    # the tracked shell under tools/ (.sh files and extensionless scripts that start with a shell shebang), Prince/*.sh, the
    # workflows and the composite actions under .github/actions/
    local files=() f first
    while IFS= read -r f; do
        case "$f" in
            *.sh | .github/*) is_scan_target "$f" && files+=("$f") ;;
            *.*) ;;
            Prince/*) ;;
            *)
                first="$(sed -n 1p "$root/$f")"
                case "$first" in '#!'*sh*) files+=("$f") ;; esac
                ;;
        esac
    done < <(git -C "$root" ls-files tools Prince '.github/workflows' '.github/actions')
    check "#177-AC2 the lint finds files to scan (tools and the workflows)" test "${#files[@]}" -gt 20
    check "#177-AC1 the scan covers Prince/*.sh and the composite action" bash -c 'printf "%s\n" "$@" | grep -x "Prince/env-check.sh" >/dev/null && printf "%s\n" "$@" | grep -x ".github/actions/release-image/action.yml" >/dev/null' _ "${files[@]}"
    tree_check "#177-AC1 no tracked shell or workflow step ends a pipe with grep -q, grep -m or head, and the scan itself ran (hits are listed above)" "${files[@]}"
}

for fn in test_ac2_clean_and_closed test_ac2_flagged test_ac2_passing test_ac2_boundaries test_ac2_observability test_ac2_tree; do
    echo "== $fn"
    filter_run "$fn"
done

filter_report "$pass" "$failed" || exit 1
if [ "$failed" -gt 0 ]; then
    echo "pipe-lint: $failed failed"
    exit 1
fi
echo "pipe-lint: ok ($pass checks, no early-exit command ends a pipe)"
