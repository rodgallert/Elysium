#!/usr/bin/env bash
# shellcheck disable=SC2317,SC2329 # the sections are called by name through emit
set +x # a caller's xtrace must never print the token
# One report to resume a ticket or a review (issue #150, Docs/workflow.md "Branches"): everything a resumed engineer or
# reviewer needs, in one fixed report, so resuming starts from facts instead of a fresh investigation. Read-only: it writes
# nothing, posts nothing and runs no fetch (the ahead and behind counts use the remote-tracking refs present locally; run
# git fetch first for a current answer).
#
# Usage: tools/resume.sh <issue>        the ticket's report: its Branch: and PR: lines, the worktree of that branch
#        tools/resume.sh --pr <pr>      the report for a review: no worktree, the reviewer's notes file instead
# Exit codes: 0 everything was read (even when the work is not ready), 1 something could not be read (the report still
# prints every section, the one that failed says "cannot read <section>"), 2 usage (a bad number, an unknown option).
#
# The sections, always these headers in this order:
#   Worktree:  path, full HEAD and subject, ahead or behind origin/<branch>, uncommitted files (count and names)
#   Progress:  tools/progress.sh show and check of the worktree (a review: $CLAUDE_JOB_DIR/tmp/review-<pr>/notes.md, read
#              only when CLAUDE_JOB_DIR is set, absolute and not a symlink, and no part of the path below it is one)
#   PR:        the tools/pr.sh status facts
#   Reviews:   the last review of each author: state, the commit it reviewed, whether the head has moved since (full 40
#              characters compared), and for the owner's account its verdict line; other accounts are named, never quoted
#   CI:        the gate on the head: success, failed, queued, in progress, completed for an older head, or absent
# An issue with no Branch: line prints "not started". Every section is cut at 50 lines ("... N more lines"). Everything
# printed goes through text_clean (tools/text-lib.sh): text from PRs, reviews, notes and file names is data.
# Needs gh logged in as the repo owner (tools/gh-lib.sh) and jq.
set -uo pipefail
export LC_ALL=C
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_LIB_NAME=resume.sh
# shellcheck source=tools/gh-lib.sh
. "$here/gh-lib.sh"
# shellcheck source=tools/text-lib.sh
. "$here/text-lib.sh"

repo="$GH_LIB_REPO"
owner="$GH_LIB_OWNER"
max_lines=50

usage() {
    echo "Usage: resume.sh <issue> | --pr <pr>" >&2
    exit 2
}
show_safe() { printf '%s' "$1" | tr -c '[:print:]' '?'; }

# ---- arguments ---------------------------------------------------------------------------------------------------------

mode=issue
number=""
case "$#" in
    1) [ "$1" != "--pr" ] || usage; number="$1" ;;
    2) [ "$1" = "--pr" ] || usage; mode="pr"; number="$2" ;;
    *) usage ;;
esac
valid_number "$number" || usage

gh_init

# valid_branch <name>: the branch name rules of pr.sh and wt.sh (letters, digits, . _ / -, no leading dash, dot or slash)
valid_branch() {
    local b="${1-}"
    [ "${#b}" -ge 1 ] && [ "${#b}" -le 255 ] || return 1
    [[ "$b" =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] || return 1
    [[ "$b" != *..* && "$b" != *//* && "$b" != */ && "$b" != *.lock && "$b" != */.* && "$b" != refs/* && "$b" != */refs/* ]]
}

# ---- what to look at ---------------------------------------------------------------------------------------------------

BRANCH=""
PR=""
PR_NONE=""
PR_ERR=""
PRJSON=""
HEAD_SHA=""
HEAD_REF=""

if [ "$mode" = issue ]; then
    gh_call "read issue #$number" gh api "repos/$repo/issues/$number" || die "$GH_MSG"
    body="$(jq -j '.body // ""' <<<"$GH_OUT")" || die "read issue #$number: unexpected answer"
    # the Branch: and PR: lines of the trailer block: the lines at the end of the body that are blank or start with Branch:, PR:
    # or Approved: (the layout tools/ticket.sh writes), outside code fences. Such a line earlier in the body is text, not a
    # trailer. "<key><TAB><line number><TAB><value>"
    lines="$(awk '{ sub(/\r$/, ""); line[NR] = $0
        if ($0 ~ /^(```|~~~)/) fence = !fence
        infence[NR] = fence }
        END {
            start = NR + 1
            for (i = NR; i >= 1; i--) {
                if (infence[i] || line[i] ~ /^(```|~~~)/) break
                if (line[i] ~ /^[ \t]*$/ || line[i] ~ /^(Branch|PR|Approved): /) start = i; else break
            }
            for (i = start; i <= NR; i++) {
                if (line[i] ~ /^Branch: /) print "B\t" i "\t" substr(line[i], 9)
                else if (line[i] ~ /^PR: /) print "P\t" i "\t" substr(line[i], 5)
            }
        }' <<<"$body")"
    for key in B P; do
        label=Branch
        [ "$key" = P ] && label=PR
        mapfile -t found < <(awk -F'\t' -v k="$key" '$1 == k { print $2 }' <<<"$lines")
        if [ "${#found[@]}" -gt 1 ]; then
            die "#$number has more than one $label: line (lines ${found[0]} and ${found[1]}): refusing to pick one"
        fi
    done
    bline="$(awk -F'\t' '$1 == "B" { print $3 }' <<<"$lines")"
    pline="$(awk -F'\t' '$1 == "P" { print $3 }' <<<"$lines")"
    bline="${bline%"${bline##*[![:space:]]}"}"
    pline="${pline%"${pline##*[![:space:]]}"}"
    if [ -z "$bline" ]; then
        echo "#$number: not started (no Branch: line)"
        exit 0
    fi
    valid_branch "$bline" || die "the Branch: line of #$number is not a valid branch name: [$(show_safe "$bline")]"
    BRANCH="$bline"
    if [ -n "$pline" ]; then
        pnum="${pline#\#}"
        valid_number "$pnum" || die "the PR: line of #$number is not a pull request number: [$(show_safe "$pline")]"
        PR="$pnum"
    fi
else
    PR="$number"
fi

# the worktree of the branch, found through git's own list (from the main copy or from inside any worktree)
WT=""
WT_STATE=none
if [ "$mode" = issue ]; then
    if wtlist="$(git worktree list --porcelain 2>/dev/null)"; then
        WT="$(awk -v want="branch refs/heads/$BRANCH" '$1 == "worktree" { p = substr($0, 10) } $0 == want { print p; exit }' <<<"$wtlist")"
        if [ -n "$WT" ]; then WT_STATE=found; fi
    else
        WT_STATE=norepo
    fi
fi

# the PR: the number on the issue, or the newest PR whose head is the branch
if [ "$mode" = issue ] && [ -z "$PR" ]; then
    if gh_call "find the PR of $BRANCH" gh api "repos/$repo/pulls?state=all&head=${repo%%/*}:$BRANCH&per_page=100"; then
        PR="$(jq -r '[.[]?.number] | max // empty' <<<"$GH_OUT" 2>/dev/null)"
        [ -n "$PR" ] || PR_NONE=1
    else
        PR_ERR="$GH_MSG"
    fi
fi
if [ -n "$PR" ] && valid_number "$PR"; then
    if gh_call "read PR #$PR" gh api "repos/$repo/pulls/$PR"; then
        PRJSON="$GH_OUT"
        HEAD_SHA="$(jq -r '.head.sha // ""' <<<"$PRJSON" 2>/dev/null)"
        HEAD_REF="$(jq -r '.head.ref // ""' <<<"$PRJSON" 2>/dev/null)"
        if ! [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
            PR_ERR="read PR #$PR: its head SHA is not 40 hex digits"
        elif ! valid_branch "$HEAD_REF"; then
            PR_ERR="read PR #$PR: its head branch is not a safe branch name"
        elif [ "$mode" = issue ] && [ "$(jq -r '.head.repo.full_name // ""' <<<"$PRJSON" 2>/dev/null)" != "$repo" ]; then
            PR_ERR="PR #$PR comes from $(show_safe "$(jq -r '.head.repo.full_name // "an unknown repository"' <<<"$PRJSON" 2>/dev/null)"), not from $repo: not reporting a fork's PR as this ticket's"
        elif [ "$mode" = issue ] && [ "$HEAD_REF" != "$BRANCH" ]; then
            PR_ERR="PR #$PR has the head branch $HEAD_REF, but the issue's Branch: line says $BRANCH: not reporting another branch's PR as this ticket's"
        fi
    else
        PR_ERR="$GH_MSG"
    fi
fi

# need_pr: for the sections that need the PR: prints the reason and returns 2 (no PR yet) or 1 (it could not be read)
need_pr() {
    if [ -n "$PR_NONE" ]; then
        echo "no PR yet"
        return 2
    fi
    if [ -n "$PR_ERR" ]; then
        echo "$PR_ERR"
        return 1
    fi
    return 0
}

# ---- the sections --------------------------------------------------------------------------------------------------------
# Each prints its lines and returns 0, or prints the reason and returns 1 ("cannot read <section>").

section_worktree() {
    local head subject counts ahead behind status n
    if [ "$mode" = pr ]; then
        echo "no worktree: a review of PR #$PR has none"
        return 0
    fi
    case "$WT_STATE" in
        norepo)
            echo "not inside a git repository: run it from the repository or from one of its worktrees"
            return 1
            ;;
        none)
            echo "no local worktree for $BRANCH"
            return 0
            ;;
    esac
    head="$(git -C "$WT" rev-parse HEAD 2>/dev/null)" || {
        echo "cannot read HEAD of $WT"
        return 1
    }
    subject="$(git -C "$WT" log -1 --format=%s HEAD 2>/dev/null)"
    echo "path: $WT"
    echo "HEAD: $head $subject"
    if git -C "$WT" rev-parse --verify -q "refs/remotes/origin/$BRANCH^{commit}" >/dev/null 2>&1; then
        counts="$(git -C "$WT" rev-list --left-right --count "HEAD...refs/remotes/origin/$BRANCH" 2>/dev/null)" || {
            echo "cannot compare HEAD with origin/$BRANCH"
            return 1
        }
        read -r ahead behind <<<"$counts"
        echo "origin/$BRANCH (as last fetched): ahead $ahead, behind $behind"
    else
        echo "no origin/$BRANCH here (not pushed, or not fetched: run git fetch)"
    fi
    if [ "$mode" = issue ] && [ -n "$PR" ] && [ -z "$PR_ERR" ] && [ -n "$HEAD_SHA" ]; then
        if [ "$head" = "$HEAD_SHA" ]; then
            echo "PR head: same as HEAD"
        elif ! git -C "$WT" cat-file -e "$HEAD_SHA^{commit}" 2>/dev/null; then
            echo "PR head ${HEAD_SHA:0:7}: not in this clone (the worktree is behind or has diverged; run git fetch)"
        elif git -C "$WT" merge-base --is-ancestor "$head" "$HEAD_SHA" 2>/dev/null; then
            echo "worktree is behind the PR head (${HEAD_SHA:0:7})"
        elif git -C "$WT" merge-base --is-ancestor "$HEAD_SHA" "$head" 2>/dev/null; then
            echo "worktree is ahead of the PR head (${HEAD_SHA:0:7})"
        else
            echo "worktree and the PR head (${HEAD_SHA:0:7}) have diverged"
        fi
    fi
    status="$(git --no-optional-locks -C "$WT" status --porcelain 2>/dev/null)" || {
        echo "cannot read the status of $WT"
        return 1
    }
    if [ -z "$status" ]; then n=0; else n="$(grep -c '' <<<"$status")"; fi
    echo "uncommitted: $n"
    # shellcheck disable=SC2001 # drops the two status columns and the space of every line
    if [ "$n" -gt 0 ]; then sed 's/^...//' <<<"$status"; fi
    return 0
}

section_progress() {
    local d note f
    if [ "$mode" = pr ]; then
        d="${CLAUDE_JOB_DIR-}"
        # spelled out without empty and . segments (a trailing / or /. would hide a symlink from -L); a .. segment is refused
        local seg norm="" bad=""
        local -a segs
        IFS=/ read -ra segs <<<"$d"
        for seg in "${segs[@]}"; do
            case "$seg" in
                "" | .) ;;
                ..) bad=1 ;;
                *) norm="$norm/$seg" ;;
            esac
        done
        [ -n "$norm" ] || norm=/
        d="$norm"
        if [ -n "$bad" ] || [ -z "${CLAUDE_JOB_DIR-}" ] || [[ "${CLAUDE_JOB_DIR-}" != /* ]] || [ -L "$d" ] || [ ! -d "$d" ]; then
            echo "no review notes"
            return 0
        fi
        for f in "$d/tmp" "$d/tmp/review-$PR" "$d/tmp/review-$PR/notes.md"; do
            if [ -L "$f" ]; then
                echo "no review notes"
                return 0
            fi
        done
        note="$d/tmp/review-$PR/notes.md"
        if [ ! -f "$note" ]; then
            echo "no review notes"
            return 0
        fi
        head -c 65536 -- "$note" || {
            echo "cannot read the review notes"
            return 1
        }
        return 0
    fi
    if [ "$WT_STATE" != found ]; then
        echo "no local worktree"
        return 0
    fi
    note="$WT/.progress.md"
    if [ -L "$note" ]; then
        echo "the progress note is a symlink: not read"
        return 1
    fi
    if [ ! -f "$note" ]; then
        echo "no progress note; run tools/progress.sh init --issue <n>"
        return 0
    fi
    (cd "$WT" && "$here/progress.sh" show 2>&1) || {
        echo "cannot read the progress note"
        return 1
    }
    echo "check:"
    (cd "$WT" && "$here/progress.sh" check 2>&1) || true
    return 0
}

section_pr() {
    local errf out
    need_pr || { [ "$?" -eq 2 ] && return 0 || return 1; }
    errf="$(mktemp)" || return 1
    out="$("$here/pr.sh" status "$PR" 2>"$errf")"
    if grep -q '^state: ' <<<"$out"; then
        rm -f "$errf"
        echo "pr: $PR"
        printf '%s\n' "$out"
        return 0
    fi
    cat "$errf"
    rm -f "$errf"
    return 1
}

section_reviews() {
    need_pr || { [ "$?" -eq 2 ] && return 0 || return 1; }
    gh_call "read the reviews of PR #$PR" gh api "repos/$repo/pulls/$PR/reviews?per_page=100" --paginate || {
        echo "$GH_MSG"
        return 1
    }
    jq -s -r --arg head "$HEAD_SHA" --arg owner "$owner" '
        def short: if type == "string" and test("^[0-9a-f]{40}$") then .[0:7] else "unknown" end;
        def verdict: (.body // "") | split("\n") | map(gsub("\r"; ""))
            | (map(select(test("^\\*\\*Verdict:")))[0] // (map(select(test("\\S")))[0] // "")) | .[0:200];
        (add // []) as $all
        | "reviews: \($all | length)",
          ( reduce $all[] as $r ([]; ($r.user.login // "?") as $u | (map(.u) | index($u)) as $i
                | if $i == null then . + [{u: $u, r: $r}] else .[$i].r = $r end)
            | .[] | .u as $u | .r as $r | ($r.commit_id // "") as $c
            | (if $c == $head then "on the current head"
               elif ($c | test("^[0-9a-f]{40}$")) then "head moved"
               else "reviewed commit unknown" end) as $where
            | "\($u): \($r.state // "?") on \($c | short) (\($where))"
              + (if $u == $owner then "\n  " + ($r | verdict) else ", text not shown" end) )' <<<"$GH_OUT" || {
        echo "read the reviews of PR #$PR: unexpected answer"
        return 1
    }
}

section_ci() {
    local runs allruns jobs run g old live
    need_pr || { [ "$?" -eq 2 ] && return 0 || return 1; }
    # the gate is the check run named gate of GitHub Actions (app 15368) on this exact commit whose id is the id of a job named
    # gate in a run of build.yml on it (the same rule as tools/pr.sh): a made-up check run does not count
    gh_call "read the build workflow's runs on the head" gh api "repos/$repo/actions/workflows/build.yml/runs?head_sha=$HEAD_SHA&per_page=100" --paginate || {
        echo "$GH_MSG"
        return 1
    }
    allruns="$(jq -s -c '[.[].workflow_runs[]?]' <<<"$GH_OUT" 2>/dev/null)" || {
        echo "read the build workflow's runs on the head: unexpected answer"
        return 1
    }
    runs="$(jq -c '[.[].id]' <<<"$allruns" 2>/dev/null)" || {
        echo "read the build workflow's runs on the head: unexpected answer"
        return 1
    }
    jobs="[]"
    for run in $(jq -r '.[]' <<<"$runs"); do
        [[ "$run" =~ ^[0-9]+$ ]] || {
            echo "read the build workflow's runs on the head: unexpected answer"
            return 1
        }
        gh_call "read the jobs of run $run" gh api "repos/$repo/actions/runs/$run/jobs?per_page=100" --paginate || {
            echo "$GH_MSG"
            return 1
        }
        jobs="$(jq -s -c --argjson prev "$jobs" '$prev + [.[].jobs[]? | select(.name == "gate") | .id]' <<<"$GH_OUT")" || return 1
    done
    gh_call "read the checks of the head" gh api "repos/$repo/commits/$HEAD_SHA/check-runs?per_page=100" --paginate || {
        echo "$GH_MSG"
        return 1
    }
    g="$(jq -s -r --arg sha "$HEAD_SHA" --argjson jobs "$jobs" '
        [.[].check_runs[]? | select(.name == "gate" and (.app.id // 0) == 15368 and .head_sha == $sha and (.id as $i | any($jobs[]; . == $i)))] as $g
        | ([$g[] | select(.status == "completed" and .conclusion != "success")] | first) as $bad
        | if ($g | length) == 0 then "none"
          elif $bad != null then "failed (" + ($bad.conclusion // "failure") + ")"
          elif any($g[]; .status == "in_progress") then "in progress"
          elif any($g[]; .status != "completed") then "queued"
          else "success" end' <<<"$GH_OUT")" || {
        echo "read the checks of the head: unexpected answer"
        return 1
    }
    echo "head: $HEAD_SHA"
    if [ "$g" != none ]; then
        echo "gate: $g"
        return 0
    fi
    # a run on the head that has not finished yet has no gate check run until its job starts: that is queued or running, not
    # absent
    live="$(jq -r '[.[].status // empty] | if any(. == "in_progress") then "in progress" elif any(. == "queued" or . == "waiting" or . == "pending" or . == "requested") then "queued" else empty end' <<<"$allruns" 2>/dev/null)"
    if [ -n "$live" ]; then
        echo "gate: $live (no gate check run yet)"
        return 0
    fi
    # nothing on the head: a finished run for an older head of the branch is a different thing from no run at all, and it
    # never counts for the current head
    gh_call "read the build workflow's runs of $HEAD_REF" gh api "repos/$repo/actions/workflows/build.yml/runs?branch=$HEAD_REF&per_page=30" || {
        echo "$GH_MSG"
        return 1
    }
    old="$(jq -r --arg sha "$HEAD_SHA" --arg repo "$repo" '[.workflow_runs[]? | select(.head_sha != $sha and .status == "completed" and .head_repository.full_name == $repo and (.head_sha | test("^[0-9a-f]{40}$")))] | first | .head_sha // empty' <<<"$GH_OUT" 2>/dev/null)"
    if [ -n "$old" ]; then
        echo "gate: completed for an older head (${old:0:7}), none on the head"
    else
        echo "gate: absent"
    fi
    return 0
}

# ---- the report ----------------------------------------------------------------------------------------------------------

overall=0
# emit <Name> <function>: the header, then the section's lines cleaned and cut at 50
emit() {
    local name="$1" fn="$2" body rc cleaned n
    body="$("$fn" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        overall=1
        body="cannot read $name
$body"
    fi
    printf '%s:\n' "$name"
    cleaned="$(printf '%s\n' "$body" | text_clean)"
    [ -n "$cleaned" ] || return 0
    n="$(grep -c '' <<<"$cleaned")"
    if [ "$n" -gt "$max_lines" ]; then
        head -n "$max_lines" <<<"$cleaned"
        printf '… %s more lines\n' "$((n - max_lines))"
    else
        printf '%s\n' "$cleaned"
    fi
}

emit Worktree section_worktree
emit Progress section_progress
emit PR section_pr
emit Reviews section_reviews
emit CI section_ci
exit "$overall"
