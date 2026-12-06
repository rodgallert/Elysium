#!/usr/bin/env bash
set +x # a caller's xtrace must never print the token
# Issue and board bookkeeping for a ticket (.claude/skills/ticket-flow/SKILL.md, Docs/workflow.md "Specs and tests"),
# the same result every time and safe to run again: it is the only place the approval time and the spec gate are computed.
#
# Usage: tools/ticket.sh start <n>
#        tools/ticket.sh review <n> <pr>
#        tools/ticket.sh ready <n>
#        tools/ticket.sh done <n>
#        tools/ticket.sh approve <n>
#        tools/ticket.sh file --title <title> --type <type> --epic <n> [--milestone <name>] [--label <name>]... [--idea]
#                             --body-file <file> [--issue <n>]
# Exit codes: 0 done or already done, 1 failure (the last line says which step), 2 usage.
# Needs gh (see tools/gh-lib.sh for the minimum version) logged in as the repo owner, and jq. It uses only the owner's
# token (never the active account's, never gh auth switch) and tools/board.sh for board moves.
#
# Every step prints one line; a command ends with "ok". A run that stops half way is finished by running it again:
# each step looks at what already exists first (the Branch: and PR: lines, the branch, comments carrying a hidden
# marker) and the comment, always the last step, is what marks a command as complete.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools/gh-lib.sh
. "$here/gh-lib.sh"

repo="$GH_LIB_REPO"
project_title="${ELYSIUM_PROJECT:-Elysium}"
types="feat fix docs refactor test chore ci perf build"
# The query that reads an issue's body edit history (the only place GitHub keeps it); tests compare it with a fixture
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
edits_query='query($owner:String!,$name:String!,$number:Int!,$cursor:String){repository(owner:$owner,name:$name){issue(number:$number){userContentEdits(first:100,after:$cursor){pageInfo{hasNextPage endCursor}nodes{createdAt diff}}}}}'

usage() {
    echo "Usage: ticket.sh start <n> | review <n> <pr> | ready <n> | done <n> | approve <n> | file --title <t> --type <type> --epic <n> [--milestone <m>] [--label <name>]... [--idea] --body-file <file> [--issue <n>]" >&2
    exit 2
}
say() { printf '%s\n' "$*"; }

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# ---- the body's trailer lines ------------------------------------------------------------------------------------------

# trailer <branch|pr|approved|epic>: the value on the line, reading the body on stdin. Branch: and PR: count only at the end
# of the body (Branch: last, or followed by PR:) and never inside a code fence; Approved: may be anywhere outside a fence.
trailer() {
    awk -v key="$1" '
        { sub(/\r$/, ""); line[NR] = $0
          if ($0 ~ /^(```|~~~)/) fence = !fence
          infence[NR] = fence }
        END {
            last = NR
            while (last >= 1 && line[last] ~ /^[ \t]*$/) last--
            if (key == "epic") { if (NR >= 1 && line[1] ~ /^Epic: /) { v = line[1]; sub(/^Epic: /, "", v); print v }; exit }
            if (key == "approved") {
                for (i = 1; i <= NR; i++) if (!infence[i] && line[i] ~ /^Approved: /) { v = line[i]; sub(/^Approved: /, "", v); r = v }
                if (r != "") print r
                exit
            }
            if (last >= 1 && !infence[last] && line[last] ~ /^Approved: /) {
                last--
                while (last >= 1 && line[last] ~ /^[ \t]*$/) last--
            }
            if (last >= 1 && !infence[last] && line[last] ~ /^PR: /) {
                if (key == "pr") { v = line[last]; sub(/^PR: /, "", v); print v; exit }
                last--
                while (last >= 1 && line[last] ~ /^[ \t]*$/) last--
            }
            if (key == "branch" && last >= 1 && !infence[last] && line[last] ~ /^Branch: /) { v = line[last]; sub(/^Branch: /, "", v); print v }
        }'
}

# approved_pos: "<line of the last Approved: line outside a fence> <line of the last non-blank line>", reading the body on stdin
approved_pos() {
    awk '{ sub(/\r$/, ""); if ($0 ~ /^(```|~~~)/) fence = !fence
           if (!fence && $0 ~ /^Approved: /) at = NR
           if ($0 !~ /^[ \t]*$/) last = NR }
         END { if (at) print at, last }'
}

# with_line <body> <line>: the body with the line added at the end (sets NEWBODY); a PR: line follows the Branch: line
# directly, and an Approved: line at the end stays the last line
with_line() {
    local body="$1" appr="" last
    body="${body%"${body##*[![:space:]]}"}"
    last="$(tail -1 <<<"$body")"
    if [[ "$last" == "Approved: "* ]]; then
        appr="$last"
        body="${body%"$last"}"
        body="${body%"${body##*[![:space:]]}"}"
    fi
    if [[ "$2" == PR:* ]] && [[ "$(tail -1 <<<"$body")" == Branch:* ]]; then
        NEWBODY="$(printf '%s\n%s\n.' "$body" "$2")"
    else
        NEWBODY="$(printf '%s\n\n%s\n.' "$body" "$2")"
    fi
    NEWBODY="${NEWBODY%.}"
    if [ -n "$appr" ]; then NEWBODY="${NEWBODY}"$'\n'"$appr"$'\n'; fi
}

# valid_branch <name>: <type>/<slug> or <type>/p<n>-<slug> style names only: no leading dash, space, "..", extra slashes
valid_branch() {
    [[ "$1" =~ ^[a-z]+/[a-z0-9][a-z0-9._-]*$ ]] && [[ "$1" != *..* ]] && [[ "$1" != */refs/* ]] && [[ "$1" != *.lock ]]
}

# ---- reads and writes (REST: GraphQL's quota is shared and these need none) -----------------------------------------

read_issue() { # <n>: ISSUE (json), BODY, STATE
    must "read issue #$1" gh api "repos/$repo/issues/$1"
    ISSUE="$GH_OUT"
    jq -e 'has("pull_request") | not' <<<"$ISSUE" >/dev/null || die "#$1 is a pull request, not an issue"
    BODY="$(jq -j '.body // ""' <<<"$ISSUE")"
    STATE="$(jq -r .state <<<"$ISSUE")"
}
read_comments() { # <n>: COMMENTS (json array)
    must "read comments of #$1" gh api "repos/$repo/issues/$1/comments?per_page=100" --paginate
    # only the owner's comments count: anyone can comment on this public repository
    COMMENTS="$(jq -s --arg o "$GH_LIB_OWNER" 'add // [] | map(select(.user.login == $o))' <<<"$GH_OUT")"
}
# has_marker <marker>: a trusted comment with the marker as a whole line (not inside other text)
has_marker() { jq -e --arg m "$1" 'any(.[]; (.body // "") | gsub("\r"; "") | split("\n") | any(. == $m))' <<<"$COMMENTS" >/dev/null; }

PATCH_NOTE=""
patch_issue() { # <n> <step> <request file>
    must "$2$PATCH_NOTE" gh api -X PATCH "repos/$repo/issues/$1" --input "$3"
}
write_body() { # <n> <exact new body>
    printf '%s' "$2" >"$tmp/body.new"
    jq -n --rawfile b "$tmp/body.new" '{body: $b}' >"$tmp/patch.json"
    patch_issue "$1" "edit the body of #$1" "$tmp/patch.json"
}

# edit_body <n> <xform> <check> (#111-AC4): a body edit that survives another editor. GitHub has no conditional write, so a lost
# update is only seen afterwards. Each try (at most five, waiting 1, 2, 4 and 8 s between them):
#   1. read the current body; 2. <xform> turns it into NEWBODY with its own line-level change, never a stale copy (it returns 1
#   when the change is already there: nothing is written); 3. read the body once more, just before writing, and start over if it
#   changed meanwhile; write NEWBODY; 4. read it back: <check> must find the change. That is all step 4 can
#   guarantee: a later writer that kept our line but dropped someone else's is that someone's to notice, and a lost update of ours
#   shows as a missing change and is redone from step 1 on the body as it now is. EB_LINE names the line the change is about.
#   Leaves the last read in BODY.
EB_LINE=""
EB_MAX=65536
edit_body() {
    local n="$1" xform="$2" check="$3" try=1 base len
    local -a waits=(1 2 4 8)
    while :; do
        read_issue "$n"
        base="$BODY"
        "$xform" || return 0
        len="$(printf '%s' "$NEWBODY" | jq -Rsr 'length')"
        [ "$len" -le "$EB_MAX" ] || die "the body of #$n would be $len characters with the line '$EB_LINE': GitHub's limit is 65,536"
        read_issue "$n"
        if [ "$BODY" = "$base" ]; then
            write_body "$n" "$NEWBODY"
            read_issue "$n"
            if "$check"; then return 0; fi
        fi
        [ "$try" -lt 5 ] || die "cannot keep the line '$EB_LINE' in the body of #$n after 5 tries: another editor keeps overwriting it; the body is left as they wrote it"
        "$TICKET_SLEEP" "${waits[$((try - 1))]}"
        try=$((try + 1))
        say "retry: #$n attempt $try"
    done
}
# the changes and their checks
x_add_line() { # EB_LINE is Branch: ... or PR: ...: adds it unless the body has one
    local key=branch have
    if [[ "$EB_LINE" == PR:* ]]; then key="pr"; fi
    have="$(trailer "$key" <<<"$BODY")"
    if [ -n "$have" ]; then
        [ "$key" = branch ] || [ "$(pr_number_of "$have")" = "$(pr_number_of "${EB_LINE#PR: }")" ] || die "the body already has the line 'PR: $have': refusing to add $EB_LINE"
        return 1
    fi
    with_line "$BODY" "$EB_LINE"
}
c_line() { tr -d '\r' <<<"$BODY" | grep -xF -- "$EB_LINE" >/dev/null; }
x_approve() { # EB_LINE is the Approved: line: every other Approved: line goes, this one is the last line
    local rest
    rest="$(printf '%s' "$BODY" | awk '{ line = $0; sub(/\r$/, "", line); if (line ~ /^(```|~~~)/) fence = !fence
        if (!fence && line ~ /^Approved: /) next; print }')"
    rest="${rest%"${rest##*[![:space:]]}"}"
    NEWBODY="$(printf '%s\n\n%s\n.' "$rest" "$EB_LINE")"
    NEWBODY="${NEWBODY%.}"
    [ "${NEWBODY%$'\n'}" != "$BODY" ]
}
c_approve() { [ "$(grep -v '^[[:space:]]*$' <<<"$BODY" | tr -d '\r' | tail -1)" = "$EB_LINE" ]; }
EB_N=""
x_placeholders() { # #<issue>-AC becomes #<EB_N>-AC
    NEWBODY="${BODY//'#<issue>-AC'/#$EB_N-AC}"
    [ "$NEWBODY" != "$BODY" ] || return 1
    NEWBODY="$NEWBODY"$'\n'
}
c_placeholders() { [[ "$BODY" != *'#<issue>-AC'* ]]; }

# post_once <n> <marker> <text>: one comment carrying a hidden marker line; a retry first looks for the marker, so a post
# whose answer was lost is never repeated
MARK_N=""
MARK=""
marker_posted() {
    local out
    out=$(timeout -k 2 "$TICKET_TIMEOUT" gh api "repos/$repo/issues/$MARK_N/comments?per_page=100" --paginate 2>/dev/null </dev/null) || return 1
    jq -s -e --arg m "$MARK" --arg o "$GH_LIB_OWNER" 'add // [] | map(select(.user.login == $o))
        | any(.[]; (.body // "") | gsub("\r"; "") | split("\n") | any(. == $m))' <<<"$out" >/dev/null
}
post_once() {
    # Every caller has looked for its marker already; this check, under the same per-issue lock, is the backstop that
    # keeps two runs from both posting (#70-AC4.5)
    if has_marker "$2"; then
        say "comment: already"
        return 0
    fi
    MARK_N="$1"
    MARK="$2"
    printf '%s\n\n%s\n' "$3" "$2" >"$tmp/comment.txt"
    jq -n --rawfile b "$tmp/comment.txt" '{body: $b}' >"$tmp/comment.json"
    GH_VERIFY=marker_posted gh_call "post the comment on #$1" gh api -X POST "repos/$repo/issues/$1/comments" --input "$tmp/comment.json" || die "$GH_MSG"
    say "comment: posted"
}

board() { # <n> <column>
    must "board move of #$1" "$here/board.sh" "$1" "$2"
    say "board: $2"
}

# ---- time and the spec gate -----------------------------------------------------------------------------------------------

# norm_time <time>: UTC ISO-8601 with a Z suffix, or nothing when it isn't a time
norm_time() {
    local t="$1"
    if [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
        date -u -d "$t" +%Y-%m-%dT%H:%M:%SZ >/dev/null 2>&1 && printf '%s' "$t"
    elif [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:[0-9]{2}|\.[0-9]+Z)$ ]]; then
        date -u -d "$t" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null
    fi
}

# read_edits <n>: EDITS, every userContentEdits node of the issue, newest first, following the pages to the end
read_edits() {
    local cursor="" pages=0 page
    printf '%s' "$edits_query" >"$tmp/edits.graphql"
    EDITS='[]'
    while :; do
        local -a args=(gh api graphql -F "query=@$tmp/edits.graphql" -f owner="${repo%/*}" -f name="${repo#*/}" -F "number=$1")
        [ -z "$cursor" ] || args+=(-f "cursor=$cursor")
        if ! gh_call "read the edit history of #$1" "${args[@]}"; then
            die "edit history unreadable ($GH_MSG)"
        fi
        page="$GH_OUT"
        jq -e '.data.repository.issue.userContentEdits.nodes | type == "array"' <<<"$page" >/dev/null 2>&1 || die "edit history unreadable (unexpected answer)"
        EDITS="$(jq -c --argjson p "$page" '. + $p.data.repository.issue.userContentEdits.nodes' <<<"$EDITS")"
        pages=$((pages + 1))
        [ "$(jq -r '.data.repository.issue.userContentEdits.pageInfo.hasNextPage' <<<"$page")" = true ] || break
        cursor="$(jq -r '.data.repository.issue.userContentEdits.pageInfo.endCursor // empty' <<<"$page")"
        if ! { [ -n "$cursor" ] && [ "$pages" -lt 50 ]; }; then die "edit history unreadable (pages did not end)"; fi
    done
}

# spec_gate <n>: refuses unless the body's Approved: line points at this issue's "Issue last edited <time>" comment, and
# no spec edit is newer than <time>. Needs ISSUE, BODY and COMMENTS. The time of the last spec edit comes only from the
# edit history (never updatedAt, not even when the history can't be read).
spec_gate() {
    local n="$1" approved cid comment text at last t posted
    approved="$(trailer approved <<<"$BODY")"
    [ -n "$approved" ] || die "no Approved: line: the spec needs the PO's approval (Docs/workflow.md, Specs and tests)"
    local pos
    pos="$(approved_pos <<<"$BODY")"
    [ "${pos% *}" = "${pos#* }" ] || die "the Approved: line is on line ${pos% *} of the body, not the last line (line ${pos#* }): run tools/ticket.sh approve $n"
    [[ "$approved" =~ ^https://github\.com/"$repo"/issues/([1-9][0-9]{0,6})#issuecomment-([0-9]+)$ ]] ||
        die "the Approved: line is not a link to a comment of this repository"
    [ "${BASH_REMATCH[1]}" = "$n" ] || die "the Approved: line points at another issue's comment (#${BASH_REMATCH[1]})"
    cid="${BASH_REMATCH[2]}"
    comment="$(jq -c --arg id "$cid" --arg u "https://api.github.com/repos/$repo/issues/$n" \
        '[.[] | select((.id | tostring) == $id and .issue_url == $u)] | first // empty' <<<"$COMMENTS")"
    [ -n "$comment" ] || die "the Approved: comment is not a comment of #$n by $GH_LIB_OWNER"
    text="$(jq -r .body <<<"$comment" | tr -d '\r')"
    [[ "$text" =~ ^Issue\ last\ edited\ ([^[:space:]]+)$ ]] || die "the Approved: comment does not read 'Issue last edited <time>'"
    at="$(norm_time "${BASH_REMATCH[1]}")"
    [ -n "$at" ] || die "the approval time '${BASH_REMATCH[1]}' is not an ISO-8601 time"
    posted="$(norm_time "$(jq -r .created_at <<<"$comment")")"
    [ -n "$posted" ] || die "the approval comment's own time is unreadable"
    # an approval can't cover edits made after the comment was posted
    [[ ! "$at" > "$posted" ]] || die "the approval time $at is later than the comment's own time $posted"

    read_edits "$n"
    last="$(norm_time "$(jq -r .created_at <<<"$ISSUE")")"
    [ -n "$last" ] || die "the issue's creation time is unreadable"
    local spec_edits
    jq -e 'all(.[]; (.diff | type) == "string")' <<<"$EDITS" >/dev/null || die "edit history unreadable (a revision has no text)"
    # Each node's diff is the whole body of that revision, newest first, the last node being the original text. A revision
    # is a spec edit when its text differs from the next older one's after taking away the bookkeeping lines: Epic: and
    # Estimate: at the top, Approved:, Branch: and PR: at the end (so a PR: line inside a spec section is not exempt); an Approved: line anywhere is bookkeeping too, so moving it with approve is no spec edit.
    spec_edits="$(jq -r 'def blank: test("^[[:space:]]*$");
        def spec: gsub("\r"; "") | split("\n")
            | map(select(test("^Approved: ") | not))
            | until(length == 0 or ((.[0] | (test("^(Epic|Estimate): ") or blank)) | not); .[1:])
            | until(length == 0 or ((.[-1] | (test("^(Approved|Branch|PR): ") or blank)) | not); .[:-1]);
        . as $n | [range(0; length - 1) | select(($n[.].diff | spec) != ($n[. + 1].diff | spec)) | $n[.].createdAt] | .[]' <<<"$EDITS")"
    if [ -n "$spec_edits" ]; then
        last=""
        while IFS= read -r t; do
            t="$(norm_time "$t")"
            [ -n "$t" ] || die "edit history unreadable (an edit has an unreadable time)"
            if [ -z "$last" ] || [[ "$t" > "$last" ]]; then last="$t"; fi
        done <<<"$spec_edits"
    fi
    if [[ "$at" < "$last" ]]; then
        die "approval older than edit at $last: the spec needs approval again"
    fi
}

# ---- commands ------------------------------------------------------------------------------------------------------------

slug_of() { # <title>: lower-case [a-z0-9-] only, without the Conventional Commits prefix
    local s="$1"
    [[ "$s" =~ ^[a-z]+(\([^\)]*\))?\!?:\ (.*)$ ]] && s="${BASH_REMATCH[2]}"
    LC_ALL=C tr '[:upper:]' '[:lower:]' <<<"$s" | LC_ALL=C tr -c 'a-z0-9' '-' | LC_ALL=C tr -s '-' | sed -E 's/^-+//; s/-+$//'
}

# cut_slug <slug> <max>: at most <max> characters, whole words (a single longer word is cut at <max>); the slug is ASCII, so no
# character is split
cut_slug() {
    local slug="$1" max="$2" out="" w
    if [ "${#slug}" -le "$max" ]; then printf '%s' "$slug"; return; fi
    local -a words
    IFS=- read -ra words <<<"$slug"
    for w in "${words[@]}"; do
        if [ -z "$out" ]; then
            out="${w:0:max}"
        elif [ $((${#out} + 1 + ${#w})) -le "$max" ]; then
            out="$out-$w"
        else
            break
        fi
    done
    printf '%s' "$out"
}

# branch_name <type> <prefix> <slug> <suffix>: <prefix><slug><suffix> of at most 40 characters in all (the slug is cut to fit); an
# empty slug, or no room for one, gives <type>/issue-<n>
branch_name() {
    local max=$((40 - ${#2} - ${#4})) cut=""
    if [ -n "$3" ] && [ "$max" -ge 1 ]; then cut="$(cut_slug "$3" "$max")"; fi
    if [ -z "$cut" ]; then printf '%s/issue-%s%s' "$1" "$n" "$4"; else printf '%s%s%s' "$2" "$cut" "$4"; fi
}

branch_exists() { # <name>: uses gh_call's kinds, 404 meaning "no"
    gh_call "look up branch $1" gh api "repos/$repo/git/ref/heads/$1" && return 0
    [ "$GH_KIND" = notfound ] && return 1
    die "$GH_MSG"
}
BR=""
branch_verify() { gh api "repos/$repo/git/ref/heads/$BR" >/dev/null 2>&1 </dev/null; }

cmd_start() {
    local n="$1" branch type epic phase slug title
    lock_issue "$n"
    read_issue "$n"
    read_comments "$n"
    if [ "$STATE" != open ]; then
        say "already: #$n is $STATE"
        return 0
    fi
    branch="$(trailer branch <<<"$BODY")"
    if [ -n "$branch" ]; then
        valid_branch "$branch" || die "the Branch: line of #$n is not a valid branch name"
        if jq -e --arg t "Started on branch $branch." 'any(.[]; (.body // "") | startswith($t))' <<<"$COMMENTS" >/dev/null; then
            say "already started on $branch"
            return 0
        fi
    fi
    jq -e 'any(.labels[]; .name == "needs-spec")' <<<"$ISSUE" >/dev/null &&
        die "#$n is labelled needs-spec: write the spec first (rewrite the body into the ticket template, get it approved, then remove the label)"
    spec_gate "$n"
    if ! { grep -q '^## Acceptance criteria' <<<"$BODY" && grep -qE "#$n-AC[0-9]" <<<"$BODY"; }; then
        die "#$n has no acceptance criteria (a '## Acceptance criteria' section with #$n-AC<n> ids): the spec is not written yet"
    fi
    local fresh="" prefix="" fullslug=""
    if [ -z "$branch" ]; then
        fresh=1
        type="$(jq -r '[.labels[].name | select(startswith("type: ")) | ltrimstr("type: ")] | first // empty' <<<"$ISSUE")"
        [ -n "$type" ] || die "#$n has no 'type: <type>' label"
        [[ " $types hotfix " == *" $type "* ]] || die "#$n has an unknown type label 'type: $type'"
        title="$(jq -r .title <<<"$ISSUE")"
        fullslug="$(slug_of "$title")"
        epic="$(trailer epic <<<"$BODY")"
        phase=""
        if [[ "$epic" =~ ^#([1-9][0-9]{0,6})$ ]]; then
            if gh_call "read epic ${BASH_REMATCH[0]}" gh api "repos/$repo/issues/${BASH_REMATCH[1]}"; then
                [[ "$(jq -r .title <<<"$GH_OUT")" =~ ^Phase\ ([0-9]+) ]] && phase="${BASH_REMATCH[1]}"
            elif [ "$GH_KIND" != notfound ]; then
                die "$GH_MSG"
            fi
        fi
        if [ -n "$phase" ]; then prefix="$type/p$phase-"; else prefix="$type/"; fi
        branch="$(branch_name "$type" "$prefix" "$fullslug" "")"
        valid_branch "$branch" || die "the branch name $branch is not valid"
    fi
    local base="$branch" k=1 linked=""
    while :; do
        BR="$branch"
        if branch_exists "$branch"; then
            # not made by this run: it must be the one linked to this issue, not a namesake of another ticket
            if [ -z "$linked" ]; then
                must "list the branches linked to #$n" gh issue develop --list "$n" -R "$repo"
                linked="$(cut -f1 <<<"$GH_OUT")"
            fi
            if grep -qxF "$branch" <<<"$linked"; then
                say "branch: $branch (exists)"
                break
            fi
            [ -n "$fresh" ] || die "branch $branch exists but is not linked to #$n"
            # a namesake of another ticket: the next free name (#111-AC3.7)
            k=$((k + 1))
            [ "$k" -le 9 ] || die "the branch names $base to $base-9 (in the same form) are all taken"
            branch="$(branch_name "$type" "$prefix" "$fullslug" "-$k")"
            continue
        fi
        GH_VERIFY=branch_verify gh_call "create branch $branch" gh issue develop "$n" -R "$repo" --base main --name "$branch" || die "$GH_MSG"
        say "branch: $branch"
        break
    done
    if [ -z "$(trailer branch <<<"$BODY")" ]; then
        EB_LINE="Branch: $branch"
        edit_body "$n" x_add_line c_line
        say "body: Branch line added"
    fi
    board "$n" "In progress"
    if jq -e 'any(.assignees[]; .login == "'"$GH_LIB_OWNER"'")' <<<"$ISSUE" >/dev/null; then
        say "assign: already"
    else
        jq -n --arg a "$GH_LIB_OWNER" '{assignees: [$a]}' >"$tmp/assign.json"
        must "assign #$n" gh api -X POST "repos/$repo/issues/$n/assignees" --input "$tmp/assign.json"
        say "assign: $GH_LIB_OWNER"
    fi
    post_once "$n" "<!-- ticket.sh:started -->" "Started on branch $branch."
    say ok
}

pr_number_of() { # <PR line value>: the number after the #
    [[ "$1" =~ ^\#([1-9][0-9]{0,6})($|[[:space:]]) ]] && printf '%s' "${BASH_REMATCH[1]}"
}

cmd_review() {
    local n="$1" pr="$2" line have
    lock_issue "$n"
    read_issue "$n"
    [ "$STATE" = open ] || die "#$n is $STATE: review needs an open issue"
    read_comments "$n"
    line="$(trailer pr <<<"$BODY")"
    if [ -n "$line" ]; then
        have="$(pr_number_of "$line")"
        [ "$have" = "$pr" ] || die "#$n already has the line 'PR: $line': refusing to add PR #$pr"
        if has_marker "<!-- ticket.sh:review:$pr -->"; then
            say "already in review: #$pr"
            return 0
        fi
        say "pr: PR: #$pr already there"
    else
        EB_LINE="PR: #$pr"
        edit_body "$n" x_add_line c_line
        say "pr: PR: #$pr added"
    fi
    board "$n" "In review"
    post_once "$n" "<!-- ticket.sh:review:$pr -->" "In review: #$pr."
    say ok
}

# board_status <n>: BOARD_STATUS, the Status of the issue on the Elysium board, read through the API ("" when it is not on it)
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
status_query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){issue(number:$number){projectItems(first:20){nodes{project{title owner{... on User{login} ... on Organization{login}}} fieldValueByName(name:"Status"){... on ProjectV2ItemFieldSingleSelectValue{name}}}}}}}'
BOARD_STATUS=""
board_status() {
    printf '%s' "$status_query" >"$tmp/status.graphql"
    must "read the board status of #$1" gh api graphql -F "query=@$tmp/status.graphql" -f owner="${repo%/*}" -f name="${repo#*/}" -F "number=$1"
    jq -e '.data.repository.issue.projectItems.nodes | type == "array"' <<<"$GH_OUT" >/dev/null 2>&1 || die "the board status of #$1 is unreadable (unexpected answer)"
    BOARD_STATUS="$(jq -r --arg t "$project_title" --arg o "${repo%/*}" '[.data.repository.issue.projectItems.nodes[] | select(.project.title == $t and .project.owner.login == $o) | .fieldValueByName.name // empty] | first // empty' <<<"$GH_OUT")"
}

cmd_ready() {
    local n="$1" pr
    lock_issue "$n"
    read_issue "$n"
    [ "$STATE" = open ] || die "#$n is $STATE: ready needs an open issue"
    pr="$(pr_number_of "$(trailer pr <<<"$BODY")")"
    [ -n "$pr" ] || die "#$n has no PR: line: run review first"
    board_status "$n"
    case "$BOARD_STATUS" in
        "In review") board "$n" "Ready to Merge" ;;
        "Ready to Merge") say "board: already Ready to Merge" ;; # an earlier run stopped before the comment
        *) die "#$n is not In review (its board Status is '${BOARD_STATUS:-none}'): run review first" ;;
    esac
    read_comments "$n"
    post_once "$n" "<!-- ticket.sh:ready:$pr -->" "Ready to merge: #$pr."
    say ok
}

# the pull requests whose closing references name the issue (the only place GitHub keeps that link)
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
closers_query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){issue(number:$number){closedByPullRequestsReferences(first:50,includeClosedPrs:true){nodes{number merged baseRefName isCrossRepository repository{nameWithOwner}}}}}}'
FOUND_PRS=""
find_closing_prs() { # <n>: FOUND_PRS, the numbers (#n form, space separated) of the merged PRs into main of this repository that close the issue
    printf '%s' "$closers_query" >"$tmp/closers.graphql"
    must "read the pull requests closing #$1" gh api graphql -F "query=@$tmp/closers.graphql" -f owner="${repo%/*}" -f name="${repo#*/}" -F "number=$1"
    jq -e '.data.repository.issue.closedByPullRequestsReferences.nodes | type == "array"' <<<"$GH_OUT" >/dev/null 2>&1 || die "the pull requests closing #$1 are unreadable (unexpected answer)"
    FOUND_PRS="$(jq -r --arg r "$repo" '[.data.repository.issue.closedByPullRequestsReferences.nodes[]
        | select(.merged == true and .baseRefName == "main" and .isCrossRepository == false and .repository.nameWithOwner == $r) | .number] | unique | map("#" + tostring) | join(" ")' <<<"$GH_OUT")"
}

cmd_done() {
    local n="$1" line pr
    lock_issue "$n"
    read_issue "$n"
    read_comments "$n"
    line="$(trailer pr <<<"$BODY")"
    pr="$(pr_number_of "$line")"
    if has_marker "<!-- ticket.sh:done -->"; then
        say "already done: #$n"
        return 0
    fi
    find_closing_prs "$n"
    if [ -z "$pr" ]; then
        # no PR: line: the issue may have been closed by another ticket's PR (#111-AC3)
        case "$(wc -w <<<"$FOUND_PRS")" in
            0) die "#$n has no PR: line and no merged pull request into main closes it: nothing to mark as done" ;;
            1) ;;
            *) die "#$n has no PR: line and more than one merged pull request closes it ($FOUND_PRS): add the right PR: line by hand" ;;
        esac
        pr="${FOUND_PRS#\#}"
        say "pr: found #$pr (merged into main, closes #$n)"
        EB_LINE="PR: #$pr"
        edit_body "$n" x_add_line c_line
        say "pr: PR: #$pr added"
    else
        # the PR: line is held to the same rules: merged into main of this repository, with a closing reference naming the issue
        [[ " $FOUND_PRS " == *" #$pr "* ]] || die "PR #$pr (the PR: line of #$n) is not a merged pull request into main of this repository whose closing reference names #$n: done needs one${FOUND_PRS:+ (found: $FOUND_PRS)}"
        say "pr: PR #$pr is merged into main and closes #$n"
    fi
    board "$n" "Done"
    if [ "$STATE" = open ]; then
        jq -n '{state: "closed", state_reason: "completed"}' >"$tmp/close.json"
        patch_issue "$n" "close #$n" "$tmp/close.json"
        say "close: closed"
    else
        say "close: already closed"
    fi
    post_once "$n" "<!-- ticket.sh:done -->" "Done in #$pr."
    say ok
}

cmd_approve() {
    local n="$1" at cid text comment
    lock_issue "$n"
    read_issue "$n"
    [ "$STATE" = open ] || die "#$n is $STATE: approve needs an open issue"
    ! jq -e 'any(.labels[]; .name == "needs-spec")' <<<"$ISSUE" >/dev/null || die "#$n is labelled needs-spec: write the spec first"
    if ! { grep -q '^## Goal' <<<"$BODY" && grep -q '^## Acceptance criteria' <<<"$BODY"; }; then
        die "#$n has none of the ticket template's sections (## Goal, ## Acceptance criteria): there is no spec to approve"
    fi
    read_comments "$n"
    # an approval that already holds (bookkeeping-only edits since it do not count) is left alone
    if (spec_gate "$n") >/dev/null 2>&1; then
        say "approve: already approved"
        say ok
        return 0
    fi
    read_edits "$n"
    at="$(norm_time "$(jq -r '[.[].createdAt] | max // empty' <<<"$EDITS")")"
    [ -n "$at" ] || at="$(norm_time "$(jq -r .created_at <<<"$ISSUE")")"
    [ -n "$at" ] || die "the time of the last edit of #$n is unreadable"
    text="Issue last edited $at"
    comment="$(jq -r --arg t "$text" --arg u "https://api.github.com/repos/$repo/issues/$n" \
        '[.[] | select((.body // "" | gsub("\r"; "")) == $t and .issue_url == $u)] | first | .id // empty' <<<"$COMMENTS")"
    if [ -n "$comment" ]; then
        cid="$comment"
        say "comment: already ($cid)"
    else
        printf '%s\n' "$text" >"$tmp/comment.txt"
        jq -n --rawfile b "$tmp/comment.txt" '{body: ($b | rtrimstr("\n"))}' >"$tmp/comment.json"
        must "post the approval comment on #$n" gh api -X POST "repos/$repo/issues/$n/comments" --input "$tmp/comment.json"
        cid="$(jq -r .id <<<"$GH_OUT")"
        [[ "$cid" =~ ^[0-9]+$ ]] || die "the approval comment's id is unreadable"
        say "comment: posted ($cid)"
    fi
    EB_LINE="Approved: https://github.com/$repo/issues/$n#issuecomment-$cid"
    edit_body "$n" x_approve c_approve
    say "approved: $text"
    say ok
}

cmd_file() {
    local title="" type="" epic="" milestone="" bodyfile="" resume="" idea="" want
    local -a wanted=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --idea)
                idea=1
                shift
                ;;
            --title | --type | --epic | --milestone | --body-file | --issue | --label)
                [ $# -ge 2 ] || usage
                case "$1" in
                    --title) title="$2" ;; --type) type="$2" ;; --epic) epic="$2" ;;
                    --milestone) milestone="$2" ;; --body-file) bodyfile="$2" ;; --issue) resume="$2" ;;
                    --label) wanted+=("$2") ;;
                esac
                shift 2
                ;;
            *) usage ;;
        esac
    done
    if ! { [ -n "$title" ] && [ -n "$type" ] && [ -n "$bodyfile" ]; }; then usage; fi
    valid_number "$epic" || usage
    [ -z "$resume" ] || valid_number "$resume" || usage
    case "$title" in *$'\n'*) echo "ticket.sh: the title must be one line" >&2; exit 2 ;; esac
    [[ " $types " == *" $type "* ]] || die "unknown type '$type' (one of: $types)"
    if ! { [ -f "$bodyfile" ] && [ -r "$bodyfile" ]; }; then die "cannot read the body file $bodyfile"; fi
    local first
    first="$(head -1 "$bodyfile" | tr -d '\r')"
    [ "$first" = "Epic: #$epic" ] || die "the first line of the body must be 'Epic: #$epic'"
    if [ -n "$idea" ] && ! grep -q '^## Goal' "$bodyfile"; then die "an idea needs a '## Goal' section: nothing was filed"; fi
    gh_init

    # everything is checked before anything is filed (#111-AC1.1): the epic, and each label against the repository's labels
    must "read epic #$epic" gh api "repos/$repo/issues/$epic"
    jq -e 'has("pull_request") | not' <<<"$GH_OUT" >/dev/null || die "#$epic is a pull request, not an epic"
    jq -e 'any(.labels[]; .name == "epic")' <<<"$GH_OUT" >/dev/null || die "#$epic is not labelled epic: the Epic: line must name an epic of this repository"
    [ "$(jq -r .state <<<"$GH_OUT")" = open ] || die "epic #$epic is closed: file the ticket under an open epic"
    local idea_label="" create_idea_label=""
    local -a labels=("ticket" "type: $type") extras=()
    if [ ${#wanted[@]} -gt 0 ] || [ -n "$idea" ]; then
        must "list labels" gh api "repos/$repo/labels?per_page=100" --paginate
        local all_labels
        all_labels="$(jq -s 'add // [] | map(.name)' <<<"$GH_OUT")"
        for want in "${wanted[@]}"; do
            local canon
            canon="$(jq -r --arg w "$want" 'map(select(ascii_downcase == ($w | ascii_downcase))) | first // empty' <<<"$all_labels")"
            [ -n "$canon" ] || die "the label '$want' does not exist in $repo: nothing was filed (labels are never created by file)"
            case " ${labels[*]@Q} " in *" '$canon' "*) ;; *) labels+=("$canon"); extras+=("$canon") ;; esac
        done
        if [ -n "$idea" ]; then
            idea_label="$(jq -r 'map(select(ascii_downcase == "needs-spec")) | first // empty' <<<"$all_labels")"
            if [ -z "$idea_label" ]; then idea_label="needs-spec"; create_idea_label=1; fi
            case " ${labels[*]@Q} " in *" '$idea_label' "*) ;; *) labels+=("$idea_label"); extras+=("$idea_label") ;; esac
        fi
    fi

    local n="$resume" url="" mnum="null" since
    since="$(date -u -d "@$(($(date +%s) - 120))" +%Y-%m-%dT%H:%M:%SZ)" # the run's start, less a margin for clock skew
    FILE_SINCE="$since"
    FILE_BODYFILE="$bodyfile"
    if [ -z "$n" ]; then
        if [ -n "$milestone" ]; then
            must "list milestones" gh api "repos/$repo/milestones?state=all&per_page=100" --paginate
            mnum="$(jq -s --arg m "$milestone" 'add // [] | [.[] | select(.title == $m) | .number] | first // empty' <<<"$GH_OUT")"
            [ -n "$mnum" ] || die "unknown milestone '$milestone'"
        fi
        if [ -n "$create_idea_label" ]; then
            jq -n --arg n "$idea_label" '{name: $n, color: "fbca04", description: "An idea: the spec is written and approved before the work starts"}' >"$tmp/label.json"
            must "create the label $idea_label" gh api -X POST "repos/$repo/labels" --input "$tmp/label.json"
            say "label: $idea_label created"
        fi
        printf '%s' "$title" >"$tmp/title.txt"
        jq -n --rawfile t "$tmp/title.txt" --rawfile b "$bodyfile" --argjson l "$(printf '%s\n' "${labels[@]}" | jq -R . | jq -sc .)" --argjson m "$mnum" \
            '{title: $t, body: $b, labels: $l, milestone: $m}' >"$tmp/create.json"
        FILE_TITLE="$title"
        GH_VERIFY=recent_issue gh_call "create the issue" gh api -X POST "repos/$repo/issues" --input "$tmp/create.json" || die "$GH_MSG"
        [ -n "$GH_OUT" ] || GH_OUT="$RECENT"
        n="$(jq -r .number <<<"$GH_OUT")"
        url="$(jq -r .html_url <<<"$GH_OUT")"
        GH_ISSUE_ID="$(jq -r .id <<<"$GH_OUT")"
        say "create: #$n"
        for want in "${extras[@]}"; do say "label: $want"; done
    else
        must "read issue #$n" gh api "repos/$repo/issues/$n"
        url="$(jq -r .html_url <<<"$GH_OUT")"
        GH_ISSUE_ID="$(jq -r .id <<<"$GH_OUT")"
    fi
    local body replaced
    body="$(cat "$bodyfile"; printf x)"
    body="${body%x}"
    replaced="${body//'#<issue>-AC'/#$n-AC}"
    printf '%s' "$replaced" >"$tmp/replaced.txt"
    if [ -n "$resume" ]; then
        # --issue only finishes the issue this body was filed as: an issue, with this title, holding this body (or its replaced form)
        jq -e --arg t "$title" --rawfile b "$bodyfile" --rawfile r "$tmp/replaced.txt" '
            def nb: (. // "") | gsub("\r"; "") | sub("\\s+$"; "");
            (has("pull_request") | not) and .title == $t and ((.body | nb) == ($b | nb) or (.body | nb) == ($r | nb))' <<<"$GH_OUT" >/dev/null ||
            die "#$n is not the issue this body file was filed as (a pull request, another title or another body): refusing to overwrite it"
        say "create: #$n (re-run)"
    fi
    if [[ "$replaced" == *'<issue>'* ]]; then
        die "issue #$n was created ($url), but its body still has an <issue> placeholder: fix the body file and run again with --issue $n"
    fi
    if [ "$replaced" != "$body" ]; then
        PATCH_NOTE=" (issue #$n was created, $url: run again with --issue $n)"
        EB_N="$n"
        EB_LINE="the #$n-AC ids"
        edit_body "$n" x_placeholders c_placeholders
        PATCH_NOTE=""
        say "body: placeholders replaced"
    fi
    link_sub_issue "$epic" "$n" "$url" "$GH_ISSUE_ID"
    say "issue: #$n $url"
    say ok
}
# link_sub_issue <epic> <n> <url> <issue id>: the new issue becomes a real sub-issue of its epic; one that already is is left alone
link_sub_issue() {
    local out
    if gh_call "list the sub-issues of #$1" gh api "repos/$repo/issues/$1/sub_issues?per_page=100" --paginate &&
        jq -s -e --argjson id "$4" 'add // [] | any(.[]; .id == $id)' <<<"$GH_OUT" >/dev/null 2>&1; then
        say "epic: already linked to #$1"
        return 0
    fi
    jq -n --argjson id "$4" '{sub_issue_id: $id}' >"$tmp/sub.json"
    gh_call "link #$2 to epic #$1 as a sub-issue" gh api -X POST "repos/$repo/issues/$1/sub_issues" --input "$tmp/sub.json" ||
        die "issue #$2 was created ($3), but the sub-issue link failed ($GH_MSG): run again with --issue $2 to finish it"
    out="$GH_OUT"
    say "epic: linked to #$1"
}
GH_ISSUE_ID=""
FILE_TITLE=""
FILE_SINCE=""
FILE_BODYFILE=""
RECENT=""
# recent_issue: after a create whose answer was lost, the issue this run created: an issue (not a PR) with this title and
# this body, created no earlier than the run's start; never an older namesake
recent_issue() {
    local out
    out=$(timeout -k 2 "$TICKET_TIMEOUT" gh api "repos/$repo/issues?state=all&creator=$GH_LIB_OWNER&sort=created&direction=desc&per_page=10" 2>/dev/null </dev/null) || return 1
    RECENT="$(jq -c --arg t "$FILE_TITLE" --arg since "$FILE_SINCE" --rawfile b "$FILE_BODYFILE" '
        def nb: (. // "") | gsub("\r"; "") | sub("\\s+$"; "");
        [.[] | select((has("pull_request") | not) and .title == $t and (.body | nb) == ($b | nb) and .created_at >= $since)] | first // empty' <<<"$out")"
    [ -n "$RECENT" ]
}

# ---- entry ---------------------------------------------------------------------------------------------------------------

[ $# -ge 1 ] || usage
cmd="$1"
shift
case "$cmd" in
    start | ready | done | approve)
        if [ $# -ne 1 ] || ! valid_number "$1"; then usage; fi
        ;;
    review)
        if [ $# -ne 2 ] || ! valid_number "$1" || ! valid_number "$2"; then usage; fi
        ;;
    file) ;;
    *) usage ;;
esac

if [ "$cmd" = file ]; then
    cmd_file "$@"
    exit $?
fi
gh_init
case "$cmd" in
    start) cmd_start "$1" ;;
    review) cmd_review "$1" "$2" ;;
    ready) cmd_ready "$1" ;;
    done) cmd_done "$1" ;;
    approve) cmd_approve "$1" ;;
esac
