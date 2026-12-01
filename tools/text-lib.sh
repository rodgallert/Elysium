#!/usr/bin/env bash
# Text from outside (PR bodies, issue text, comments, notes) made safe for a line of output (issue #149). Source it; it
# prints nothing, sets no shell option and needs only sed and tr:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/text-lib.sh"
#
# Removal repeats until nothing is left to remove, so a control cut in two by another (C2 01 9B) never reassembles.
#
# text_clean [<text>]   the text (or stdin, when no argument is given) without CR, NUL, C0 controls (TAB included) and DEL,
#                       C1 controls (U+0080 to U+009F), ESC, CSI sequences (ESC [ ...) and OSC sequences (ESC ] ... ended by
#                       BEL or ESC \). A newline is kept: text_line is the one that refuses it. Always succeeds.
# text_line <text>      like text_clean, and fails (exit 1, prints nothing) when the text holds a newline.
#
# Nothing here evaluates the text. A caller that stores it in a file or a variable keeps `$(...)`, backticks and `|` as
# written; the caller must still quote the result wherever it is used.

text_clean() {
    local input
    if [ "$#" -ge 1 ]; then
        input="$1"
        printf '%s' "$input"
    else
        cat
    fi |
        LC_ALL=C tr -d '\000-\006\010\011\013-\032\034-\037\177' |
        LC_ALL=C sed -E \
            -e ':a' \
            -e 's/\x1b\][^\x07\x1b]*(\x07|\x1b\\)?//' -e 'ta' \
            -e 's#\x1b\[[0-9:;<=>?]*[ -/]*[@-~]?##' -e 'ta' \
            -e 's#\x1b[ -/]*[0-~]?##' -e 'ta' \
            -e 's/\xc2[\x80-\x9f]//' -e 'ta' |
        LC_ALL=C tr -d '\007\033' |
        LC_ALL=C sed -E -e ':a' -e 's/\xc2[\x80-\x9f]//' -e 'ta'
}

text_line() {
    [ "$#" -eq 1 ] || return 1
    case "$1" in
        *$'\n'*) return 1 ;;
    esac
    text_clean "$1"
}
