# The hit rules of tools/tests/pipe-lint.sh (issue #177). Run as: awk -v file=<name> -f pipe-lint.awk <file>
# Prints `file:line: text` for each command that follows a pipe (on the same line, or because the line before ends in `|`) and
# is an early-exit command: `head`, `grep -m`/`--max-count`, `grep -q`/`--quiet`/`--silent` (-q or -m inside a flag cluster too).
# Not pipes: `||`, `\|` (an alternation in a pattern), anything in a comment. A text that merely looks like a pipe inside a
# quoted string is a hit too (a `bash -c '...'` string of a suite is real shell); reword such text.

# the code part of a line: a `#` that starts a word and what follows it is a comment
function code(line) {
    sub(/^#.*/, "", line)
    gsub(/[ \t]#.*/, "", line)
    return line
}

# a command word, as it can stand after a pipe: is it an early-exit command?
function early_exit(seg,    n, w, i, word) {
    sub(/^[ \t]+/, "", seg)
    while (sub(/^![ \t]*/, "", seg)) { }
    n = split(seg, w, /[ \t]+/)
    word = w[1]
    sub(/[;&)}]+$/, "", word)
    if (word == "head") return 1
    if (word != "grep") return 0
    for (i = 2; i <= n; i++) {
        if (w[i] ~ /^--(quiet|silent|max-count)(=|$)/) return 1
        if (w[i] ~ /^-[A-Za-z]*[qm][A-Za-z0-9]*$/) return 1
        if (w[i] == "--") return 0
        if (w[i] !~ /^-/) return 0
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
    # the next line continues a pipe when this one ends in a single `|` (a trailing `\` after it is ignored)
    t = text
    sub(/[ \t]*\\?[ \t]*$/, "", t)
    continued = (t ~ /\|$/)
}
