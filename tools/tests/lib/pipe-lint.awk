# The hit rules of tools/tests/pipe-lint.sh (issue #177). Run as: awk -v file=<name> -f pipe-lint.awk <file>
# Prints `file:line: text` for each command that follows a pipe (`|` or `|&`, on the same line, or because the line before
# ends in a pipe) and is an early-exit command: `head`, or `grep`/`egrep`/`fgrep` with -m/--max-count or -q/--quiet/--silent
# (as a flag cluster such as -qE or -Fxq, and also after the pattern: GNU grep reads options anywhere before `--`). Leading
# `NAME=value` words, `!`, `{`, `(`, `command`, `env` and `exec` are skipped to find the command.
#
# Not pipes: `||`, `\|` (an alternation in a pattern) and a `#` comment. A `#` starts a comment only outside quotes and at the
# start of a word, so `$#`, `${#v}` and a quoted " #1" are code. A text that merely looks like a pipe inside a quoted string
# is a hit too (a `bash -c '...'` string of a suite is real shell); reword such text.
#
# Known limits to date (a form not caught; none of them is in the tree, and this list is not claimed to be complete; extend the
# lint when a new one appears):
#   - quotes are tracked per line: a string that spans lines is read as code, and a pipe after a closing quote on a later
#     line is read normally
#   - an early-exit command that does not start its pipe segment after the skipped words (assignments, `!`, `{`, `(`,
#     `command`, `env`, `exec`, `timeout <duration>`): `a | xargs grep -q`, `a | sudo grep -q`, `a | time head`, `a | nice head`,
#     `a | while read x; do grep -q ...`
#   - a `|` inside a quoted pattern splits the segment, so a flag after such a pattern is not seen: `grep -E '(a|b)' -q`
#   - a `;` or `)` inside a quoted pattern ends the flag scan early, so a flag after it is not seen: `grep "a;b" -q`,
#     `grep 'x)' -q`
#   - a command run through a variable or `eval`; `sed ...q` and `awk ... exit` (out of scope of #177)
# Known false positives (reword the text if one is hit):
#   - a quoted grep pattern that holds a separate word like `-q` or `-m` after a space (`grep "a -q" f` after a pipe)
#   - a pipe-looking text with `| head` or `| grep -q` inside a quoted string or heredoc line
#   - a `case` pattern list is not a pipe: `a|head)` is skipped, but `a|head` at the end of a line before `)` on the next is not

# the code part of a line: a `#` outside quotes that starts a word begins a comment
function code(line,    i, n, c, q) {
    n = length(line)
    q = ""
    for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") i++
            else if (c == "\"") q = ""
        } else if (c == "\\") {
            i++
        } else if (c == "'" || c == "\"") {
            q = c
        } else if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t]/)) {
            return substr(line, 1, i - 1)
        }
    }
    return line
}

# is the first command of the pipe segment an early-exit command?
function early_exit(seg,    n, w, i, k, word) {
    n = split(seg, w, /[ \t]+/)
    k = 1
    while (k <= n) {
        word = w[k]
        # a group opener stuck to the word: `(grep`, `{grep` is not valid, but `((` and `(` are
        while (length(word) > 1 && substr(word, 1, 1) == "(") word = substr(word, 2)
        if (word == "timeout") {
            # timeout [options] <duration> <command>: skip its options and the duration
            k++
            while (k <= n && (w[k] ~ /^-/ || w[k] == "")) {
                # -k and -s (and their long forms written apart from the value) take the next word as their value
                if (w[k] == "-k" || w[k] == "-s" || w[k] == "--kill-after" || w[k] == "--signal") k++
                k++
            }
            if (k <= n && w[k] ~ /^[0-9.]+[smhd]?$/) k++
            continue
        }
        if (word == "" || word == "!" || word == "&" || word == "{" || word == "(" || word == "command" || word == "env" || word == "exec" || word ~ /^[A-Za-z_][A-Za-z0-9_]*=/) k++
        else break
    }
    word = w[k]
    while (length(word) > 1 && substr(word, 1, 1) == "(") word = substr(word, 2)
    sub(/[;&}]+$/, "", word)
    if (word == "head") return 1
    if (word != "grep" && word != "egrep" && word != "fgrep") return 0
    for (i = k + 1; i <= n; i++) {
        if (w[i] == "--" || w[i] == "&&" || w[i] == ";" || w[i] == "\001\001") return 0
        if (w[i] ~ /^--(quiet|silent|max-count)(=|$)/) return 1
        if (w[i] ~ /^-[A-Za-z]*[qm][A-Za-z0-9]*$/) return 1
        # the command ends at a `;`, a `)` or a `]`: what follows belongs to something else (`... ) -eq 1 ]`)
        if (w[i] ~ /[;)\]]/) return 0
    }
    return 0
}

{
    line = code($0)
    if (line ~ /^[ \t]*$/) next
    text = line
    gsub(/\|\|/, "\001\001", text)
    gsub(/\\\|/, "\002\002", text)
    n = split(text, seg, /\|/)
    hit = 0
    for (i = 1; i <= n; i++) {
        if ((i > 1 || continued) && early_exit(seg[i])) hit = 1
    }
    if (hit) printf "%s:%d: %s\n", file, NR, $0
    # the next line continues a pipe when this one ends in a single `|` (a trailing `\` after it is ignored); the `|` that
    # opens a YAML block scalar (`run: |`) is no pipe
    t = text
    sub(/[ \t]*\\?[ \t]*$/, "", t)
    continued = (t ~ /\|$/) && (t !~ /^[ \t]*(-[ \t]+)?[A-Za-z_-]+:[ \t]*\|[-+]?$/)
}
