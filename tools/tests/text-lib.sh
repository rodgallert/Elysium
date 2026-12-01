#!/usr/bin/env bash
# Tests for tools/text-lib.sh (issue #149, AC2.1): text_clean and text_line, the one place text from outside (PR bodies,
# comments, notes) is made safe for a line of output. #150, #151, #152 and #153 source the library; they do not copy it.
# Run from anywhere: tools/tests/text-lib.sh (VERBOSE=1 also shows passing cases). No file is written outside a fresh
# temporary directory.
# shellcheck disable=SC2016,SC1090 # the library is sourced by variable on purpose; some checks pass strings with literal $( ) and backticks on purpose
set -uo pipefail

tools="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lib="$tools/text-lib.sh"
# shellcheck source=lib/filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/filter.sh"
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
eq() { [ "$1" = "$2" ]; }

# the library, loaded in a subshell per case so nothing leaks between them
clean() { ( source "$lib" && text_clean "$1" ); }
line() { ( source "$lib" && text_line "$1" ); }
clean_stdin() { ( source "$lib" && text_clean ) ; }

test_clean() {
    check "#149-AC2.1 the library exists" test -f "$lib"
    check "#149-AC2.1 text_clean leaves plain text alone" eq "$(clean 'tests added (#12)')" 'tests added (#12)'
    check "#149-AC2.1 text_clean keeps | and backticks and \$( ) literally" eq "$(clean 'a | b `x` $(touch y) ; "q" '"'s'")" 'a | b `x` $(touch y) ; "q" '"'s'"
    check "#149-AC2.1 text_clean keeps UTF-8 text" eq "$(clean 'ação – 日本')" 'ação – 日本'
    check "#149-AC2.1 text_clean strips CR" eq "$(clean $'a\rb\r')" 'ab'
    check "#149-AC2.1 text_clean strips C0 controls (BEL, BS, VT, FF, TAB, US) and DEL" eq "$(clean $'a\x07\x08\x0b\x0c\x09\x1f\x7fb')" 'ab'
    check "#149-AC2.1 text_clean strips a two-byte escape (ESC c) and a lone trailing ESC" eq "$(clean $'a\x1bcb\x1b')" 'ab'
    check "#149-AC2.1 text_clean strips a CSI colour sequence" eq "$(clean $'\x1b[31mred\x1b[0m')" 'red'
    check "#149-AC2.1 text_clean strips a CSI cursor sequence with parameters" eq "$(clean $'a\x1b[2;3Hb\x1b[2Jc')" 'abc'
    check "#149-AC2.1 text_clean strips an OSC title ended by BEL" eq "$(clean $'a\x1b]0;evil title\x07b')" 'ab'
    check "#149-AC2.1 text_clean strips an OSC hyperlink ended by ST (ESC \\)" eq "$(clean $'a\x1b]8;;http://x\x1b\\link\x1b]8;;\x1b\\b')" 'alinkb'
    check "#149-AC2.1 text_clean strips C1 controls (U+0080 to U+009F, 8-bit CSI)" eq "$(clean $'a\xc2\x9b31mb\xc2\x80\xc2\x9f')" 'a31mb'
    check "#149-AC2.1 text_clean keeps U+00A0 and the letters next to the C1 range" eq "$(clean $'\xc2\xa0\xc3\xa0')" $'\xc2\xa0\xc3\xa0'
    check "#149-AC2.1 text_clean: a C1 control cut in two by a C0 byte does not reassemble" eq "$(clean $'a\xc2\x01\x9bb')" 'ab'
    check "#149-AC2.1 text_clean: nor when cut by ESC, BEL or DEL" eq "$(clean $'a\xc2\x1b\x9bb\xc2\x07\x9bc\xc2\x7f\x9bd')" 'abcd'
    check "#149-AC2.1 text_clean: nor when nested (C2 C2 80 9B)" eq "$(clean $'a\xc2\xc2\x80\x9bb')" 'ab'
    check "#149-AC2.1 text_clean keeps a newline (text_line is the one that refuses it)" eq "$(clean $'a\nb')" $'a\nb'
    check "#149-AC2.1 text_clean strips NUL read from stdin" eq "$(printf 'a\0b' | clean_stdin)" 'ab'
    check "#149-AC2.1 text_clean reads stdin when given no argument" eq "$(printf '\033[1mbold\033[0m' | clean_stdin)" 'bold'
    check "#149-AC2.1 text_clean of an empty string is empty and succeeds" eq "$(clean '')" ''
    check "#149-AC2.1 text_clean of only controls is empty" eq "$(clean $'\x1b[0m\x07')" ''
}

test_line() {
    check "#149-AC2.1 text_line returns a clean single line unchanged" eq "$(line 'one line | `x`')" 'one line | `x`'
    check "#149-AC2.1 text_line strips escape sequences like text_clean" eq "$(line $'\x1b[31mred\x1b[0m\r')" 'red'
    check "#149-AC2.1 text_line refuses an embedded newline (exit 1)" bash -c '! ( source "'"$lib"'" && text_line $'"'"'a\nb'"'"' )'
    check "#149-AC2.1 text_line refuses a trailing newline too" bash -c '! ( source "'"$lib"'" && text_line $'"'"'a\n'"'"' )'
    check "#149-AC2.1 text_line prints nothing for a refused text" eq "$(line $'a\nb' 2>/dev/null)" ''
}

test_library() {
    check "#149-AC2.1 sourcing the library prints nothing and changes no shell option" bash -c 'before=$(set +o); out=$(source "'"$lib"'" 2>&1); [ -z "$out" ] && [ "$before" = "$(set +o)" ]'
    check "#149-AC2.1 tools/progress.sh sources the library instead of copying it" grep -qE '^[[:space:]]*(source|\.) .*text-lib\.sh' "$tools/progress.sh"
    check "#149-AC2.1 progress.sh does not define text_clean itself" bash -c '! grep -qE "^text_(clean|line)\(\)" "'"$tools/progress.sh"'"'
    if command -v shellcheck >/dev/null; then
        check "#149-AC2.1 shellcheck: library and test file" shellcheck -x "$lib" "$tools/tests/text-lib.sh"
    else
        echo "note: shellcheck is not installed here; run it on the library and test file (CI image has it)"
    fi
}

for fn in test_clean test_line test_library; do
    echo "== $fn"
    filter_run "$fn"
done

echo
echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
