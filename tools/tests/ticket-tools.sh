#!/usr/bin/env bash
# Tests for tools/ticket.sh (issue #70), against the stub gh in tools/tests/ticket-stubs/gh: a fake of the GitHub
# calls with its state in files, so no case reaches GitHub. Every case runs in a fresh "world" (a state directory)
# under one temporary directory. Each test function and comment cites the criterion or edge case it covers
# (#70-AC<n>, #70-AC<n>.<m>).
# Run from anywhere: tools/tests/ticket-tools.sh (VERBOSE=1 also shows the output of passing cases)
# shellcheck disable=SC2016 # the cases pass strings with literal $( ) and backticks on purpose
set -uo pipefail

tools="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$tools/ticket.sh"
stubs="$tools/tests/ticket-stubs"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# shellcheck source=lib/filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/filter.sh"
pass=0
failed=0

# Guard: every file this test writes lives under the fresh temporary directory, and git never looks above it
case "$work" in
    "${TMPDIR:-/tmp}"/*) ;;
    *) echo "Refusing to run: the work directory $work is not a fresh temporary directory" >&2; exit 1 ;;
esac
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$work"
mkdir -p "$work/home"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"$STUB_DIR/sleeps"\n' >"$work/sleep"
chmod +x "$work/sleep"

owner_token=gho_stubOwnerToken0001
active_token=gho_stubActiveToken9999
other_token=gho_stubOtherUser00003
repo=rodgallert/Elysium

# ---- worlds and fixtures ----------------------------------------------------------------------------------------

world=0
XENV=()
TT=5
new_world() {
    world=$((world + 1))
    STUB_DIR="$work/w$world"
    mkdir -p "$STUB_DIR/issue" "$STUB_DIR/comments" "$STUB_DIR/edits" "$STUB_DIR/pr" "$STUB_DIR/board" "$STUB_DIR/locks"
    : >"$STUB_DIR/branches"
    XENV=()
    TT=5
    put_issue 62 $'Epic: #1\n' "epic" open 2026-01-01T00:00:00Z "Environments"
}
# put_issue <n> <body> [labels csv] [state] [created_at] [title]
put_issue() {
    local n="$1" body="$2" labels="${3-ticket,type: feat}" state="${4-open}" created="${5-2026-01-01T00:00:00Z}" title="${6-feat(tools): a thing}"
    printf '%s' "$body" >"$STUB_DIR/body.tmp"
    jq -nc --argjson n "$n" --rawfile b "$STUB_DIR/body.tmp" --arg l "$labels" --arg s "$state" --arg c "$created" --arg t "$title" \
        '{number:$n, id:(9000 + $n), state:$s, title:$t, body:$b, labels:($l | split(",") | map(select(. != "") | {name:.})), assignees:[],
          created_at:$c, updated_at:"2026-05-01T00:00:00Z", html_url:("https://github.com/rodgallert/Elysium/issues/" + ($n|tostring))}' \
        >"$STUB_DIR/issue/$n.json"
    echo '[]' >"$STUB_DIR/comments/$n.json"
    echo '[]' >"$STUB_DIR/edits/$n.json"
}
put_comment() { # <n> <id> <text> [author] [created_at]
    jq -c --argjson id "$2" --arg b "$3" --arg u "https://api.github.com/repos/$repo/issues/$1" --arg l "${4:-rodgallert}" --arg c "${5:-2026-06-01T00:00:00Z}" \
        '. + [{id:$id, body:$b, issue_url:$u, user:{login:$l}, created_at:$c}]' "$STUB_DIR/comments/$1.json" >"$STUB_DIR/c.tmp" && mv "$STUB_DIR/c.tmp" "$STUB_DIR/comments/$1.json"
}
put_edits() { echo "$2" >"$STUB_DIR/edits/$1.json"; }
# snap <createdAt> <goal> [trailer] [header]: one userContentEdits node as GitHub returns it, the diff being the whole
# body of that revision (checked against the real history of #70, tools/tests/fixtures/ticket-70-edits.json)
snap() {
    local body
    printf -v body '%s\n\n## Goal\n%s\n\n## Out of scope\nNone.\n\nApproved: https://github.com/%s/issues/20#issuecomment-5001%s\n' \
        "${4-$'Epic: #62\nEstimate: 3 points'}" "$2" "$repo" "${3-}"
    jq -nc --arg c "$1" --arg d "$body" '{createdAt:$c, diff:$d}'
}
link_branch() { printf '%s\t%s\n' "$1" "$2" >>"$STUB_DIR/linked"; }
fault() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" >>"$STUB_DIR/faults"; }
# spec_issue <n> [approval time] [extra body lines]: an approved spec; created 2026-01-01, approved 2026-01-02
spec_issue() {
    local n="$1" at="${2:-2026-01-02T00:00:00Z}" body
    printf -v body 'Epic: #62\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#%s-AC1:** one\n\n## Out of scope\nNone.\n%s\nApproved: https://github.com/%s/issues/%s#issuecomment-5001\n' "$n" "${3-}" "$repo" "$n"
    put_issue "$n" "$body"
    put_comment "$n" 5001 "Issue last edited $at"
}
put_issue_body_append() { # <n> <text>: add a line at the end of the body (a Branch: or PR: line goes before the Approved: line)
    case "$2" in Branch:\ * | PR:\ *) put_trailer "$1" "$2"; return ;; esac
    jq -c --arg t "$2" '.body = (.body | rtrimstr("\n")) + "\n" + $t + "\n"' "$STUB_DIR/issue/$1.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/$1.json"
}
put_trailer() { # <n> <line>: add a bookkeeping line the way the script does: before the Approved: line, which stays last
    jq -c --arg t "$2" '.body |= (if test("\nApproved: [^\n]*\n?$") then sub("\n*(?<a>Approved: [^\n]*\n?)$"; "\n\n" + $t + "\n\n" + .a) else (rtrimstr("\n") + "\n" + $t + "\n") end)' "$STUB_DIR/issue/$1.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/$1.json"
}
body_of() { jq -j .body "$STUB_DIR/issue/$1.json"; }
state_of() { jq -r .state "$STUB_DIR/issue/$1.json"; }
comments_of() { jq -r '.[].body' "$STUB_DIR/comments/$1.json"; }
board_of() { cat "$STUB_DIR/board/$1" 2>/dev/null || echo none; }
writes() { cat "$STUB_DIR/writes.log" 2>/dev/null | grep -c "^$1\$" || true; }
all_writes() { cat "$STUB_DIR/writes.log" 2>/dev/null | wc -l; }
calls() { cat "$STUB_DIR/calls.log" 2>/dev/null | wc -l; }
calls_like() { cat "$STUB_DIR/calls.log" 2>/dev/null | grep -c -- "$1" || true; }
fingerprint() { # <n>: the observable end state of one issue
    jq -cS '{state, body, assignees: [.assignees[].login]}' "$STUB_DIR/issue/$1.json"
    comments_of "$1"
    board_of "$1"
    echo "branches: $(sort "$STUB_DIR/branches" | tr '\n' ' ')"
}
# t <args...>: runs ticket.sh in the current world; sets $out, $err and $rc
t() {
    local o="$work/out.tmp" e="$work/err.tmp"
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" \
        TICKET_TIMEOUT="$TT" TICKET_LOCK_DIR="$STUB_DIR/locks" "${XENV[@]}" bash "$script" "$@" >"$o" 2>"$e" </dev/null
    rc=$?
    out=$(<"$o")
    err=$(<"$e")
}
# tpath <dir> <command>...: a PATH directory holding only the named commands (to make gh or jq absent)
tpath() {
    local d="$1" c
    shift
    mkdir -p "$d"
    for c in "$@"; do ln -sf "$(command -v "$c")" "$d/$c"; done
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
one_line_err() { [ "$(wc -l <<<"$err")" -eq 1 ] && [ -n "$err" ]; }
eq() { [ "$1" = "$2" ]; }
no_secret() { ! grep -qE "gho_|ghp_|github_pat_" <<<"$out
$err"; }

# ---- #70-AC1: argument and account guards --------------------------------------------------------------------------

test_ac1() {
    new_world
    t
    check "#70-AC1 no command: exit 2, one usage line, no gh call" bash -c '[ '"$rc"' -eq 2 ] && [ "$(wc -l <<<"$1")" -eq 1 ] && grep -q "^Usage:" <<<"$1"' _ "$err"
    check "#70-AC1 no command: gh called zero times" eq "$(calls)" 0
    t frobnicate 5
    check "#70-AC1 unknown command: exit 2, usage line, zero calls" bash -c '[ '"$rc"' -eq 2 ] && grep -q "^Usage:" <<<"$1" && [ '"$(calls)"' -eq 0 ]' _ "$err"
    t start
    check "#70-AC1 start without a number: exit 2" rc_is 2
    t review 5
    check "#70-AC1 review without a PR number: exit 2" rc_is 2
    t file --title x
    check "#70-AC1 file with missing options: exit 2" rc_is 2
}

test_ac1_1_inputs() {
    local bad cmd
    for cmd in start ready 'done'; do
        for bad in 0 -1 007 12abc 12345678 "" https://github.com/rodgallert/Elysium/issues/5 "1 2"; do
            new_world
            t "$cmd" "$bad"
            check "#70-AC1.1 $cmd '$bad': exit 2 with a usage line, gh never called" bash -c '[ '"$rc"' -eq 2 ] && grep -q "^Usage:" <<<"$1" && [ '"$(calls)"' -eq 0 ]' _ "$err"
        done
    done
    for bad in 0 007 12345678 "" "1 2"; do
        new_world
        t review 5 "$bad"
        check "#70-AC1.1 review 5 '$bad': bad PR number, exit 2, gh never called" bash -c '[ '"$rc"' -eq 2 ] && [ '"$(calls)"' -eq 0 ]'
        t review "$bad" 5
        check "#70-AC1.1 review '$bad' 5: bad issue number, exit 2" rc_is 2
    done

    # a hostile branch in the body is rejected, not quoted: nothing is created or moved
    local hostile
    for hostile in '-x' 'feat/a b' 'feat/x..y' 'x/refs/heads/y' 'feat/$(id)'; do
        new_world
        spec_issue 20
        put_issue_body_append 20 "Branch: $hostile"
        t start 20
        check "#70-AC1.1 Branch: '$hostile' in the body is rejected (exit 1, no write)" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    done

    # a title with shell syntax only reaches gh through a body file
    new_world
    spec_issue 20
    jq -c '.title = "feat(tools): $(id) `id` x"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC1.1 start with a hostile title: exit 0, branch is a clean slug" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "feat/id-id-x" "'"$STUB_DIR"'/branches"'
    check "#70-AC1.1 the hostile title is nowhere in the recorded gh arguments" bash -c '! grep -qF "\$(id)" "'"$STUB_DIR"'/calls.log" && ! grep -qF "\`id\`" "'"$STUB_DIR"'/calls.log"'

    new_world
    printf 'Epic: #62\n\n## Goal\nx\n' >"$work/body.md"
    t file --title 'feat(x): $(id) `id`' --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC1.1 file with a \$(id) title: created, and the title is not in any gh argument" bash -c '[ '"$rc"' -eq 0 ] && ! grep -qF "\$(id)" "'"$STUB_DIR"'/calls.log" && [ "$(jq -r .title "'"$STUB_DIR"'/issue/101.json")" = "feat(x): \$(id) \`id\`" ]'
    new_world
    t file --title $'feat(x): a\nb' --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC1.1 file with a newline in the title: refused (exit 2), nothing created" bash -c '[ '"$rc"' -eq 2 ] && [ '"$(writes create)"' -eq 0 ]'
}

test_ac1_2_boundaries() {
    new_world
    put_issue 1 $'Epic: #62\n' "ticket,type: feat" closed
    put_issue 9999999 $'Epic: #62\n' "ticket,type: feat" closed
    t start 1
    check "#70-AC1.2 issue 1 is accepted" rc_is 0
    t start 9999999
    check "#70-AC1.2 issue 9999999 is accepted" rc_is 0
    t start 10000000
    check "#70-AC1.2 issue 10000000 is rejected (exit 2)" rc_is 2
}

test_ac1_6_account() {
    new_world
    XENV=(STUB_NO_OWNER=1)
    spec_issue 20
    t start 20
    check "#70-AC1.6 no login for the owner: exit 1, one line saying what to do" bash -c '[ '"$rc"' -eq 1 ] && [ "$(wc -l <<<"$1")" -eq 1 ] && grep -q "gh auth login" <<<"$1"' _ "$err"
    check "#70-AC1.6 ... and no call besides asking for the token" eq "$(calls_like '^none	api')" 0
    XENV=()
    local p="$work/nogh"
    rm -rf "$p"
    tpath "$p" bash env jq date sed awk grep cat mktemp sort head tail tr wc flock timeout rm mkdir dirname cut cp mv
    env -i PATH="$p" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" "$(command -v bash)" "$script" start 20 >"$work/o" 2>"$work/e"
    rc=$? out=$(<"$work/o") err=$(<"$work/e")
    check "#70-AC1.6 gh missing: exit 1, one line" bash -c '[ '"$rc"' -eq 1 ] && [ "$(wc -l <<<"$1")" -eq 1 ] && grep -qi "gh" <<<"$1"' _ "$err"
}

test_ac1_8_permissions() {
    new_world
    spec_issue 20
    t start 20
    check "#70-AC1.8 start works with the owner's token" rc_is 0
    check "#70-AC1.8 the token is asked for with --user rodgallert --hostname github.com" bash -c 'grep -qP "^none\tauth\ttoken\t--user\trodgallert\t--hostname\tgithub.com\t?$" "'"$STUB_DIR"'/calls.log"'
    check "#70-AC1.8 no gh auth switch call" eq "$(calls_like 'auth	switch')" 0
    check "#70-AC1.8 the active account's token is never read (no auth token call without --user)" bash -c '! grep -P "^none\tauth\ttoken\t?$" "'"$STUB_DIR"'/calls.log" && ! grep -P "auth\ttoken\t$" "'"$STUB_DIR"'/calls.log"'
    check "#70-AC1.8 every call carried the owner's token (the token lookup aside)" bash -c '! grep -v "^'"$owner_token"'" "'"$STUB_DIR"'/calls.log" | grep -v "auth.token.--user.rodgallert" >/dev/null'
    check "#70-AC1.8 the active account's token appears in no call" eq "$(calls_like "$active_token")" 0

    new_world
    spec_issue 20
    XENV=("GH_TOKEN=$other_token")
    t start 20
    check "#70-AC1.8 a preset GH_TOKEN of another login is refused (exit 1, no write)" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    check "#70-AC1.8 ... after asking only who it is" eq "$(calls)" 1
    XENV=("GH_TOKEN=$active_token")
    t start 20
    check "#70-AC1.8 a preset GH_TOKEN equal to the active account's is refused (exit 1)" rc_is 1

    new_world
    put_issue 20 $'Epic: #62\n' "ticket,type: feat" closed
    XENV=("GH_TOKEN=$owner_token")
    t start 20
    check "#70-AC1.8 a preset GH_TOKEN of the owner is accepted, and no auth token lookup follows" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(calls_like 'auth	token')"' -eq 0 ]'
}

test_ac1_9_environment() {
    new_world
    spec_issue 20
    XENV=(STUB_GH_VERSION=2.30.0)
    t start 20
    check "#70-AC1.9 gh below the minimum version: exit 1, one line, no call" bash -c '[ '"$rc"' -eq 1 ] && [ "$(wc -l <<<"$1")" -eq 1 ] && [ '"$(calls)"' -eq 0 ]' _ "$err"
    XENV=()
    local p="$work/nojq"
    rm -rf "$p"
    tpath "$p" bash env date sed awk grep cat mktemp sort head tail tr wc flock timeout rm mkdir dirname cut cp mv
    ln -sf "$stubs/gh" "$p/gh"
    env -i PATH="$p" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" "$(command -v bash)" "$script" start 20 >"$work/o" 2>"$work/e"
    rc=$? out=$(<"$work/o") err=$(<"$work/e")
    check "#70-AC1.9 jq absent: exit 1, one line naming jq" bash -c '[ '"$rc"' -eq 1 ] && [ "$(wc -l <<<"$1")" -eq 1 ] && grep -q jq <<<"$1"' _ "$err"
    check "#70-AC1.9 the test file starts with #!/usr/bin/env bash" bash -c 'head -1 "'"$tools"'/tests/ticket-tools.sh" | grep -x "#!/usr/bin/env bash" >/dev/null'
    check "#70-AC1.9 the script starts with #!/usr/bin/env bash" bash -c 'head -1 "'"$script"'" | grep -x "#!/usr/bin/env bash" >/dev/null'
}

test_ac1_10_observability() {
    local case_
    for case_ in start-ok start-502 start-active nonzero-xtrace; do
        new_world
        spec_issue 20
        XENV=()
        case "$case_" in
            start-502) fault '*issues/20' 99 502 ;;
            start-active) XENV=("GH_TOKEN=$active_token") ;;
            nonzero-xtrace) fault '*comments*' 99 502 ;;
        esac
        [ "$case_" = nonzero-xtrace ] && XENV+=(SHELLOPTS=xtrace)
        t start 20
        check "#70-AC1.10 no token in the output ($case_)" no_secret
    done
    new_world
    spec_issue 20
    XENV=(SHELLOPTS=xtrace)
    t start 20
    check "#70-AC1.10 with xtrace set by the caller (SHELLOPTS), a good run prints no token" no_secret
    check "#70-AC1.10 ... and no token value (GH_TOKEN)" silent_on "$owner_token"
}

# ---- #70-AC2: start is idempotent and ordered ----------------------------------------------------------------------

test_ac2_start() {
    new_world
    spec_issue 20
    t start 20
    check "#70-AC2 start: exit 0, ends with ok" bash -c '[ '"$rc"' -eq 0 ] && [ "$(tail -1 <<<"$1")" = ok ]' _ "$out"
    check "#70-AC2 one gh issue develop call" eq "$(writes develop)" 1
    check "#70-AC2 exactly one Branch: line, the last before the Approved: line (#111-AC6), which stays last" bash -c '[ "$(grep -c "^Branch: " <<<"$1")" -eq 1 ] && [ "$(grep -v "^$" <<<"$1" | tail -2 | sed -n 1p)" = "Branch: feat/a-thing" ] && tail -1 <<<"$1" | grep "^Approved: " >/dev/null' _ "$(body_of 20)"
    check "#70-AC2 board In progress" eq "$(board_of 20)" "In progress"
    check "#70-AC2 assigned to the account" eq "$(jq -r '.assignees[0].login' "$STUB_DIR/issue/20.json")" rodgallert
    check "#70-AC2 one comment: Started on branch feat/a-thing." bash -c '[ "$(jq -r "[.[] | select(.body | startswith(\"Started on branch feat/a-thing.\"))] | length" "'"$STUB_DIR"'/comments/20.json")" -eq 1 ]'
    check "#70-AC2.10 each step prints a line" bash -c 'grep -q "^branch: feat/a-thing" <<<"$1" && grep -q "^board: In progress" <<<"$1" && grep -q "^comment: posted" <<<"$1"' _ "$out"
    local before
    before=$(all_writes)
    t start 20
    check "#70-AC2 second start: exit 0, prints already started on <branch>" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "already started on feat/a-thing" <<<"$1"' _ "$out"
    check "#70-AC2.7 second run: zero writes of any kind" eq "$(all_writes)" "$before"
    check "#70-AC2.7 second run: still one develop, one body edit, one comment, one board move" bash -c '[ '"$(writes develop)"' -eq 1 ] && [ '"$(writes body)"' -eq 1 ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes board)"' -eq 1 ]'
}

test_ac2_1_inputs() {
    new_world
    spec_issue 20 "" $'```\nBranch: feat/in-a-fence\n```\nBranch: prose mention in the middle of the text\nMore text.'
    t start 20
    check "#70-AC2.1 Branch: text in a fence or in the middle is not the line: start proceeds" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes develop)"' -eq 1 ]'
    check "#70-AC2.1 ... and the trailing Branch: line is added once, before the Approved: line" bash -c '[ "$(grep -v "^$" <<<"$1" | tail -2 | sed -n 1p)" = "Branch: feat/a-thing" ] && [ "$(grep -c "^Branch: feat/a-thing" <<<"$1")" -eq 1 ]' _ "$(body_of 20)"

    new_world
    spec_issue 20
    put_issue_body_append 20 "Branch: feat/a-thing"
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch 20 feat/a-thing
    t start 20
    check "#70-AC2.1 a body that already has the Branch: line gets no second one" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "^Branch: " <<<"$1")" -eq 1 ] && [ '"$(writes develop)"' -eq 0 ]' _ "$(body_of 20)"
    check "#70-AC2.1 ... and the remaining steps are completed" bash -c '[ "'"$(board_of 20)"'" = "In progress" ] && [ '"$(writes comment)"' -eq 1 ]'
}

test_ac2_2_3_state() {
    new_world
    put_issue 20 ""
    t start 20
    check "#70-AC2.2 empty body: exit 1 (no crash), no Approved: line, no write" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "no Approved: line" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"

    new_world
    spec_issue 20
    jq -c '.state = "closed"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC2.3 closed issue: no-op, exit 0, says already" bash -c '[ '"$rc"' -eq 0 ] && grep -qi "^already" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out"

    new_world
    spec_issue 20
    put_issue_body_append 20 "Branch: feat/a-thing"
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch 20 feat/a-thing
    put_comment 20 7000 "Started on branch feat/a-thing."
    t start 20
    check "#70-AC2.3 already started (an earlier, hand-made start comment): no-op, exit 0" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "already started on feat/a-thing" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out"

    new_world
    spec_issue 20
    jq -c '.labels = [{name:"ticket"}]' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC2.3 a ticket without a type: label: exit 1 naming it, no write" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "type:" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"
}

test_ac2_5_concurrency() {
    new_world
    spec_issue 20
    XENV=(STUB_DEVELOP_DELAY=1)
    (t start 20) &
    local p1=$!
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" TICKET_TIMEOUT=5 \
        TICKET_LOCK_DIR="$STUB_DIR/locks" STUB_DEVELOP_DELAY=1 bash "$script" start 20 >"$work/o2" 2>"$work/e2" </dev/null &
    local p2=$!
    wait "$p1" "$p2"
    check "#70-AC2.5 two parallel starts: exactly one gh issue develop call" eq "$(writes develop)" 1
    check "#70-AC2.5 ... one Branch: line and one comment" bash -c '[ "$(grep -c "^Branch: " <<<"$1")" -eq 1 ] && [ '"$(writes comment)"' -eq 1 ]' _ "$(body_of 20)"
}

test_ac2_6_partial() {
    new_world
    spec_issue 20
    fault '*item-edit*' 2 502
    t start 20
    check "#70-AC2.6 board move fails twice (502) then works: exit 0, retried per AC5" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "In progress" ]'
    check "#70-AC2.6 ... one branch, one Branch: line, one comment" bash -c '[ '"$(writes develop)"' -eq 1 ] && [ '"$(writes comment)"' -eq 1 ] && [ "$(grep -c "^Branch: " <<<"$1")" -eq 1 ]' _ "$(body_of 20)"

    new_world
    spec_issue 20
    fault '*item-edit*' 99 502
    t start 20
    check "#70-AC2.6 board move fails for good: exit 1 naming the board step" bash -c '[ '"$rc"' -eq 1 ] && grep -qi "board" <<<"$1"' _ "$err"
    check "#70-AC2.6 ... branch and Branch: line exist, no comment yet" bash -c '[ '"$(writes develop)"' -eq 1 ] && [ '"$(writes comment)"' -eq 0 ] && grep -q "^Branch: " <<<"$1"' _ "$(body_of 20)"
    rm "$STUB_DIR/faults"
    t start 20
    check "#70-AC2.6 a re-run completes the rest: exit 0, board In progress, comment posted" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "In progress" ] && [ '"$(writes comment)"' -eq 1 ]'
    check "#70-AC5.3 a run stopped after the board move attempt and before the comment resumes safely on the next run" bash -c '[ "'"$(board_of 20)"'" = "In progress" ] && [ '"$(writes comment)"' -eq 1 ]'
    check "#70-AC5.7 retried and re-run writes never duplicate (write counts)" bash -c '[ '"$(writes develop)"' -eq 1 ] && [ '"$(writes body)"' -eq 1 ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes assign)"' -eq 1 ]'
    check "#70-AC2.6 ... with no second branch, no second Branch: line, no second comment" bash -c '[ '"$(writes develop)"' -eq 1 ] && [ '"$(writes body)"' -eq 1 ] && [ '"$(writes comment)"' -eq 1 ]'
}

test_ac2_9_branch_names() {
    new_world
    spec_issue 20
    jq -c '.title = "feat(x): Weird Título_ñ!! & More"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC2.9 other work: <type>/<slug>, slug lower-case [a-z0-9-] only" bash -c 'grep -qx "feat/weird-t-tulo-more" "'"$STUB_DIR"'/branches"'

    new_world
    put_issue 63 $'Epic: #1\n' epic open 2026-01-01T00:00:00Z "Phase 3: Accounts"
    spec_issue 21
    jq -c '.body |= sub("Epic: #62"; "Epic: #63") | .labels = [{name:"ticket"},{name:"type: fix"}] | .title = "fix(masquerade): Sign in"' "$STUB_DIR/issue/21.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/21.json"
    t start 21
    check "#70-AC2.9 a roadmap task (epic is a phase): <type>/p<n>-<slug>" bash -c 'grep -qx "fix/p3-sign-in" "'"$STUB_DIR"'/branches"'
}

# ---- #70-AC3: the spec gate -------------------------------------------------------------------------------------------

gate_refused() { [ "$rc" -eq 1 ] && [ "$(all_writes)" -eq 0 ]; }

test_ac3_gate() {
    new_world
    spec_issue 20
    jq -c '.body |= sub("\nApproved:.*\n$"; "\n")' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3 no Approved: line: refused, one line saying what is missing, ticket untouched" bash -c '[ '"$rc"' -eq 1 ] && says() { grep -qF "no Approved: line" <<<"$1"; }; says "$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"
    check "#70-AC3.10 no Approved: line is named" says "no Approved: line"

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-03T00:00:00Z 'A new goal.'),$(snap 2026-01-01T00:00:00Z 'A goal.')]"
    t start 20
    check "#70-AC3.3 a criteria edit after approval: refused with needs approval again" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    check "#70-AC3.10 ... naming approval older than edit at <time>" says "approval older than edit at 2026-01-03T00:00:00Z"
    check "#70-AC3.3 ... and needs approval again" says "needs approval again"

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-04T00:00:00Z 'A goal.' $'\n\nBranch: feat/a-thing\nPR: #4'),$(snap 2026-01-03T00:00:00Z 'A goal.' $'\n\nBranch: feat/a-thing'),$(snap 2026-01-02T00:00:00Z 'A goal.' '' $'Epic: #2\nEstimate: 5 points'),$(snap 2026-01-01T00:00:00Z 'A goal.')]"
    t start 20
    check "#70-AC3.3 revisions differing only in Epic:, Estimate:, Approved:, Branch: or PR: lines are ignored: gate passes" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-03T00:00:00Z $'A goal.\nPR: #4'),$(snap 2026-01-01T00:00:00Z 'A goal.')]"
    t start 20
    check "#70-AC3.3 a PR: line inside a spec section is not bookkeeping: refused" gate_refused

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-01T00:00:00Z 'A goal.')]"
    t start 20
    check "#70-AC3 a history of only the original revision has no edit: the creation time is the reference, gate passes" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-03T00:00:00Z 'B'),{\"createdAt\":\"2026-01-01T00:00:00Z\",\"diff\":null}]"
    t start 20
    check "#70-AC3.6 a revision with no text (null diff) is an unreadable history: exit 1, fails closed" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "edit history unreadable" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"

    new_world
    spec_issue 20
    put_comment 20 7001 "Spec change: criteria 2 changed"
    t start 20
    check "#70-AC3.3 a Spec change: comment alone does not move the reference" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[]"
    jq -c '.created_at = "2026-01-05T00:00:00Z"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3 empty edit history: the body's creation time is the reference (created after approval: refused)" bash -c '[ '"$rc"' -eq 1 ]'
    check "#70-AC3.10 ... naming that time" says "approval older than edit at 2026-01-05T00:00:00Z"
}

test_ac3_1_inputs() {
    local n=20
    new_world
    spec_issue $n
    put_issue 21 $'Epic: #62\n'
    put_comment 21 5002 "Issue last edited 2026-01-02T00:00:00Z"
    jq -c '.body |= sub("issuecomment-5001"; "issuecomment-5002")' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3.1 Approved: pointing at another issue's comment: refused" gate_refused

    new_world
    spec_issue 20
    jq -c '.body |= sub("issues/20#"; "issues/21#")' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3.1 Approved: link naming another issue number: refused" gate_refused

    new_world
    spec_issue 20
    jq -c '.body |= sub("Approved: .*\n$"; "Approved: soon\n")' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3.1 Approved: that is not a URL: refused" gate_refused

    new_world
    spec_issue 20
    jq -c '.[0].body = "Looks good to me"' "$STUB_DIR/comments/20.json" >"$STUB_DIR/c.tmp" && mv "$STUB_DIR/c.tmp" "$STUB_DIR/comments/20.json"
    t start 20
    check "#70-AC3.1 the comment's text is not Issue last edited <time>: refused" gate_refused

    local bad
    for bad in "yesterday" "2026-01-02" "2026-01-02 00:00:00" "2026-13-45T99:00:00Z" "2026-01-02T00:00:00Z extra"; do
        new_world
        spec_issue 20 "$bad"
        t start 20
        check "#70-AC3.1 malformed time '$bad': refused" gate_refused
    done
}

test_ac3_2_boundaries() {
    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-02T00:00:00Z 'B'),$(snap 2026-01-01T00:00:00Z 'A')]"
    t start 20
    check "#70-AC3.2 an edit exactly at the approval time passes" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-02T00:00:01Z 'B'),$(snap 2026-01-01T00:00:00Z 'A')]"
    t start 20
    check "#70-AC3.2 an edit one second later fails" gate_refused

    # 100 edits on one page and 101 (two pages): the spec edit is the oldest, the 99 or 100 newer ones touch only Branch:
    local base many
    base=$(date -u -d 2026-01-02T00:00:00Z +%s)
    for many in 100 101; do
        new_world
        spec_issue 20
        put_edits 20 "$(jq -nc --argjson base "$base" --argjson n "$many" '
            def body($goal; $branch): "Epic: #62\n\n## Goal\n" + $goal + "\n\n## Out of scope\nNone.\n\nBranch: " + $branch + "\n";
            [range(0; $n) as $i
             | if $i == ($n - 1) then {createdAt: (($base - 86400) | todate), diff: body("A"; "x")}
               elif $i == ($n - 2) then {createdAt: (($base + 86400) | todate), diff: body("B"; "x")}
               else {createdAt: (($base + 86400 + ($n - $i) * 60) | todate), diff: body("B"; "x" + ($i | tostring))} end]')"
        t start 20
        check "#70-AC3.2 $many edits: the spec edit is found" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "approval older than edit at 2026-01-03T00:00:00Z" <<<"$1"' _ "$out
$err"
        check "#70-AC3.2 $many edits: GraphQL pages read" eq "$(calls_like 'graphql')" "$((many == 100 ? 1 : 2))"
    done
}

test_ac3_4_time() {
    new_world
    spec_issue 20
    put_comment 20 7002 "a later comment"
    jq -c '.updated_at = "2026-09-09T00:00:00Z"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#70-AC3.4 a later updatedAt (label, comment) does not fail the gate" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-02T00:30:00+01:00 'B'),$(snap 2026-01-01T00:00:00Z 'A')]"
    t start 20
    check "#70-AC3.4 a +01:00 time (= 2026-01-01T23:30:00Z) is normalised, not compared as text: before the approval, passes" rc_is 0

    new_world
    spec_issue 20
    put_edits 20 "[$(snap 2026-01-02T00:30:00-01:00 'B'),$(snap 2026-01-01T00:00:00Z 'A')]"
    t start 20
    check "#70-AC3.4 a -01:00 time (= 01:30Z) is later than the approval: fails" gate_refused
}

test_ac3_6_partial() {
    new_world
    spec_issue 20
    jq -c '.updated_at = "2025-01-01T00:00:00Z"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    fault '*graphql*' 99 502
    t start 20
    check "#70-AC3.6 GraphQL failing after retries: exit 1, edit history unreadable, no write, no updatedAt fallback" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "edit history unreadable" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"

    new_world
    spec_issue 20
    put_edits 20 "$(jq -nc '[range(0; 101) | {createdAt: "2025-12-01T00:00:00Z", diff: "text"}]')"
    fault '*cursor=100*' 99 502
    t start 20
    check "#70-AC3.6 page 2 failing: the partial list is not accepted" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "edit history unreadable" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$out
$err"
}

test_ac3_9_query() {
    new_world
    spec_issue 20
    t start 20
    check "#70-AC3.9 the GraphQL query the script sends equals the fixture" cmp -s "$STUB_DIR/query.txt" "$tools/tests/fixtures/ticket-edits.graphql"
}

# ---- #70-AC4: review, ready, done and file ----------------------------------------------------------------------------

started_issue() { # <n>: a started ticket (Branch: line, branch, comment)
    spec_issue "$1"
    put_issue_body_append "$1" "Branch: feat/a-thing"
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch "$1" feat/a-thing
}

test_ac4_review() {
    new_world
    started_issue 20
    t review 20 9
    check "#70-AC4 review: exit 0, one PR: #9 line after Branch:, board In review, comment posted" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -v "^\$" <<<"$1" | grep -v "^Approved: " | tail -2 | tr "\n" "|")" = "Branch: feat/a-thing|PR: #9|" ] && [ "'"$(board_of 20)"'" = "In review" ] && [ '"$(writes comment)"' -eq 1 ]' _ "$(body_of 20)"
    check "#70-AC4 ... the comment reads In review: #9." bash -c 'comments_of() { :; }; grep -qF "In review: #9." <<<"$1"' _ "$(comments_of 20)"
    check "#70-AC4.10 one line per step, then ok" bash -c 'grep -q "^pr: " <<<"$1" && grep -q "^board: In review" <<<"$1" && [ "$(tail -1 <<<"$1")" = ok ]' _ "$out"
    local before
    before=$(all_writes)
    t review 20 9
    check "#70-AC4.7 review twice with the same PR changes nothing" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(all_writes)"' -eq '"$before"' ]'
    t review 20 10
    check "#70-AC4.3 a second, different PR number is refused (exit 1), no stacked PR: line" bash -c '[ '"$rc"' -eq 1 ] && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ] && [ '"$(all_writes)"' -eq '"$before"' ]' _ "$(body_of 20)"

    new_world
    started_issue 20
    jq -c '.state = "closed"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t review 20 9
    check "#70-AC4.3 review on a closed issue is refused (exit 1), no write" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'

    new_world
    started_issue 20
    fault '*-X POST*comments*' 1 502 after
    t review 20 9
    check "#70-AC5.7 a retried comment write is not duplicated (the answer was lost)" eq "$(writes comment)" 1
    check "#70-AC4.6 the comment's answer is lost after it was posted: the retry posts no second comment" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ]'
}

test_ac4_ready() {
    new_world
    started_issue 20
    t ready 20
    check "#70-AC4.3 ready without a PR: line: exit 1, no board move" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes board)"' -eq 0 ]'
    t review 20 9
    t ready 20
    check "#70-AC4 ready with a PR: line: board Ready to Merge" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "Ready to Merge" ]'
    check "#70-AC4.10 ends with ok" bash -c '[ "$(tail -1 <<<"$1")" = ok ]' _ "$out"
}

test_ac4_done() {
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    t 'done' 20
    check "#70-AC4 done: board Done, issue closed, comment Done in #9. once" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = Done ] && [ "'"$(state_of 20)"'" = closed ] && [ '"$(writes comment)"' -eq 1 ] && grep -qF "Done in #9." <<<"$1"' _ "$(comments_of 20)"
    t 'done' 20
    check "#70-AC4.7 done twice: one comment, closed once" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes close)"' -eq 1 ]'
    check "#70-AC4.7 done twice: the second run writes nothing (no second board move)" bash -c '[ '"$(writes board)"' -eq 1 ] && [ '"$(all_writes)"' -eq 3 ]'

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    jq -c '.state = "closed"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t 'done' 20
    check "#70-AC4 done when the merge already closed the issue: no close call, comment still posted once" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes close)"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && [ "'"$(board_of 20)"'" = Done ]'

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9 false
    t 'done' 20
    check "#70-AC4.3 done on an open issue with no merged PR: exit 1, nothing written" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'

    new_world
    started_issue 20
    t 'done' 20
    check "#70-AC4.3 done without a PR: line: exit 1" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" TICKET_TIMEOUT=5 \
        TICKET_LOCK_DIR="$STUB_DIR/locks" bash "$script" 'done' 20 >"$work/o3" 2>"$work/e3" </dev/null &
    local p1=$!
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" TICKET_TIMEOUT=5 \
        TICKET_LOCK_DIR="$STUB_DIR/locks" bash "$script" 'done' 20 >"$work/o4" 2>"$work/e4" </dev/null &
    local p2=$!
    wait "$p1" "$p2"
    check "#70-AC4.5 two done runs at once post one comment" eq "$(writes comment)" 1

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    fault '*item-edit*' 99 502
    t 'done' 20
    check "#70-AC4.6 board fails for good: exit 1 naming the board step" bash -c '[ '"$rc"' -eq 1 ] && grep -qi board <<<"$1"' _ "$err"
    rm "$STUB_DIR/faults"
    t 'done' 20
    check "#70-AC4.6 a re-run finishes: board Done, one comment, closed once" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = Done ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes close)"' -eq 1 ]'

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    fault '*-X POST*comments*' 1 502 after
    t 'done' 20
    check "#70-AC4.6 the comment posted but the answer was lost: no second comment" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ]'
}

file_body() { # <extra text>
    printf 'Epic: #62\n\n## Goal\nA goal.\n\n- **#<issue>-AC1:** one\n  - **#<issue>-AC1.1 inputs:** two\n%s' "${1-}" >"$work/body.md"
}

test_ac4_file() {
    new_world
    file_body
    t file --title "feat(tools): a thing" --type feat --epic 62 --milestone "Workflow v1" --body-file "$work/body.md"
    check "#70-AC4 file: exit 0, prints the number and URL" bash -c '[ '"$rc"' -eq 0 ] && grep -qF "101" <<<"$1" && grep -qF "https://github.com/rodgallert/Elysium/issues/101" <<<"$1"' _ "$out"
    check "#70-AC4 ... labels ticket and type: feat, milestone 3, Epic: line first" bash -c '[ "$(jq -c "[.labels[].name]" "'"$STUB_DIR"'/issue/101.json")" = "[\"ticket\",\"type: feat\"]" ] && [ "$(jq .milestone "'"$STUB_DIR"'/issue/101.json")" = 3 ] && [ "$(head -1 <<<"$1")" = "Epic: #62" ]' _ "$(body_of 101)"
    check "#70-AC4 ... every #<issue>-AC placeholder replaced with the number" bash -c '! grep -qF "<issue>" <<<"$1" && grep -qF "#101-AC1.1" <<<"$1"' _ "$(body_of 101)"
    check "#70-AC4.10 one line per step, then ok" bash -c '[ "$(tail -1 <<<"$1")" = ok ]' _ "$out"

    new_world
    printf 'Goal only\n' >"$work/body.md"
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.1 body without the first-line Epic: #<n>: exit 1, nothing created" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'
    file_body
    t file --title "feat(x): y" --type wibble --epic 62 --body-file "$work/body.md"
    check "#70-AC4.1 unknown type: exit 1, nothing created" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'
    t file --title "feat(x): y" --type feat --epic 62 --milestone "No such" --body-file "$work/body.md"
    check "#70-AC4.1 unknown milestone: exit 1, nothing created" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/missing.md"
    check "#70-AC4.1 body file missing: exit 1, nothing created" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'

    file_body $'\nStill a <issue> left\n'
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.1 a body that still has a placeholder after replacement: exit 1, says the issue was created, with its number" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#101" <<<"$1" && grep -qi "created" <<<"$1"' _ "$out
$err"

    new_world
    printf 'Epic: #62\n\n## Goal\nNo placeholders.\n' >"$work/body.md"
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.2 a body with no placeholders is created as is, without an edit" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes body)"' -eq 0 ]'
    check "#70-AC4.2 ... and its text is unchanged" eq "$(body_of 101)" "$(cat "$work/body.md")"

    new_world
    { printf 'Epic: #62\n\n'; for _ in $(seq 200); do printf -- '- **#<issue>-AC1:** x\n'; done; } >"$work/body.md"
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.2 200 placeholders: all replaced" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "#101-AC1" <<<"$1")" -eq 200 ] && ! grep -qF "<issue>" <<<"$1"' _ "$(body_of 101)"

    new_world
    file_body
    fault '*-X PATCH*' 99 502
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 creating works but editing the body fails: exit 1 naming issue #101" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#101" <<<"$1"' _ "$out
$err"
    rm "$STUB_DIR/faults"
    t file --issue 101 --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 re-run by number (--issue 101): the body is fixed and no second issue is created" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes create)"' -eq 1 ] && ! grep -qF "<issue>" <<<"$1"' _ "$(body_of 101)"
}

# ---- #70-AC5: failure handling against GitHub -------------------------------------------------------------------------

read_fault() { printf 'api repos/%s/issues/20' "$repo"; }

test_ac5_retries() {
    new_world
    spec_issue 20
    fault "$(read_fault)" 3 502
    t start 20
    check "#70-AC5.2 failing 3 times then succeeding on the 4th attempt succeeds" rc_is 0
    check "#70-AC5 backoff 2 s, 4 s, 8 s" eq "$(tr '\n' ' ' <"$STUB_DIR/sleeps")" "2 4 8 "

    new_world
    spec_issue 20
    fault "$(read_fault)" 4 502
    t start 20
    check "#70-AC5.2 failing 4 times: non-zero exit, step and HTTP status named" bash -c '[ '"$rc"' -ne 0 ] && grep -qF "502" <<<"$1" && grep -qi "read" <<<"$1"' _ "$err"
    check "#70-AC5.10 the failure line holds neither the token nor the body" bash -c '! grep -qF "A goal." <<<"$1" && ! grep -qF "'"$owner_token"'" <<<"$1"' _ "$out
$err"
    check "#70-AC5.2 exactly 4 attempts" eq "$(calls_like 'issues/20[[:space:]]*$')" 4

    new_world
    spec_issue 20
    fault "$(read_fault)" 1 rl-secondary:7
    t start 20
    check "#70-AC5 a secondary rate limit honours Retry-After (7 s)" bash -c '[ '"$rc"' -eq 0 ] && [ "$(cat "'"$STUB_DIR"'/sleeps")" = 7 ]'

    local ra
    for ra in "abc:60" "-5:60" "300:60" "0:0"; do
        new_world
        spec_issue 20
        fault "$(read_fault)" 1 "rl-secondary:${ra%%:*}"
        t start 20
        check "#70-AC5.1 Retry-After '${ra%%:*}' waits ${ra##*:} s" bash -c '[ "$(head -1 "'"$STUB_DIR"'/sleeps")" = "'"${ra##*:}"'" ]'
    done

    new_world
    spec_issue 20
    fault "$(read_fault)" 99 rl-primary
    t start 20
    check "#70-AC5 a primary rate limit retried 3 times, then exit non-zero, reported as a rate limit" bash -c '[ '"$rc"' -ne 0 ] && grep -qi "rate limit" <<<"$1" && ! grep -qi "not found" <<<"$1" && [ "$(wc -l <"'"$STUB_DIR"'/sleeps")" -eq 3 ]' _ "$err"
    check "#70-AC5 ... waits per the reset time (1..60 s), never hammering" bash -c 'while read -r s; do [ "$s" -ge 1 ] && [ "$s" -le 60 ] || exit 1; done <"'"$STUB_DIR"'/sleeps"'

    new_world
    spec_issue 20
    fault "$(read_fault)" 99 404
    t start 20
    check "#70-AC5 a 404 is reported as not found and is not retried" bash -c '[ '"$rc"' -ne 0 ] && grep -qi "not found" <<<"$1" && [ '"$(calls_like 'issues/20[[:space:]]*$')"' -eq 1 ]' _ "$err"

    new_world
    spec_issue 20
    fault "$(read_fault)" 99 perm
    t start 20
    check "#70-AC5.8 a 403 permission error is not retried and says so" bash -c '[ '"$rc"' -ne 0 ] && grep -qi "permission" <<<"$1" && ! grep -qi "rate limit" <<<"$1" && [ '"$(calls_like 'issues/20[[:space:]]*$')"' -eq 1 ]' _ "$err"
}

test_ac5_4_timeout() {
    new_world
    spec_issue 20
    TT=1
    fault "$(read_fault)" 1 hang
    t start 20
    check "#70-AC5.4 a hanging gh call is killed after the timeout and counted as a failed attempt; the next succeeds" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(calls_like 'issues/20[[:space:]]*$')"' -ge 2 ]'
    new_world
    spec_issue 20
    TT=1
    fault "$(read_fault)" 3 hang
    t start 20
    check "#70-AC5 timeouts back off 2 s, 4 s, 8 s like a 5xx" eq "$(tr '\n' ' ' <"$STUB_DIR/sleeps")" "2 4 8 "
    new_world
    spec_issue 20
    TT=1
    fault "$(read_fault)" 99 hang
    t start 20
    check "#70-AC5.4 a call that always hangs: non-zero exit saying it timed out" bash -c '[ '"$rc"' -ne 0 ] && grep -qi "timed out" <<<"$1"' _ "$err"
}

test_ac5_5_isolation() {
    new_world
    spec_issue 20
    spec_issue 21
    fault "api repos/$repo/issues/20" 99 rl-secondary:1
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" TICKET_TIMEOUT=5 \
        TICKET_LOCK_DIR="$STUB_DIR/locks" bash "$script" start 20 >"$work/o5" 2>"$work/e5" </dev/null &
    local p1=$!
    env -i PATH="$stubs:$PATH" HOME="$work/home" TICKET_TOOLS_TEST=1 STUB_DIR="$STUB_DIR" TICKET_SLEEP="$work/sleep" TICKET_TIMEOUT=5 \
        TICKET_LOCK_DIR="$STUB_DIR/locks" bash "$script" start 21 >"$work/o6" 2>"$work/e6" </dev/null &
    local p2=$!
    wait "$p1" "$p2"
    check "#70-AC5.5 the issue that was not rate limited is unaffected and ran each step once" bash -c '[ "'"$(board_of 21)"'" = "In progress" ] && [ '"$(writes develop)"' -eq 1 ] && [ '"$(writes comment)"' -eq 1 ]'
    check "#70-AC5.5 the rate limited one made no write" bash -c '[ "'"$(board_of 20)"'" = none ]'
}

test_ac5_6_nth_call() {
    # an outage starting at the Nth call, for every N: non-zero exit, and a re-run ends where an uninterrupted run does
    new_world
    spec_issue 20
    t start 20
    local total want n
    total=$(calls)
    want=$(fingerprint 20)
    for n in $(seq 1 "$total"); do
        new_world
        spec_issue 20
        echo "$n" >"$STUB_DIR/failnth"
        t start 20
        local first_rc=$rc
        rm -f "$STUB_DIR/failnth"
        t start 20
        check "#70-AC5.6 outage from call $n of $total: first run exits non-zero" eq "$first_rc" 1
        check "#70-AC5.6 outage from call $n: the re-run succeeds and ends in the uninterrupted state" bash -c '[ '"$rc"' -eq 0 ] && [ "$(cat <<<"$1")" = "$2" ]' _ "$(fingerprint 20)" "$want"
    done
}

test_ac5_9_jq() {
    check "#70-AC5.9 the script and the library use no jq builtin newer than 1.6" bash -c '! grep -nE "\b(pick|abs|toarray|ltrimstr_|trim|ltrim|rtrim|have_decnum|have_literal_numbers|splits|getpath\\()\b" "'"$tools"'/ticket.sh" "'"$tools"'/gh-lib.sh" 2>/dev/null | grep -v "^.*#"'
    jq --version | grep '^jq-1\.6' >/dev/null || echo "note: jq $(jq --version) here, not 1.6: the 1.6 filters were checked by the builtin scan only"
}


# ---- review findings on the first version -----------------------------------------------------------------------------

# approved_last <file>: the body in the file with its Approved: line moved to the end (bodies written before #111 end with Branch: and PR:)
approved_last() { grep -v '^Approved: ' "$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; grep '^Approved: ' "$1"; }

test_real_history() {
    # #70's own edit history as GitHub returned it: the last spec edit is 21:37:14Z, which is the approval time
    new_world
    jq -r '.[0].diff' "$tools/tests/fixtures/ticket-70-edits.json" >"$work/b70.txt"
    put_issue 70 "$(approved_last "$work/b70.txt")"$'\n' "ticket,type: feat" open 2026-11-17T21:28:47Z "feat(tools): ticket.sh with a stubbed-gh test harness"
    put_comment 70 6961927228 "Issue last edited 2026-11-17T21:37:14Z" rodgallert 2026-11-17T21:47:07Z
    cp "$tools/tests/fixtures/ticket-70-edits.json" "$STUB_DIR/edits/70.json"
    echo feat/ticket-script >>"$STUB_DIR/branches"
    link_branch 70 feat/ticket-script
    t start 70
    check "#70-AC3 the real history of #70 (full-body revisions) passes the gate: last spec edit 21:37:14Z" rc_is 0
    new_world
    put_issue 70 "$(approved_last "$work/b70.txt")"$'\n' "ticket,type: feat" open 2026-11-17T21:28:47Z "feat(tools): ticket.sh with a stubbed-gh test harness"
    put_comment 70 6961927228 "Issue last edited 2026-11-17T21:37:13Z" rodgallert 2026-11-17T21:47:07Z
    cp "$tools/tests/fixtures/ticket-70-edits.json" "$STUB_DIR/edits/70.json"
    echo feat/ticket-script >>"$STUB_DIR/branches"
    link_branch 70 feat/ticket-script
    t start 70
    check "#70-AC3.2 one second before the real last spec edit: refused, naming 21:37:14Z" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "approval older than edit at 2026-11-17T21:37:14Z" <<<"$1"' _ "$out
$err"
}

test_trusted_comments() {
    # only comments by the owner count: markers, the Started on branch text and the approval
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    put_comment 20 7100 $'<!-- ticket.sh:done -->' stranger
    t 'done' 20
    check "#70-AC4.6 a stranger's marker comment is ignored: done runs (board, close, its own comment)" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = Done ] && [ '"$(writes comment)"' -eq 1 ] && ! grep -q "^already" <<<"$1"' _ "$out"

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    put_comment 20 7100 'see <!-- ticket.sh:done --> in the middle of a line'
    t 'done' 20
    check "#70-AC4.6 a marker inside a longer line does not count (whole-line match): done runs" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ]'

    new_world
    started_issue 20
    put_comment 20 7100 $'In review: #9.\n\n<!-- ticket.sh:review:9 -->' stranger
    put_issue_body_append 20 "PR: #9"
    t review 20 9
    check "#70-AC4.6 a stranger's review marker is ignored: review moves the board and comments" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "In review" ] && [ '"$(writes comment)"' -eq 1 ]'

    new_world
    spec_issue 20
    put_issue_body_append 20 "Branch: feat/a-thing"
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch 20 feat/a-thing
    put_comment 20 7100 "Started on branch feat/a-thing." stranger
    t start 20
    check "#70-AC2.3 a stranger's Started on branch comment is ignored: start finishes the remaining steps" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && ! grep -q "^already" <<<"$1"' _ "$out"

    new_world
    spec_issue 20
    jq -c '.[0].user.login = "stranger"' "$STUB_DIR/comments/20.json" >"$STUB_DIR/c.tmp" && mv "$STUB_DIR/c.tmp" "$STUB_DIR/comments/20.json"
    t start 20
    check "#70-AC3.1 an approval comment by another account is refused" gate_refused

    new_world
    spec_issue 20 2099-01-01T00:00:00Z
    t start 20
    check "#70-AC3.1 an approval claiming a time later than the comment's own created_at is refused" gate_refused
    check "#70-AC3.10 ... and the line says so" says "later than the comment"
}

test_linked_branch() {
    new_world
    spec_issue 20
    echo feat/a-thing >>"$STUB_DIR/branches"
    t start 20
    check "#111-AC3.7 a branch of that name that is not linked to the issue is not touched: the new branch is feat/a-thing-2" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "feat/a-thing-2" "'"$STUB_DIR"'/branches" && [ "$(tail -1 "'"$STUB_DIR"'/linked" | cut -f2)" = feat/a-thing-2 ]'

    new_world
    spec_issue 20
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch 21 feat/a-thing
    t start 20
    check "#111-AC3.7 a branch linked to another issue is not used either: feat/a-thing-2" bash -c '[ '"$rc"' -eq 0 ] && [ "$(tail -1 "'"$STUB_DIR"'/linked")" = "$(printf "20\tfeat/a-thing-2")" ]'

    new_world
    spec_issue 20
    echo feat/a-thing >>"$STUB_DIR/branches"
    link_branch 20 feat/a-thing
    t start 20
    check "#70-AC2.6 a branch already linked to this issue is used (no second develop)" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes develop)"' -eq 0 ]'
}

test_file_guards() {
    file_body
    new_world
    put_issue 70 $'Epic: #62\n## Goal\nan approved spec\n' "ticket,type: feat" open 2026-01-01T00:00:00Z "feat(x): y"
    t file --issue 70 --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 --issue pointing at an issue with another body is refused, body untouched" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes body)"' -eq 0 ]'
    new_world
    file_body
    put_issue 70 "$(cat "$work/body.md")" "ticket,type: feat" open 2026-01-01T00:00:00Z "feat(other): title"
    t file --issue 70 --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 --issue with a different title is refused" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes body)"' -eq 0 ]'
    new_world
    put_issue 70 "$(cat "$work/body.md")" "ticket,type: feat" open 2026-01-01T00:00:00Z "feat(x): y"
    jq -c '.pull_request = {}' "$STUB_DIR/issue/70.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/70.json"
    t file --issue 70 --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 --issue pointing at a pull request is refused" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes body)"' -eq 0 ]'

    # a lost create answer is recovered only by the issue this run created
    new_world
    put_issue 70 "$(cat "$work/body.md")" "ticket,type: feat" open 2026-01-01T00:00:00Z "feat(x): y"
    fault 'api -X POST repos/rodgallert/Elysium/issues --input*' 99 502
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 the create really failed and an older issue has the same title and body: it is not adopted, exit 1" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes body)"' -eq 0 ] && [ "$(jq -r .body "'"$STUB_DIR"'/issue/70.json")" = "$(cat "'"$work"'/body.md")" ]'
    new_world
    file_body
    put_issue 70 "$(cat "$work/body.md")" "ticket,type: feat" open "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "feat(x): y"
    jq -c '.pull_request = {}' "$STUB_DIR/issue/70.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/70.json"
    fault 'api -X POST repos/rodgallert/Elysium/issues --input*' 99 502
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC4.6 a recent pull request with the same title is not adopted" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes body)"' -eq 0 ]'
    new_world
    file_body
    fault 'api -X POST repos/rodgallert/Elysium/issues --input*' 1 502 after
    t file --title "feat(x): y" --type feat --epic 62 --body-file "$work/body.md"
    check "#70-AC5.7 the create's answer is lost after it took effect: the issue just created is recovered, one create" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes create)"' -eq 1 ] && ! grep -qF "<issue>" <<<"$1"' _ "$(body_of 101)"
}

test_rate_limit_waits() {
    new_world
    spec_issue 20
    fault "$(read_fault)" 99 rl-bare
    t start 20
    check "#70-AC5 a rate limit without a readable Retry-After or reset waits the 60 s cap before each retry" bash -c '[ '"$rc"' -ne 0 ] && [ "$(tr "\n" " " <"'"$STUB_DIR"'/sleeps")" = "60 60 60 " ] && grep -qi "rate limit" <<<"$1"' _ "$err"
    new_world
    spec_issue 20
    fault "$(read_fault)" 99 rl-graphql
    t start 20
    check "#70-AC5 a GraphQL rate limit (no HTTP status) is retried and reported as a rate limit" bash -c '[ '"$rc"' -ne 0 ] && [ '"$(calls_like 'issues/20[[:space:]]*$')"' -eq 4 ] && grep -qi "rate limit" <<<"$1"' _ "$err"
    new_world
    spec_issue 20
    fault "$(read_fault)" 1 429
    t start 20
    check "#70-AC5 a 429 is a rate limit: waits 60 s, then succeeds" bash -c '[ '"$rc"' -eq 0 ] && [ "$(cat "'"$STUB_DIR"'/sleeps")" = 60 ]'
}

# ---- #70-AC6: the skill and the docs --------------------------------------------------------------------------------

test_ac6_docs() {
    local skill="$tools/../.claude/skills/ticket-flow/SKILL.md" wf="$tools/../Docs/workflow.md" cmd
    for cmd in start review ready 'done' file; do
        check "#70-AC6.3 the skill documents tools/ticket.sh $cmd" grep -qF "tools/ticket.sh $cmd" "$skill"
    done
    check "#70-AC6 workflow.md tells to run tools/ticket.sh" grep -qF "tools/ticket.sh" "$wf"
    check "#70-AC6 the docs say the script is the only place the approval time and the spec gate are computed" bash -c 'grep -qi "only place" "'"$skill"'" && grep -qi "only place" "'"$wf"'"'
    check "#70-AC6 the manual fallback is only: if the script fails, say so and stop" grep -qi "if the script fails, say so and stop" "$skill"
    check "#70-AC6.6 the docs say what to do when a step fails (report its last line, never switch accounts)" grep -qi "report its last line" "$skill"
    check "#70-AC6.7 the docs say a re-run is safe" grep -qi "re-run is safe" "$skill"
    check "#70-AC6.8 the docs repeat never gh auth switch" bash -c 'grep -qF "gh auth switch" "'"$skill"'" && grep -qi "never.*gh auth switch" "'"$skill"'"'
    check "#70-AC6 tools/tests/ticket-tools.sh is in the set tools/tests/run-all.sh runs in the gate job" grep -qE "^parallel=\(([^)]* )?ticket-tools[ )]" "$tools/tests/run-all.sh"
    check "#70-AC6 tools/tests/ticket-tools.sh is listed in workflow.md" grep -qF "tools/tests/ticket-tools.sh" "$wf"
}

test_lint() {
    if command -v shellcheck >/dev/null; then
        check "#70-AC6 shellcheck: script, library, test file and stub" shellcheck -x "$script" "$tools/gh-lib.sh" "$tools/tests/ticket-tools.sh" "$stubs/gh"
    else
        echo "note: shellcheck is not installed here; run it on the script, library, test file and stub (CI image has it)"
    fi
}

# ---- #111-AC1: file --label and the sub-issue link --------------------------------------------------------------------

labels_of() { jq -c '[.labels[].name]' "$STUB_DIR/issue/$1.json"; }
tf() { t file --title "feat(tools): a thing" --type feat --epic 62 --body-file "$work/body.md" "$@"; }

test_111_ac1() {
    new_world
    file_body
    tf --label security
    check "#111-AC1 file --label security: exit 0, labels ticket, type: feat and security" bash -c '[ '"$rc"' -eq 0 ] && [ "$1" = "[\"ticket\",\"type: feat\",\"security\"]" ]' _ "$(labels_of 101)"
    check "#111-AC1 the new issue is a real sub-issue of the epic (one sub-issues API link, its issue id)" bash -c '[ "$(cat "'"$STUB_DIR"'/subs")" = "$(printf "62\t9101")" ] && [ '"$(writes sublink)"' -eq 1 ]'
    check "#111-AC1.10 the output names the label added and the epic it was linked to" bash -c 'grep -q "^label: security" <<<"$1" && grep -q "^epic: linked to #62" <<<"$1" && [ "$(tail -1 <<<"$1")" = ok ]' _ "$out"
    check "#111-AC1.8 every call carries the owner token only" bash -c '! grep -q "gho_stubActive" "'"$STUB_DIR"'/calls.log"'

    new_world
    file_body
    tf
    check "#111-AC1.2 zero --label options: just ticket and the type label, still linked" bash -c '[ '"$rc"' -eq 0 ] && [ "$1" = "[\"ticket\",\"type: feat\"]" ] && [ '"$(writes sublink)"' -eq 1 ]' _ "$(labels_of 101)"
    new_world
    file_body
    tf --label security --label stretch --label SECURITY --label Stretch
    check "#111-AC1.2 several --label options, duplicates added once" bash -c '[ '"$rc"' -eq 0 ] && [ "$1" = "[\"ticket\",\"type: feat\",\"security\",\"stretch\"]" ]' _ "$(labels_of 101)"
    new_world
    file_body
    tf --label SeCuRiTy --label stretch --label epic
    check "#111-AC1.1 --label matches an existing label case-insensitively (stored with the repo's spelling), three labels" bash -c '[ '"$rc"' -eq 0 ] && [ "$1" = "[\"ticket\",\"type: feat\",\"security\",\"stretch\",\"epic\"]" ]' _ "$(labels_of 101)"

    new_world
    file_body
    tf --label security --label nonesuch
    check "#111-AC1.1 a label that does not exist: exit 1 naming it, nothing filed, nothing created" bash -c '[ '"$rc"' -eq 1 ] && grep -qF nonesuch <<<"$1" && [ '"$(writes create)"' -eq 0 ] && [ '"$(writes label)"' -eq 0 ]' _ "$err"

    new_world
    file_body
    put_issue 64 $'Epic: #1\n' "ticket" open
    t file --title "feat(tools): a thing" --type feat --epic 64 --body-file "$work/body.md"
    check "#111-AC1.1 an Epic: line naming an issue that is not labelled epic fails before filing" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'
    printf 'Epic: #999\n\n## Goal\nx\n' >"$work/body2.md"
    t file --title "feat(tools): a thing" --type feat --epic 999 --body-file "$work/body2.md"
    check "#111-AC1.1 an epic number that is no issue of this repository: exit 1, nothing filed" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'
    printf 'Epic: other/repo#62\n\n## Goal\nx\n' >"$work/body2.md"
    t file --title "feat(tools): a thing" --type feat --epic 62 --body-file "$work/body2.md"
    check "#111-AC1.1 an Epic: line naming another repository's issue is refused, nothing filed" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ]'

    new_world
    file_body
    jq -c '.state = "closed"' "$STUB_DIR/issue/62.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/62.json"
    tf
    check "#111-AC1.3 a closed epic is refused, nothing filed" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ] && grep -qi closed <<<"$1"' _ "$err"

    new_world
    file_body
    fault '*-X POST*sub_issues*' 99 502
    tf --label security
    check "#111-AC1.6 the link fails after the issue was created: exit 1, names the issue number and the step" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#101" <<<"$1" && grep -qi "sub-issue" <<<"$1" && [ '"$(writes create)"' -eq 1 ]' _ "$err"
    rm "$STUB_DIR/faults"
    tf --label security --issue 101
    check "#111-AC1.6 --issue finishes the link without a second issue" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes create)"' -eq 1 ] && [ "$(cat "'"$STUB_DIR"'/subs")" = "$(printf "62\t9101")" ]'
    tf --label security --issue 101
    check "#111-AC1.7 linking an issue that is already a sub-issue is a no-op: exit 0, one link write" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes sublink)"' -eq 1 ] && grep -q "already" <<<"$1"' _ "$out"
}

# ---- #111-AC3: done for a PR that closed the issue, ready comment, branch names ----------------------------------------

# closes <issue> <pr> [merged] [base]: PR <pr> closes the issue (the closing references the script reads)
closes() {
    mkdir -p "$STUB_DIR/closers"
    put_closers "$1" "[$(closer "$2" "${3:-true}" "${4:-main}" false)]"
}
set_board() { mkdir -p "$STUB_DIR/board"; echo "$2" >"$STUB_DIR/board/$1"; }
put_closers() { echo "$2" >"$STUB_DIR/closers/$1.json"; }
closer() { # <number> <merged> <base> <cross> [repository]
    printf '{"number":%s,"merged":%s,"baseRefName":"%s","isCrossRepository":%s,"repository":{"nameWithOwner":"%s"}}' "$1" "$2" "$3" "$4" "${5:-rodgallert/Elysium}"
}

test_111_ac3_done() {
    mkdir -p "$work/none"
    new_world
    mkdir -p "$STUB_DIR/closers"
    started_issue 36
    put_closers 36 "[$(closer 98 true main false)]"
    t 'done' 36
    check "#111-AC3 done on an issue another ticket's PR closed: exit 0, PR: #98 line added, board Done, closed, comment" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -v "^$" <<<"$1" | tail -2 | sed -n 1p)" = "PR: #98" ] && [ "'"$(board_of 36)"'" = Done ] && [ "'"$(state_of 36)"'" = closed ]' _ "$(body_of 36)"
    check "#111-AC3 ... the comment reads Done in #98." bash -c 'grep -qF "Done in #98." <<<"$1"' _ "$(comments_of 36)"
    check "#111-AC3.10 done prints which PR it found" bash -c 'grep -q "#98" <<<"$1"' _ "$out"

    new_world
    mkdir -p "$STUB_DIR/closers"
    started_issue 36
    t 'done' 36
    check "#111-AC3.1 done with no merged closing PR: exit 1 naming the issue, nothing written" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#36" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"

    local bad
    for bad in "$(closer 98 false main false)" "$(closer 98 true release/x-1.0 false)" "$(closer 98 true main true)" "$(closer 98 true main false rodgallert/other-repo)"; do
        new_world
        mkdir -p "$STUB_DIR/closers"
        started_issue 36
        put_closers 36 "[$bad]"
        t 'done' 36
        check "#111-AC3.8 a closing PR that is not merged into main of this repository does not count: $bad" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    done
    new_world
    mkdir -p "$STUB_DIR/closers"
    started_issue 36
    put_comment 36 7001 "Mentions #98 in passing."
    t 'done' 36
    check "#111-AC3.8 a PR that only mentions the issue does not count (it is not among its closing references)" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'

    new_world
    mkdir -p "$STUB_DIR/closers"
    started_issue 36
    put_closers 36 "[$(closer 98 true main false),$(closer 99 true main false)]"
    t 'done' 36
    check "#111-AC3.8 two candidate PRs: refused, naming both, nothing written" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#98" <<<"$1" && grep -qF "#99" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"

    new_world
    mkdir -p "$STUB_DIR/closers"
    started_issue 36
    put_closers 36 "[$(closer 98 true main false)]"
    fault '*item-edit*' 99 502
    t 'done' 36
    check "#111-AC3.6 the board move fails after the PR: line was added: exit 1" bash -c '[ '"$rc"' -eq 1 ] && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ]' _ "$(body_of 36)"
    rm "$STUB_DIR/faults"
    t 'done' 36
    check "#111-AC3.6 a re-run finishes the move without a second PR: line" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ] && [ "'"$(board_of 36)"'" = Done ]' _ "$(body_of 36)"
    t 'done' 36
    check "#111-AC3.3 done on an issue that is already Done is a no-op that exits 0" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes body)"' -eq 1 ]'
}

test_111_ac3_done_pr_line() {
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9 true release/x-1.0
    t 'done' 20
    check "#111-AC3.8 a PR: line pointing at a PR merged into a release branch is refused, nothing written" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "#9" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 10
    t 'done' 20
    check "#111-AC3.8 a PR: line pointing at a PR that does not close the issue is refused, nothing written" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    mkdir -p "$STUB_DIR/closers"
    put_closers 20 "[$(closer 9 true main true)]"
    t 'done' 20
    check "#111-AC3.8 a PR: line pointing at a PR from another repository is refused" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    closes 20 9
    t 'done' 20
    check "#111-AC3.8 a PR: line pointing at a merged PR into main that closes the issue is done" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = Done ] && grep -q "#9" <<<"$1"' _ "$out"
}

test_111_ac3_ready() {
    new_world
    started_issue 20
    t review 20 9
    t ready 20
    check "#111-AC3 ready posts a comment: Ready to merge: #9." bash -c '[ '"$rc"' -eq 0 ] && grep -qF "Ready to merge: #9." <<<"$1" && [ "'"$(board_of 20)"'" = "Ready to Merge" ]' _ "$(comments_of 20)"
    check "#111-AC3.3 the board Status was read through the GraphQL projectItems field" grep -q "projectItems" "$STUB_DIR/query.txt"
    t ready 20
    check "#111-AC3.7 ready twice posts one ready comment, the second run changes nothing" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "Ready to merge: #9." <<<"$1")" -eq 1 ] && [ '"$(writes board)"' -eq 2 ]' _ "$(comments_of 20)"

    local st
    for st in Backlog Ready "In progress" none; do
        new_world
        started_issue 20
        put_issue_body_append 20 "PR: #9"
        [ "$st" = none ] || set_board 20 "$st"
        t ready 20
        check "#111-AC3.3 ready on an issue whose board Status is '$st' is refused, nothing written" bash -c '[ '"$rc"' -eq 1 ] && grep -qF "In review" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"
    done

    # a project of the same title that another account owns does not count: only rodgallert's board does
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    echo "In review" >"$STUB_DIR/board-other-20"
    t ready 20
    check "#111-AC3.8 an In review Status in a same-titled project of another owner is ignored: refused" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'

    # and it does not hide the real one, even when it comes first
    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    echo "Backlog" >"$STUB_DIR/board-other-20"
    set_board 20 "In review"
    t ready 20
    check "#111-AC3.8 the owner's board is used when a same-titled project of another owner is listed first" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "Ready to Merge" ]'

    # a ready marker from a stranger does not count: the comment is still posted
    new_world
    started_issue 20
    t review 20 9
    put_comment 20 7003 $'Ready to merge: #9.\n\n<!-- ticket.sh:ready:9 -->' someone-else
    t ready 20
    check "#111-AC3.8 a stranger's ready marker comment is ignored: ready posts its own comment" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 2 ]'

    new_world
    started_issue 20
    put_issue_body_append 20 "PR: #9"
    set_board 20 "In review"
    fault '*graphql*' 99 502
    t ready 20
    check "#111-AC3.6 the Status read failing: refused naming the step, nothing written" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
}

slug_case() { # <title after the type prefix> <expected branch> [epic title]
    new_world
    spec_issue 20
    jq -c --arg t "feat(x): $1" '.title = $t' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#111-AC3 branch for '$1' is $2 (${#2} characters, at most 40 in all)" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "$1" "'"$STUB_DIR"'/branches" && [ "${#1}" -le 40 ]' _ "$2"
}

test_111_ac3_branches() {
    # the whole name counts: "feat/" is 5 characters, so the slug has 35
    slug_case "aaaaaaaaa bbbbbbbbb ccccccccc dddd" feat/aaaaaaaaa-bbbbbbbbb-ccccccccc-dddd
    slug_case "aaaaaaaaa bbbbbbbbb ccccccccc ddddd" feat/aaaaaaaaa-bbbbbbbbb-ccccccccc-ddddd
    slug_case "aaaaaaaaa bbbbbbbbb ccccccccc dddddd" feat/aaaaaaaaa-bbbbbbbbb-ccccccccc
    slug_case "abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij" feat/abcdefghij-abcdefghij-abcdefghij
    slug_case "$(printf 'x%.0s' $(seq 1 60))" "feat/$(printf 'x%.0s' $(seq 1 35))"
    slug_case "produção de relatórios mensais para a diretoria" feat/produ-o-de-relat-rios-mensais-para
    slug_case "!!! ???" feat/issue-20

    # a roadmap task: the p<n>- prefix counts too
    new_world
    put_issue 63 $'Epic: #1\n' epic open 2026-01-01T00:00:00Z "Phase 3: Accounts"
    spec_issue 21
    jq -c '.body |= sub("Epic: #62"; "Epic: #63") | .title = "feat(x): aaaaaaaaa bbbbbbbbb ccccccccc ddddddddd"' "$STUB_DIR/issue/21.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/21.json"
    t start 21
    check "#111-AC3.2 with the p3- prefix the whole name is still at most 40 characters" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "feat/p3-aaaaaaaaa-bbbbbbbbb-ccccccccc" "'"$STUB_DIR"'/branches"'

    # a collision suffix keeps the name at 40 or under: the slug is cut again to make room
    new_world
    spec_issue 20
    jq -c '.title = "feat(x): aaaaaaaaa bbbbbbbbb ccccccccc ddddd"' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    echo feat/aaaaaaaaa-bbbbbbbbb-ccccccccc-ddddd >>"$STUB_DIR/branches"
    t start 20
    check "#111-AC3.2 a -2 suffix on a 40-character name: the name is cut to fit, 40 or fewer" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "feat/aaaaaaaaa-bbbbbbbbb-ccccccccc-2" "'"$STUB_DIR"'/branches"'

    new_world
    spec_issue 20
    echo feat/a-thing >>"$STUB_DIR/branches"
    echo feat/a-thing-2 >>"$STUB_DIR/branches"
    t start 20
    check "#111-AC3.7 a third collision gets -3" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "feat/a-thing-3" "'"$STUB_DIR"'/branches"'
    t start 20
    check "#111-AC3.7 a re-run keeps the branch it chose (the Branch: line)" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "already started on feat/a-thing-3" <<<"$1" && [ '"$(writes develop)"' -eq 1 ]' _ "$out"
}

# ---- #111-AC4: body edits that survive another editor -------------------------------------------------------------------

# the body of a started issue with the PR: line left out, as an editor who read it before our write would write it back
stale_with() { # <issue> <text>: the body now, with <text> added to the Goal section
    body_of "$1" | awk -v t="$2" '{print} /^A goal\.$/ {print t}'
}

test_111_ac4() {
    new_world
    started_issue 20
    put_trailer 20 "Branch: feat/a-thing"
    stale_with 20 "Spec text from another editor." >"$work/stale"
    mkdir -p "$STUB_DIR/clobbers"
    cp "$work/stale" "$STUB_DIR/clobbers/20.1"
    t review 20 9
    check "#111-AC4.5 two writers: the PR: line and the other editor's spec text are both in the final body" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "PR: #9" <<<"$1" && grep -qx "Spec text from another editor." <<<"$1" && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ]' _ "$(body_of 20)"
    check "#111-AC4.10 one retry line naming the issue and the attempt, and no body text printed" bash -c 'grep -q "^retry: #20 attempt 2" <<<"$1" && ! grep -q "Spec text" <<<"$1"' _ "$out"
    check "#111-AC4.4 the retry waited 1 s" bash -c '[ "$(tr "\n" " " <"'"$STUB_DIR"'/sleeps")" = "1 " ]'

    new_world
    started_issue 20
    stale_with 20 "Spec text from B." >"$work/stale"
    mkdir -p "$STUB_DIR/clobbers"
    cp "$work/stale" "$STUB_DIR/clobbers/20.1"
    # C writes after our second write, from B's body
    awk '{print} /^Spec text from B\.$/ {print "Spec text from C."}' "$work/stale" >"$STUB_DIR/clobbers/20.2"
    t review 20 9
    check "#111-AC4.5 three writers: our PR: line, B's text and C's text are all kept" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "PR: #9" <<<"$1" && grep -qx "Spec text from B." <<<"$1" && grep -qx "Spec text from C." <<<"$1"' _ "$(body_of 20)"

    new_world
    started_issue 20
    mkdir -p "$STUB_DIR/clobbers"
    local k
    for k in 1 2 3 4 5; do stale_with 20 "Editor $k." >"$STUB_DIR/clobbers/20.$k"; done
    t review 20 9
    check "#111-AC4.4 five lost tries: exit 1, waits of 1, 2, 4 and 8 s, the refusal names the line" bash -c '[ '"$rc"' -eq 1 ] && [ "$(tr "\n" " " <"'"$STUB_DIR"'/sleeps")" = "1 2 4 8 " ] && grep -qF "PR: #9" <<<"$1"' _ "$err"
    check "#111-AC4.4 ... and the body is left as the other editor left it (no PR: line)" bash -c '! grep -q "^PR: " <<<"$1" && grep -qx "Editor 5\." <<<"$1"' _ "$(body_of 20)"
    check "#111-AC4.10 four retry lines, attempts 2 to 5" bash -c '[ "$(grep -c "^retry: #20 attempt " <<<"$1")" -eq 4 ] && grep -q "attempt 5" <<<"$1"' _ "$out"

    new_world
    started_issue 20
    put_trailer 20 "Branch: feat/a-thing"
    # the editor writes right after our first read in the edit (the 2nd read of the command): our pre-write read sees it
    mkdir -p "$STUB_DIR/afterget"
    stale_with 20 "A person's edit." >"$STUB_DIR/afterget/20.2"
    t review 20 9
    check "#111-AC4.3 a body changed by someone else between read and write is never overwritten: both kept" bash -c '[ '"$rc"' -eq 0 ] && grep -qx "PR: #9" <<<"$1" && grep -qx "A person.s edit\." <<<"$1"' _ "$(body_of 20)"

    new_world
    started_issue 20
    t review 20 9
    t review 20 9
    check "#111-AC4.7 a change already present is not added again: one PR: line, one body write" bash -c '[ "$(grep -c "^PR: " <<<"$1")" -eq 1 ] && [ '"$(writes body)"' -eq 1 ]' _ "$(body_of 20)"

    new_world
    started_issue 20
    local filler
    filler="$(head -c 65520 /dev/zero | tr '\0' 'x')"
    put_issue_body_append 20 "$filler"
    t review 20 9
    check "#111-AC4.2 a body one more line would push over 65,536 characters: exit 1, clear message, no write" bash -c '[ '"$rc"' -eq 1 ] && grep -q "65,536" <<<"$1" && [ '"$(writes body)"' -eq 0 ]' _ "$err"

    new_world
    started_issue 20
    fault '*-X PATCH*issues/20*' 1 502
    t review 20 9
    check "#111-AC4.6 a write that fails with a 5xx is retried by the gh wrapper, and the check still passes" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ]' _ "$(body_of 20)"
    new_world
    started_issue 20
    fault '*-X PATCH*issues/20*' 1 502 after
    t review 20 9
    check "#111-AC4.6 a write whose answer was lost after it took effect: one PR: line" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "^PR: " <<<"$1")" -eq 1 ]' _ "$(body_of 20)"
}

# ---- #111-AC5: the idea form and needs-spec --------------------------------------------------------------------------------

idea_body() { printf 'Epic: #62\n\n## Goal\nA goal.\n\n## Context\nSome context.\n\n## Open questions\n- One?\n' >"$work/idea.md"; }

test_111_ac5() {
    local tpl="$tools/../.github/ISSUE_TEMPLATE/idea.md"
    check "#111-AC5 idea.md has the sections Goal, Context and Open questions" bash -c 'grep -q "^## Goal" "$1" && grep -q "^## Context" "$1" && grep -q "^## Open questions" "$1"' _ "$tpl"
    check "#111-AC5 idea.md closes saying the spec is written and approved before the work starts" bash -c 'grep -qi "spec is written and approved before the work starts" "$1"' _ "$tpl"
    check "#111-AC5 idea.md carries the needs-spec label" grep -q "needs-spec" "$tpl"

    new_world
    idea_body
    t file --idea --title "feat(tools): an idea" --type feat --epic 62 --body-file "$work/idea.md"
    check "#111-AC5 file --idea: labels ticket, type and needs-spec, and the label is created when missing" bash -c '[ '"$rc"' -eq 0 ] && [ "$1" = "[\"ticket\",\"type: feat\",\"needs-spec\"]" ] && [ '"$(writes label)"' -eq 1 ]' _ "$(labels_of 101)"
    new_world
    idea_body
    echo needs-spec >"$STUB_DIR/labels"
    printf 'ticket\nepic\ntype: feat\nneeds-spec\n' >"$STUB_DIR/labels"
    t file --idea --title "feat(tools): an idea" --type feat --epic 62 --body-file "$work/idea.md"
    check "#111-AC5 file --idea: an existing needs-spec label is not created again" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes label)"' -eq 0 ]'

    new_world
    printf 'Epic: #62\n\n## Context\nNo goal.\n' >"$work/idea.md"
    t file --idea --title "feat(tools): an idea" --type feat --epic 62 --body-file "$work/idea.md"
    check "#111-AC5.1 --idea with a missing Goal fails before anything is filed" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(writes create)"' -eq 0 ] && [ '"$(writes label)"' -eq 0 ]'

    new_world
    spec_issue 20
    jq -c '.labels += [{name:"needs-spec"}]' "$STUB_DIR/issue/20.json" >"$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issue/20.json"
    t start 20
    check "#111-AC5.3 start on a needs-spec issue is refused even with an Approved: line, saying to write the spec first" bash -c '[ '"$rc"' -eq 1 ] && grep -qi "needs-spec" <<<"$1" && grep -qi "spec first" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"

    new_world
    put_issue 20 $'Epic: #62\n\n## Goal\nA goal.\n\n## Context\nNone.\n\n## Open questions\n- One?\n\nApproved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-5001\n'
    put_comment 20 5001 "Issue last edited 2026-01-02T00:00:00Z"
    t start 20
    check "#111-AC5.3 the label removed but the body still an idea (no criteria): start refuses, no write" bash -c '[ '"$rc"' -eq 1 ] && grep -qi "acceptance criteria" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"
}

# ---- #111-AC6: approve and the Approved: line at the end -----------------------------------------------------------------


test_111_ac6() {
    local b
    new_world
    printf -v b 'Epic: #62\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n\n## Out of scope\nNone.\n'
    put_issue 20 "$b"
    put_edits 20 "[$(jq -nc --arg d "$b" '{createdAt:"2026-02-01T10:00:00Z", diff:$d}')]"
    t approve 20
    check "#111-AC6 approve: exit 0, an Issue last edited <time> comment, the Approved: line is the body's last line" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(comments_of 20)"'" = "Issue last edited 2026-02-01T10:00:00Z" ] && tail -1 <<<"$1" | grep "^Approved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-" >/dev/null' _ "$(body_of 20)"
    check "#111-AC6 the Approved: line points at that comment (id 6000), and the comment and the edit happen in one run" bash -c 'tail -1 <<<"$1" | grep -x "Approved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-6000" >/dev/null && [ '"$(writes comment)"' -eq 1 ] && [ '"$(writes body)"' -eq 1 ]' _ "$(body_of 20)"
    t start 20
    check "#111-AC6 the spec gate accepts what approve wrote; start puts the Branch: line before the Approved: line, which stays last" bash -c '[ '"$rc"' -eq 0 ] && tail -1 <<<"$1" | grep "^Approved: " >/dev/null && grep -qx "Branch: feat/a-thing" <<<"$1" && [ "$(grep -n "^Branch: " <<<"$1" | cut -d: -f1)" -lt "$(grep -n "^Approved: " <<<"$1" | cut -d: -f1)" ]' _ "$(body_of 20)"
    t review 20 9
    check "#111-AC6 review: the PR: line follows Branch:, Approved: still last" bash -c '[ '"$rc"' -eq 0 ] && tail -1 <<<"$1" | grep "^Approved: " >/dev/null && [ "$(grep -A1 "^Branch: " <<<"$1" | tail -1)" = "PR: #9" ]' _ "$(body_of 20)"
    t ready 20
    check "#111-AC6 ready reads the PR: line above the Approved: line" bash -c '[ '"$rc"' -eq 0 ]'

    new_world
    put_issue 20 "$b"
    put_edits 20 "[$(jq -nc --arg d "$b" '{createdAt:"2026-02-01T10:00:00Z", diff:$d}')]"
    t approve 20
    local before
    before=$(all_writes)
    t approve 20
    check "#111-AC6.7 approve twice with no edit in between posts one comment and writes nothing more" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && [ '"$(all_writes)"' -eq '"$before"' ]'

    # an older Approved: line is replaced; one under Epic: is moved to the end
    new_world
    printf -v b 'Epic: #62\nApproved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-1\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n\n## Out of scope\nNone.\n'
    put_issue 20 "$b"
    put_edits 20 "[$(jq -nc --arg d "$b" '{createdAt:"2026-02-01T10:00:00Z", diff:$d}')]"
    t start 20
    check "#111-AC6.3 the gate refuses an Approved: line that is not the last, naming where it is and saying to run approve" bash -c '[ '"$rc"' -eq 1 ] && grep -q "line 2" <<<"$1" && grep -q "ticket.sh approve" <<<"$1" && [ '"$(all_writes)"' -eq 0 ]' _ "$err"
    t approve 20
    check "#111-AC6.3 approve moves it: exactly one Approved: line, last, the old link gone" bash -c '[ '"$rc"' -eq 0 ] && [ "$(grep -c "^Approved: " <<<"$1")" -eq 1 ] && tail -1 <<<"$1" | grep "^Approved: .*#issuecomment-6000$" >/dev/null && head -2 <<<"$1" | tail -1 | grep -x "" >/dev/null' _ "$(body_of 20)"

    t start 20
    check "#111-AC6.3 start accepts the body after approve moved the line (the move is a bookkeeping edit, not a spec edit)" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes develop)"' -eq 1 ]'
    check "#111-AC6.3 the history the stub kept holds approve's write as a revision" bash -c '[ "$(jq length "'"$STUB_DIR"'/edits/20.json")" -ge 2 ]'

    # the #143 case from scratch: no hand-made history, the stub records the original and each write
    new_world
    printf -v b 'Epic: #62\nApproved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-1\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n\n## Out of scope\nNone.\n'
    put_issue 20 "$b"
    t approve 20
    t start 20
    check "#111-AC6.3 an Approved: line under Epic: (#143): approve, then start works" bash -c '[ '"$rc"' -eq 0 ]'
    t review 20 9
    check "#111-AC6.3 ... and a later bookkeeping edit does not demand re-approval either" rc_is 0

    # a body with an Approved: line at the end already, older than the spec edit: approve takes a new approval
    new_world
    printf -v b 'Epic: #62\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n\n## Out of scope\nNone.\n\nApproved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-5001\n'
    put_issue 20 "$b"
    put_comment 20 5001 "Issue last edited 2026-01-02T00:00:00Z"
    put_edits 20 "[$(jq -nc --arg d "${b/A goal./A new goal.}" '{createdAt:"2026-03-01T00:00:00Z", diff:$d}'),$(jq -nc --arg d "$b" '{createdAt:"2026-01-01T00:00:00Z", diff:$d}')]"
    t approve 20
    check "#111-AC6 a spec edit newer than the approval: approve posts a new comment with the time of the last edit and replaces the line" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(writes comment)"' -eq 1 ] && grep -qx "Issue last edited 2026-03-01T00:00:00Z" <<<"'"$(comments_of 20)"'" && [ "$(grep -c "^Approved: " <<<"$1")" -eq 1 ] && tail -1 <<<"$1" | grep "issuecomment-6001$" >/dev/null' _ "$(body_of 20)"

    # after a bookkeeping-only edit nothing has to be approved again
    new_world
    printf -v b 'Epic: #62\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n\n## Out of scope\nNone.\n\nApproved: https://github.com/rodgallert/Elysium/issues/20#issuecomment-5001\n'
    put_issue 20 "$b"
    put_comment 20 5001 "Issue last edited 2026-01-02T00:00:00Z"
    put_edits 20 "[$(jq -nc --arg d "${b/Epic: #62/Epic: #62
Estimate: 3 points}" '{createdAt:"2026-03-01T00:00:00Z", diff:$d}'),$(jq -nc --arg d "$b" '{createdAt:"2026-01-01T00:00:00Z", diff:$d}')]"
    t approve 20
    check "#111-AC6.3 approve after a bookkeeping-only edit does not demand re-approval: exit 0, no new comment, no write" bash -c '[ '"$rc"' -eq 0 ] && [ '"$(all_writes)"' -eq 0 ]'

    # refusals
    new_world
    put_issue 20 $'Epic: #62\n\nJust some text.\n'
    t approve 20
    check "#111-AC6.1 an issue with no ticket template sections is refused, no write" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    new_world
    printf -v b 'Epic: #62\n\n## Goal\nA goal.\n\n## Acceptance criteria\n1. **#20-AC1:** one\n'
    put_issue 20 "$b" "ticket,type: feat,needs-spec"
    t approve 20
    check "#111-AC6.1 an issue labelled needs-spec is refused, no write" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    new_world
    put_issue 20 "$b" "ticket,type: feat" closed
    t approve 20
    check "#111-AC6.1 approve on a closed issue is refused, no write" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(all_writes)"' -eq 0 ]'
    t approve
    check "#111-AC6 approve without a number is a usage error (exit 2)" rc_is 2
}

test_111_board_title() {
    new_world
    started_issue 20
    XENV=('ELYSIUM_PROJECT=The "Elysium" board')
    t review 20 9
    check "#111-AC1.9 a board title with a quote is looked up as text, not pasted into a jq filter" bash -c '[ '"$rc"' -eq 0 ] && [ "'"$(board_of 20)"'" = "In review" ]'
}

test_111_repo_env() {
    new_world
    file_body
    XENV=(ELYSIUM_REPO=rodgallert/elysium-sandbox)
    t file --title "feat(tools): a thing" --type feat --epic 62 --body-file "$work/body.md"
    check "#111-AC1.9 ELYSIUM_REPO names the repository every call uses" bash -c '[ '"$rc"' -eq 0 ] && grep -q "repos/rodgallert/elysium-sandbox/issues" "'"$STUB_DIR"'/calls.log" && ! grep -q "repos/rodgallert/Elysium/" "'"$STUB_DIR"'/calls.log"'
    for bad in "nonsense" "a/b/c" "rodgallert/Elysium; id" "../x/y" ""; do
        new_world
        XENV=("ELYSIUM_REPO=$bad")
        t start 20
        if [ -z "$bad" ]; then continue; fi
        check "#111-AC1.9 an ELYSIUM_REPO of '$bad' is refused before any gh call (exit 1)" bash -c '[ '"$rc"' -eq 1 ] && [ '"$(calls)"' -eq 0 ]'
    done
    new_world
    t start 20
    check "#111-AC1.9 by default the repository is rodgallert/Elysium" bash -c 'grep -q "repos/rodgallert/Elysium/issues/20" "'"$STUB_DIR"'/calls.log"'
}

# ---- #111: the skill and the docs ------------------------------------------------------------------------------------------

test_111_docs() {
    local skill="$tools/../.claude/skills/ticket-flow/SKILL.md" wf="$tools/../Docs/workflow.md"
    check "#111-AC6 the skill uses tools/ticket.sh approve instead of hand edits" grep -qF "tools/ticket.sh approve" "$skill"
    check "#111-AC6 workflow.md names tools/ticket.sh approve" grep -qF "tools/ticket.sh approve" "$wf"
    check "#111-AC1 the skill documents --label" grep -qF -- "--label" "$skill"
    check "#111-AC3 the skill says ready comments Ready to merge" grep -qF "Ready to merge" "$skill"
    check "#111-AC3.8 the skill no longer says done closes a hotfix PR's issue (done runs on the PR into main)" bash -c '! grep -q "never auto-close" "$1" && grep -q "hotfix.*main\|main.*hotfix" "$1"' _ "$skill"
    check "#111-AC5 the idea paragraph asks for approval once" bash -c '! grep -q "ask for approval. Then ask for approval" "$1"' _ "$skill"
    check "#111-AC5 the skill says an idea is Backlog or stretch, never a committed sprint ticket" bash -c 'grep -qi "never a committed" "$1" && grep -q "needs-spec" "$1"' _ "$skill"
    check "#111-AC5 workflow.md (Specs and tests, Sprints) says an idea is Backlog or stretch, never committed" bash -c '[ "$(grep -ci "needs-spec" "$1")" -ge 2 ] && grep -qi "never a committed" "$1"' _ "$wf"
}

for fn in test_ac1 test_ac1_1_inputs test_ac1_2_boundaries test_ac1_6_account test_ac1_8_permissions test_ac1_9_environment \
    test_ac1_10_observability test_ac2_start test_ac2_1_inputs test_ac2_2_3_state test_ac2_5_concurrency test_ac2_6_partial \
    test_ac2_9_branch_names test_ac3_gate test_ac3_1_inputs test_ac3_2_boundaries test_ac3_4_time test_ac3_6_partial \
    test_ac3_9_query test_ac4_review test_ac4_ready test_ac4_done test_ac4_file test_ac5_retries test_ac5_4_timeout \
    test_real_history test_trusted_comments test_linked_branch test_file_guards test_rate_limit_waits \
    test_ac5_5_isolation test_ac5_6_nth_call test_ac5_9_jq test_ac6_docs test_111_ac1 test_111_ac3_done \
    test_111_ac3_done_pr_line test_111_ac3_ready test_111_ac3_branches test_111_ac4 test_111_ac5 test_111_ac6 test_111_board_title test_111_repo_env test_111_docs test_lint; do
    echo "== $fn"
    filter_run "$fn"
done

echo
echo "$pass passed, $failed failed"
filter_report "$pass" "$failed" || exit 1
[ "$failed" -eq 0 ]
