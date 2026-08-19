#!/usr/bin/env bash
# Calm status board for a narrow right-hand Herdr pane.
#
# Answers one question at a glance: what is waiting for you.
# Reads three sources and never writes anything:
#   - firstmate's own fleet snapshot (bin/fm-fleet-snapshot.sh)
#   - GitHub: your open pull requests and reviews requested of you
#   - the wake hold, if one is on: ${XDG_CACHE_HOME:-~/.cache}/wake
#
#   ~/.local/bin/fm-panel.sh   (splits the pane and starts this)
#
# Local state is re-read every LOCAL_EVERY seconds; GitHub is polled at most
# once every GH_EVERY seconds and cached in between, so the board stays cheap.
set -u

# --- which home and which repository this board is about --------------------
# The board follows the pane it runs in.
#
# A fixed home was right while there was one. With a second firstmate home it
# became the failure you would believe: after a restart the pane comes back as
# a plain login shell, the guard in ~/.zshrc starts the board again with no
# environment, and a board sitting in one home renders another home's fleet
# while looking entirely healthy. Herdr restores a pane's cwd, so the cwd is
# the one thing that still points at the right home - and that is what is read
# here. An explicit FM_HOME still wins, for a board started deliberately
# elsewhere.
fm_home_from_pwd() {
  local d=$PWD
  while [ -n "$d" ] && [ "$d" != / ]; do
    [ -x "$d/bin/fm-fleet-snapshot.sh" ] && { printf '%s' "$d"; return 0; }
    d=${d%/*}
  done
  return 1
}
fm_home=${FM_HOME:-$(fm_home_from_pwd || printf '%s' "$HOME/firstmate")}
snap=$fm_home/bin/fm-fleet-snapshot.sh

# The board covers one repository. Work in any other repo is deliberately
# invisible here rather than quietly mixed in.
#
# Which repository comes from that home's own project registry, so the answer
# travels with the home instead of being pinned to one project. A home with no
# project, or with more than one, has no single answer: the board then says it
# has no repository rather than picking one, because a board headed with the
# wrong project name is exactly the mistake this section exists to prevent.
repo_from_home() {
  local f=$fm_home/data/projects.md found
  [ -r "$f" ] || return 1
  found=$(grep -Eo 'origin [A-Za-z0-9._-]+/[A-Za-z0-9._-]+' "$f" 2>/dev/null \
    | awk '{print $2}' | sort -u)
  [ -n "$found" ] || return 1
  [ "$(printf '%s\n' "$found" | wc -l | tr -d ' ')" = 1 ] || return 1
  printf '%s' "$found"
}
REPO=${FM_PANEL_REPO:-$(repo_from_home || true)}

# One cache file per repository. A single shared path was fine while one board
# existed; two boards would overwrite each other's answers and each would end
# up rendering the other's project.
cache=${TMPDIR:-/tmp}/fm-status-panel.$UID.${REPO//\//-}.gh.json
LOCAL_EVERY=${FM_PANEL_LOCAL_EVERY:-5}
GH_EVERY=${FM_PANEL_GH_EVERY:-90}
# A pull request nobody has touched in this many days is not in progress,
# it is stuck, and belongs under "waiting for you".
STALE_DAYS=${FM_PANEL_STALE_DAYS:-7}
# How far back the "merged recently" section looks.
MERGED_DAYS=${FM_PANEL_MERGED_DAYS:-7}

# --- this file, so the board can notice when it changes ---------------------
# A running board renders the code it parsed at launch, which is why an edit
# used to look like it did nothing until somebody remembered to restart it.
# Everything below exists to remove that "somebody remembered".
#
# The path is resolved once, absolutely: the loop hands control back to this
# exact file, and a relative $0 would be a guess about the working directory.
# Started any way that leaves no readable file behind (bash -c, a pipe), SELF
# is emptied and the board simply runs without self-reload rather than dying.
SELF=$0
case $SELF in /*) ;; *) SELF=$PWD/${SELF#./} ;; esac
[ -f "$SELF" ] && [ -r "$SELF" ] || SELF=""
# The exact interpreter now running, reused for both the parse check and the
# restart. Not the shebang and not the exec bit: a save that briefly clears
# either one would otherwise take the board down with it.
SELF_BASH=${BASH:-/bin/bash}
SELF_ARGV=("$@")
# Set by the reload check below; declared here because set -u is on.
SELF_BAD=0

self_mtime() {
  [ -n "$SELF" ] || { echo 0; return; }
  stat -f %m "$SELF" 2>/dev/null || stat -c %Y "$SELF" 2>/dev/null || echo 0
}
SELF_MTIME=$(self_mtime)

# When the running code was last written, as a stamp for the header. If the
# reload below ever fails to fire, this is what makes it visible instead of
# something to suspect: a stamp older than the file on disk IS the symptom.
# Same day is the common case and only needs a clock; anything older needs the
# date more than the minute. Computed once - the answer cannot change while
# this process is the one answering it.
SELF_VERSION=""
if [ "$SELF_MTIME" -gt 0 ] 2>/dev/null; then
  if [ "$(date -r "$SELF_MTIME" +%F 2>/dev/null || date -d "@$SELF_MTIME" +%F 2>/dev/null)" \
     = "$(date +%F)" ]; then
    SELF_VERSION=$(date -r "$SELF_MTIME" +v%H:%M 2>/dev/null || date -d "@$SELF_MTIME" +v%H:%M 2>/dev/null)
  else
    SELF_VERSION=$(date -r "$SELF_MTIME" +v%d.%m 2>/dev/null || date -d "@$SELF_MTIME" +v%d.%m 2>/dev/null)
  fi
fi

command -v jq >/dev/null 2>&1 || { echo "fm-status-panel: jq kreves" >&2; exit 1; }
command -v gh >/dev/null 2>&1 || { echo "fm-status-panel: gh kreves" >&2; exit 1; }

B=$'\033[1m'; D=$'\033[2m'; R=$'\033[0m'
RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; CYA=$'\033[36m'

# One extra dot in front of a line means the same thing everywhere it appears:
# somebody has written to you and is waiting for your answer. It is the section
# bullet again rather than a new glyph, so the board keeps two marks and not
# three - "●" you, "○" someone else - and a doubled one simply shouts.
SPOKEN='●'

# And one green check in the same column means: this has been approved. It is
# the KLART/MERGET glyph again, so the board still has three marks and not
# four, and it keeps the one meaning it already had - this one is good.
#
# An approval is the closest a pull request gets to done, so it is carried as a
# mark rather than as a sentence: whatever else is true about the branch wins
# the words, and the approval survives it. At 46 columns the alternative was
# spending eleven of them on "godkjent" and truncating the name off the end of
# the line that says what is actually blocking it.
APPROVED='✓'

width() { local w=${COLUMNS:-0}; [ "$w" -gt 0 ] 2>/dev/null || w=$(tput cols 2>/dev/null || echo 46); echo "$w"; }

# Trim to width, marking anything dropped.
fit() {
  local s=$1 w=$2
  if [ "${#s}" -gt "$w" ]; then printf '%s…' "${s:0:$((w - 1))}"; else printf '%s' "$s"; fi
}

# One GraphQL call: your open PRs with their check rollup and merge state,
# plus every PR waiting on your review.
fetch_github() {
  # "Merged recently" needs two searches: `involves` covers authored, commented
  # and mentioned, but not approved — that is `reviewed-by`. They overlap, so
  # the render deduplicates by number.
  local since
  since=$(date -u -v-"${MERGED_DAYS}"d +%Y-%m-%d 2>/dev/null || date -u -d "${MERGED_DAYS} days ago" +%Y-%m-%d)
  gh api graphql -H "Accept: application/vnd.github.merge-info-preview+json" \
    -f q="is:open is:pr review-requested:@me repo:$REPO" \
    -f qmi="is:pr is:merged merged:>=$since repo:$REPO involves:@me" \
    -f qmr="is:pr is:merged merged:>=$since repo:$REPO reviewed-by:@me" -f query='
    query($q: String!, $qmi: String!, $qmr: String!) {
      mergedInvolves: search(query: $qmi, type: ISSUE, first: 30) {
        nodes { ... on PullRequest {
          number title mergedAt author { login }
          repository { nameWithOwner }
        } }
      }
      mergedReviewed: search(query: $qmr, type: ISSUE, first: 30) {
        nodes { ... on PullRequest {
          number title mergedAt author { login }
          repository { nameWithOwner }
        } }
      }
      viewer {
        login
        pullRequests(states: OPEN, first: 30, orderBy: {field: UPDATED_AT, direction: DESC}) {
          nodes {
            number title url isDraft updatedAt
            repository { nameWithOwner }
            reviewDecision mergeable mergeStateStatus
            # Who was actually asked. A review request is dropped once that
            # reviewer submits, so this is the still-outstanding list - and a
            # team can be requested just as well as a person.
            reviewRequests(first: 10) {
              nodes { requestedReviewer {
                ... on User { login }
                ... on Team { name }
                ... on Bot { login }
                ... on Mannequin { login }
              } }
            }
            commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
            # The three streams speech actually arrives in. reviewDecision is
            # null both for a COMMENTED review and for no review at all, and
            # reviewRequests is emptied the moment a reviewer submits, so
            # neither can say whether anyone has said anything.
            # `state` is what makes a review readable as a verdict: it is the
            # difference between "somebody asked you a question" and "somebody
            # said yes", and it costs no extra points on a connection already
            # being fetched.
            reviews(last: 5) { nodes { author { login __typename } submittedAt state } }
            comments(last: 3) { nodes { author { login __typename } createdAt } }
            reviewThreads(first: 20) {
              nodes {
                isResolved
                comments(last: 1) { nodes { author { login __typename } createdAt } }
              }
            }
          }
        }
      }
      search(query: $q, type: ISSUE, first: 20) {
        nodes { ... on PullRequest {
          number title url updatedAt
          author { login }
          baseRefName
          repository { nameWithOwner defaultBranchRef { name } }
          comments(last: 3) { nodes { author { login __typename } createdAt } }
          reviews(last: 5) { nodes { author { login __typename } submittedAt state } }
          reviewThreads(first: 10) {
            nodes {
              isResolved
              comments(last: 1) { nodes { author { login __typename } createdAt } }
            }
          }
          # Enough history to count what was pushed since your last word.
          commits(last: 10) { nodes { commit { committedDate } } }
        } }
      }
    }' 2>/dev/null
}

# Refresh the cache when it is missing or older than GH_EVERY.
refresh_cache() {
  local age=999999
  if [ -f "$cache" ]; then
    local mt now
    mt=$(stat -f %m "$cache" 2>/dev/null || stat -c %Y "$cache" 2>/dev/null || echo 0)
    now=$(date +%s)
    age=$((now - mt))
  fi
  [ "$age" -lt "$GH_EVERY" ] && return 0
  # With no repository resolved there is nothing to ask GitHub about. The local
  # fleet half of the board still works, so it keeps running rather than dying.
  [ -n "$REPO" ] || return 1
  local out
  out=$(fetch_github) || return 1
  # Only replace the cache with something that parsed; a failed call keeps the
  # last good board rather than blanking it.
  printf '%s' "$out" | jq -e '.data' >/dev/null 2>&1 || return 1
  printf '%s' "$(enrich_behind "$out")" >"$cache"
}

# "Behind main" on its own does not say how far, which is the one thing that
# tells you whether an update is a formality or a real rebase. Only pull
# requests actually reported BEHIND cost a call, and the count is cached with
# the rest of the board.
enrich_behind() {
  local json=$1 map='{}' n refs base head b
  while read -r n; do
    [ -n "$n" ] || continue
    refs=$(gh api "repos/$REPO/pulls/$n" --jq '"\(.base.ref)\t\(.head.ref)"' 2>/dev/null) || continue
    base=${refs%%$'\t'*}; head=${refs##*$'\t'}
    [ -n "$base" ] && [ -n "$head" ] && [ "$base" != "$head" ] || continue
    b=$(gh api "repos/$REPO/compare/$base...$head" --jq '.behind_by' 2>/dev/null) || continue
    case $b in ''|*[!0-9]*) continue ;; esac
    map=$(printf '%s' "$map" | jq --arg k "$n" --argjson v "$b" '.[$k] = $v')
  done < <(printf '%s' "$json" | jq -r --arg repo "$REPO" '
    .data.viewer.pullRequests.nodes[]
    | select(.repository.nameWithOwner == $repo)
    | select(.mergeStateStatus == "BEHIND")
    | .number' 2>/dev/null)
  printf '%s' "$json" | jq --argjson m "$map" '.behind_by = $m'
}

# short repo label: last path segment of owner/name
repo_short() { printf '%s' "${1##*/}"; }

# --- is the machine being held awake? ---------------------------------------
# A third source, read the same way as the other two: read-only, and silent
# about everything that can go wrong with it. `wake` is a separate little
# command that holds off idle sleep with caffeinate and leaves its state in
# two files. It is not a dependency of this board - the common case is that
# neither file exists, and that case has to cost nothing and say nothing.
WAKE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/wake

# Seconds left on the hold, the word "forever", or nothing at all.
#
# Nothing is the answer for every kind of doubt: no files, unreadable files,
# a pid that is not a number, an expired deadline. The pid check is the one
# that matters - a pid alone proves nothing once the process is gone and the
# number has been handed to something else, so the command line has to still
# be caffeinate. A recycled pid must never read as an active hold; a board
# that says the Mac is awake when it is not is worse than one that says
# nothing, because the whole point of the line is that somebody acts on it.
wake_left() {
  local pid deadline left
  [ -r "$WAKE_DIR/pid" ] && [ -r "$WAKE_DIR/until" ] || return 0
  pid=$(cat "$WAKE_DIR/pid" 2>/dev/null) || return 0
  case $pid in ''|*[!0-9]*) return 0 ;; esac
  ps -p "$pid" -o command= 2>/dev/null | grep -q caffeinate || return 0
  deadline=$(cat "$WAKE_DIR/until" 2>/dev/null) || return 0
  [ "$deadline" = forever ] && { printf 'forever'; return 0; }
  case $deadline in ''|*[!0-9]*) return 0 ;; esac
  left=$(( deadline - $(date +%s) ))
  [ "$left" -gt 0 ] && printf '%s' "$left"
  return 0
}

# 7080 -> "1t 58m", 300 -> "5m", 20 -> "under 1m". The last minute is rounded
# up rather than counted down in seconds: nobody acts on the difference, and a
# ticking second counter is the opposite of what this board is.
wake_human() {
  local s=$1
  if [ "$s" -ge 3600 ]; then
    local h=$(( s / 3600 )) m=$(( (s % 3600) / 60 ))
    if [ "$m" -gt 0 ]; then printf '%dt %dm' "$h" "$m"; else printf '%dt' "$h"; fi
  elif [ "$s" -ge 60 ]; then
    printf '%dm' $(( s / 60 ))
  else
    printf 'under 1m'
  fi
}

# Who has spoken, and who spoke last.
#
# The question the board used to ask was "who was asked to review", which a
# pull request stops answering the moment that reviewer submits. The question
# it asks now is "who owes the next word". Speech arrives in three streams and
# all three count: submitted reviews, review-thread comments, and plain
# conversation comments. A colleague who answers per finding in a thread and a
# colleague who writes one comment at the bottom have both spoken.
#
# An approving review is somebody speaking too, and it is the one kind of
# speech that does not ask for an answer - it hands you the merge button. So it
# is read here, inside the same rule, rather than as a second path beside it:
# without that the board would read "kommentar fra jorgenseeyou" off an
# approval and put a landable pull request on the list of things owed a reply.
#
# Binds, for one pull request node:
#   $mine     your last word, or null if you have never said anything here
#   $other    the last word from anyone else as {who, at, kind, state}, or null
#   $open     review threads still unresolved
#   $verdicts each other person's STANDING review verdict, one per person
#   $appr     the most recent person whose standing verdict is an approval
#   $chg      the most recent person whose standing verdict asks for changes
#   $owed     true when somebody spoke after you AND what they said wants a reply
# Bots are not speech. Shared verbatim by the four passes in render() so the
# rule cannot drift between the lists.
JQ_SPOKE='
  | ([ (.reviews.nodes[]?
         | {who: .author.login, at: .submittedAt, bot: (.author.__typename == "Bot"),
            kind: "review", state: .state}),
       (.comments.nodes[]?
         | {who: .author.login, at: .createdAt, bot: (.author.__typename == "Bot"),
            kind: "comment", state: null}),
       (.reviewThreads.nodes[]?.comments.nodes[]?
         | {who: .author.login, at: .createdAt, bot: (.author.__typename == "Bot"),
            kind: "thread", state: null}) ]
     | map(select(.at != null and .who != null and (.bot | not)))) as $said
  | ([$said[] | select(.who == $me) | .at] | max) as $mine
  | ([$said[] | select(.who != $me)] | sort_by(.at) | last) as $other
  | ([.reviewThreads.nodes[]? | select(.isResolved | not)] | length) as $open
  # A persons verdict is the LAST review they left. Someone who approved and
  # then asked for changes has not approved; someone who chatted after
  # approving still has; and a dismissed review is no verdict at all, which is
  # why DISMISSED is grouped in and only then filtered out.
  | ([$said[] | select(.who != $me and .kind == "review"
                       and (.state == "APPROVED" or .state == "CHANGES_REQUESTED"
                            or .state == "DISMISSED"))]
     | group_by(.who) | map(sort_by(.at) | last)) as $verdicts
  | ([$verdicts[] | select(.state == "APPROVED")] | sort_by(.at) | last) as $appr
  | ([$verdicts[] | select(.state == "CHANGES_REQUESTED")] | sort_by(.at) | last) as $chg
  # Do you owe somebody a word? Somebody spoke after you did - and what they
  # said wants an answer. A bare approval does not. An open thread does,
  # whoever spoke last, because the thread itself is the question.
  | ($other != null and ($mine == null or $other.at > $mine)
     and ($open > 0 or $other.kind != "review" or $other.state != "APPROVED")) as $owed
'

# Turn a leading #NNN into a clickable link to that pull request (OSC 8).
# Must run AFTER fit(), because the escape sequences carry no display width
# and would otherwise be counted against the column budget and truncated.
# Lines that do not start with #NNN - firstmate's own tasks - pass through.
linkify() {
  local s=$1 colour=${2:-} num rest pre=''
  # A line can carry marks before its number - "someone wrote to you", and
  # "this is approved" - and it still has to keep its link, so take them off
  # the front, link the number, put them back. They are recoloured here rather
  # than in the item text because fit() counts characters and would spend the
  # column budget on invisible escapes. The approval keeps its own green
  # whatever section it lands in: a check that turned red would be saying the
  # opposite of what it means.
  while :; do
    case $s in
      "$SPOKEN "*)   pre="$pre$colour$SPOKEN$R "; s=${s#"$SPOKEN "} ;;
      "$APPROVED "*) pre="$pre$GRN$APPROVED$R "; s=${s#"$APPROVED "} ;;
      *) break ;;
    esac
  done
  case $s in
    '#'[0-9]*) ;;
    *) printf '%s%s' "$pre" "$s"; return ;;
  esac
  num=${s#\#}; num=${num%% *}
  case $num in ''|*[!0-9]*) printf '%s%s' "$pre" "$s"; return ;; esac
  rest=${s#\#$num}
  printf '%s\033]8;;https://github.com/%s/pull/%s\033\\#%s\033]8;;\033\\%s' \
    "$pre" "$REPO" "$num" "$num" "$rest"
}

# Render one section to stdout: title, colour, one-line explanation of what
# lands here, bullet, then the items. Kept as a string so the caller can decide
# ordering — full sections first, empty ones greyed at the bottom.
section() {
  local title=$1 colour=$2 expl=$3 bullet=$4 inner=$5; shift 5
  local n=$#
  if [ "$n" -eq 0 ]; then
    printf '\n%s%s (0)%s\n' "$D" "$title" "$R"
    printf '  %s(%s)%s\n' "$D" "$expl" "$R"
    return
  fi
  printf '\n%s%s%s%s %s(%d)%s\n' "$B" "$colour" "$title" "$R" "$D" "$n" "$R"
  printf '  %s(%s)%s\n' "$D" "$expl" "$R"
  local item
  for item in "$@"; do
    printf '  %s%s%s %s\n' "$colour" "$bullet" "$R" "$(linkify "$(fit "$item" "$inner")" "$colour")"
  done
}

render() {
  local w=$1 gh_json=$2 fm_json=$3
  local inner=$((w - 4))
  [ "$inner" -lt 12 ] && inner=12

  # Clock, then which version of this file is drawing it. Both dim, both on the
  # one line that was already there - the pane is 46 columns and the sections
  # below are what it is for.
  printf '%s%s%s %s%s%s%s\n' "$B" "FLÅTE" "$R" "$D" "$(date '+%H:%M:%S')" \
    "${SELF_VERSION:+  $SELF_VERSION}" "$R"
  # Naming the project is how you know the board is about the right one. When
  # it could not be worked out, say that instead of leaving a blank line that
  # reads as "everything is fine here".
  local head_line
  if [ -n "$REPO" ]; then
    head_line=$(repo_short "$REPO")
  else
    head_line="uten prosjekt · sett FM_PANEL_REPO"
  fi
  printf '%s%s%s\n' "$D" "$(fit "$head_line" "$((w - 1))")" "$R"

  # ---- the machine is being held awake ------------------------------------
  # Two file reads and one ps, on the local cadence. It deliberately never
  # touches the GitHub cache or its 90-second poll.
  local awake=() wake_state
  wake_state=$(wake_left)
  if [ "$wake_state" = forever ]; then
    awake+=("holdes våken · uten grense")
  elif [ -n "$wake_state" ]; then
    awake+=("holdes våken · $(wake_human "$wake_state") igjen")
  fi

  # ---- what is waiting for you -------------------------------------------
  # Both lists are declared here because the review-request pass below can
  # route an entry into either one.
  local waiting=()
  local working=()

  if [ -n "$gh_json" ]; then
    # Your own PRs that are red or have changes requested.
    while IFS='|' read -r repo num why mark; do
      [ -n "$num" ] || continue
      waiting+=("${mark:+$mark }#$num din · $why")
    done < <(printf '%s' "$gh_json" | jq -r --arg repo "$REPO" --argjson stale "$STALE_DAYS" \
      --arg spoken "$SPOKEN" --arg ok "$APPROVED" '
      (.data.viewer.login) as $me
      | .data.viewer.pullRequests.nodes[]
      | select(.repository.nameWithOwner == $repo)
      | select(.isDraft | not)
      | (.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $roll
      | (if .updatedAt then (((now - (.updatedAt | fromdateiso8601)) / 86400) | floor) else 0 end) as $age
      # Who is still being waited on. A green pull request with nobody asked is
      # not in progress - nothing is coming until you ask someone - so it is
      # counted here rather than under "under way".
      | ([.reviewRequests.nodes[]?.requestedReviewer
          | if .name then "@\(.name)" elif .login then .login else empty end]) as $revs'"$JQ_SPOKE"'
      # The marks are computed ONCE and prefixed to whichever reason wins the
      # chain below. That is the whole rule: a fact about a pull request never
      # disappears just because a more urgent fact also exists. Approval used
      # to be dropped by every branch that outranked it, which is how an
      # approved pull request two commits behind main read as ordinary chore
      # work on something nobody had looked at.
      # Two ways to have been approved, and the mark honours both: GitHub says
      # so outright, or somebody has a standing approval that something else
      # has since outranked. The second is what keeps the mark on a pull
      # request approved by one reviewer and then blocked by another.
      | ([ (if $owed then $spoken else empty end),
           (if .reviewDecision == "APPROVED" or $appr != null then $ok
            else empty end) ] | join(" ")) as $mark
      | if $roll == "FAILURE" or $roll == "ERROR" then
          "\(.repository.nameWithOwner)|\(.number)|rød sjekk|\($mark)"
        elif .reviewDecision == "CHANGES_REQUESTED" then
          # Changes requested is the mirror of an approval and is strictly
          # worse news, so it is said the same way an open thread is said -
          # named, and carrying the "answer me" dot when they spoke last.
          # reviewDecision is the authority on whether it blocks; $chg only
          # supplies the name, and the old wording stands in when the review
          # that set it has fallen outside the fetched window.
          "\(.repository.nameWithOwner)|\(.number)|\(
            if $chg != null then "endringer fra \($chg.who)"
            else "endringer bedt om" end)|\($mark)"
        elif $age >= $stale then
          "\(.repository.nameWithOwner)|\(.number)|står fast \($age)d|\($mark)"
        elif .mergeStateStatus == "DIRTY" then
          "\(.repository.nameWithOwner)|\(.number)|konflikt med main|\($mark)"
        elif $owed then
          # Somebody reviewed or commented and you have not answered since.
          # Only you can move that, whatever the checks are doing - so this
          # branch deliberately does not wait for a green rollup. The open
          # thread count is the size of the answer owed; when there are none
          # left it was a plain comment, so say that instead of a bare zero.
          # An approval never reaches here: it is speech, but it is not a
          # question, so $owed leaves it out.
          "\(.repository.nameWithOwner)|\(.number)|\(
            if $open > 0 then "\($open) tråd\(if $open == 1 then "" else "er" end) fra \($other.who)"
            else "kommentar fra \($other.who)" end)|\($mark)"
        elif .reviewDecision == "APPROVED" and $roll == "SUCCESS"
             and $open > 0 and .mergeStateStatus == "BLOCKED" then
          # Approved, green, nobody owed a word - and still not landable,
          # because a thread was never closed. Nothing else on the board says
          # this, and the check mark alone would read as "ready".
          "\(.repository.nameWithOwner)|\(.number)|\($open) tråd\(
            if $open == 1 then "" else "er" end) uløst|\($mark)"
        elif $roll == "SUCCESS" and .reviewDecision != "APPROVED"
             and ($revs | length) == 0 and $other == null then
          # Green, unapproved, nobody asked and nobody has said a word. Talking
          # to yourself does not count, which is why this tests $other and not
          # the conversation as a whole. Only you can move it.
          "\(.repository.nameWithOwner)|\(.number)|ingen reviewer satt!|\($mark)"
        else empty end' 2>/dev/null)

    # PRs where someone is waiting on your review. These belong to someone
    # else, so the author is named - that is the whole difference between
    # "land this" and "read this".
    #
    # GitHub keeps you listed as a requested reviewer even when nothing you do
    # can move the pull request. Two cases where the ball is demonstrably not
    # yours; both land under "under way" instead, so this section stays the
    # list of things you can actually act on:
    #   - stacked on a branch that has not landed, so it cannot merge yet
    #   - you spoke last and the author has neither replied nor pushed since
    #
    # And the case that used to be invisible: you have read it and said your
    # piece, and they have answered. The request was never cleared - answering
    # a review as a plain comment does not clear it, and neither does an
    # author's reply - so the old board still said "din review", as if you had
    # never opened it. It is still yours, but for the opposite reason, and the
    # line has to say which.
    while IFS='|' read -r num who blocked why mark; do
      [ -n "$num" ] || continue
      if [ -n "$blocked" ]; then
        working+=("#$num $who · $blocked")
      else
        waiting+=("${mark:+$mark }#$num $who · $why")
      fi
    done < <(printf '%s' "$gh_json" | jq -r --arg repo "$REPO" --arg spoken "$SPOKEN" '
      (.data.viewer.login) as $me
      | .data.search.nodes[]
      | select(.number) | select(.repository.nameWithOwner == $repo)
      | (.repository.defaultBranchRef.name // "main") as $default'"$JQ_SPOKE"'
      # Code is an answer too. Commits newer than your last word are what they
      # did about it, and they are the difference between "they replied" and
      # "they replied and fixed four things".
      | ([.commits.nodes[]?.commit.committedDate
          | select(. != null and ($mine == null or . > $mine))] | length) as $fixes
      | (if .baseRefName != $default then
           "venter på \(.baseRefName | sub("^see-[0-9]+-"; "") | .[0:18])"
         elif $mine != null and ($other == null or $mine > $other.at) and $fixes == 0 then
           "ballen hos \(.author.login // "?")"
         else "" end) as $blocked
      | (if $mine == null then "din review"
         elif $other != null and $other.at > $mine then
           (if $fixes > 0 then "svarte · \($fixes) fikser" else "svarte" end)
         elif $fixes > 0 then "\($fixes) fikser"
         else "din review" end) as $why
      # The extra dot is for words, not commits: a push is something to look
      # at, an answer is something to answer.
      | (if $mine != null and $other != null and $other.at > $mine then $spoken else "" end) as $mark
      | "\(.number)|\(.author.login // "?")|\($blocked)|\($why)|\($mark)"' 2>/dev/null)
  fi

  # firstmate work that has stopped and needs you.
  if [ -n "$fm_json" ]; then
    while IFS='|' read -r id state; do
      [ -n "$id" ] || continue
      waiting+=("$id · $state")
    done < <(printf '%s' "$fm_json" | jq -r '
      ([.backlog.records[]? | select((.hold_kind // "") != "") | .id]) as $held
      | .tasks[]? | (.current_state.state // "?") as $s
      | select($s == "blocked" or $s == "stuck" or $s == "failed"
               or $s == "dead" or $s == "unknown" or $s == "?")
      # A task already parked with a written reason is accounted for; it does
      # not also belong in the list of things shouting for attention.
      | (.id) as $tid
      | select(($held | index($tid)) == null)
      | "\(.id)|\(if $s == "unknown" or $s == "?" then "tilstand ukjent" else $s end)"' 2>/dev/null)

    # An unanswered decision is the purest form of "waiting for you" there is,
    # so it belongs here rather than in a dim list further down. The registry
    # names these `<origin>-decision-<key>`; the key alone is the readable part.
    #
    # A decision whose own blocker is still open is the exception: answering it
    # is not possible yet, so listing it here says "you are behind" about work
    # the captain cannot do. Those drop to TRÅDER below, named with what they
    # wait for. Three of fifteen were in that state on 2026-08-14, all behind
    # one parent decision, which is what made the red list read longer than the
    # work actually waiting on him.
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      waiting+=("valg · $key")
    done < <(printf '%s' "$fm_json" | jq -r '
      .backlog.records[]?
      | select(.state != "done")
      | select((.hold_kind // "") == "captain")
      | select(.id | test("-decision-"))
      | select((.unresolved_blocker_ids // []) | length == 0)
      | (.id | sub("^.*-decision-"; ""))' 2>/dev/null)
  fi

  # ---- under way ----------------------------------------------------------

  if [ -n "$gh_json" ]; then
    while IFS='|' read -r repo num why mark; do
      [ -n "$num" ] || continue
      working+=("${mark:+$mark }#$num din · $why")
    done < <(printf '%s' "$gh_json" | jq -r --arg repo "$REPO" --argjson stale "$STALE_DAYS" \
      --arg ok "$APPROVED" '
      (.data.viewer.login) as $me
      | .data.viewer.pullRequests.nodes[]
      | select(.repository.nameWithOwner == $repo)
      | select(.isDraft | not)
      | (.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $roll
      | (if .updatedAt then (((now - (.updatedAt | fromdateiso8601)) / 86400) | floor) else 0 end) as $age
      | select($age < $stale)
      # Anything already listed as waiting for you must not appear a second
      # time here just because its checks happen to be running.
      | select(.mergeStateStatus != "DIRTY")
      | select(.reviewDecision != "CHANGES_REQUESTED")'"$JQ_SPOKE"'
      # An unanswered word is listed above, and running checks are not a reason
      # to show it twice. This is the same $owed the waiting list routes on, so
      # the two cannot drift into showing or hiding the same pull request.
      | select($owed | not)
      # Checks running is not a reason to forget that somebody already said
      # yes. Nothing here is owed a word, so the approval is the only mark.
      | (if .reviewDecision == "APPROVED" or $appr != null then $ok
         else "" end) as $mark
      # Who is still being waited on. Teams are marked @ so a team name is
      # never mistaken for a person. Someone has been asked, so this really is
      # in progress; a pull request with nobody asked is listed above instead.
      | ([.reviewRequests.nodes[]?.requestedReviewer
          | if .name then "@\(.name)" elif .login then .login else empty end]) as $revs
      | if $roll == "PENDING" then
          "\(.repository.nameWithOwner)|\(.number)|sjekker kjører|\($mark)"
        elif $roll == "SUCCESS" and .reviewDecision != "APPROVED"
             and ($revs | length) > 0 then
          "\(.repository.nameWithOwner)|\(.number)|\(
            if ($revs | length) == 1 then "venter på \($revs[0])"
            else "venter på \($revs[0]) +\(($revs | length) - 1)" end)|\($mark)"
        elif $roll == "SUCCESS" and .reviewDecision != "APPROVED"
             and $other != null and $mine != null and $mine > $other.at then
          # You answered them. The request GitHub dropped when they submitted
          # is not coming back, so nothing here says so - but the ball is
          # theirs, and this must not sit in the list of things only you can
          # move. Same sentence the review side already uses for the mirror
          # case, so the board says it one way.
          "\(.repository.nameWithOwner)|\(.number)|ballen hos \($other.who)|\($mark)"
        else empty end' 2>/dev/null)
  fi

  if [ -n "$fm_json" ]; then
    while IFS='|' read -r id state; do
      [ -n "$id" ] || continue
      working+=("$id · $state")
    done < <(printf '%s' "$fm_json" | jq -r '
      .tasks[]? | (.current_state.state // "?") as $s
      | select($s == "working" or $s == "running" or $s == "starting")
      | "\(.id)|\($s)"' 2>/dev/null)

    # A task that is both live and marked in flight would otherwise appear
    # twice, once from each source. The live reading is the better one.
    # A held task is NOT under way whatever the backlog says - it is parked
    # and belongs under threads, so exclude it here.
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      local seen=0 prev
      for prev in ${working[@]+"${working[@]}"}; do
        case $prev in "$id "*) seen=1; break ;; esac
      done
      [ "$seen" -eq 0 ] && working+=("$id · i arbeid")
    # Only fall back to the backlog for a task the live view does not know at
    # all. When the live view HAS a reading, that reading is the truth — even
    # when it is "unknown" — and saying "i arbeid" over the top of it is how a
    # finished or stopped task keeps looking busy.
    done < <(printf '%s' "$fm_json" | jq -r '
      ([.tasks[]?.id]) as $live
      | .backlog.records[]?
      | select(.state == "in_flight")
      | select((.hold_kind // "") == "")
      | select((.id as $i | $live | index($i)) == null)
      | .id // empty' 2>/dev/null)
  fi

  # ---- ready to land ------------------------------------------------------
  local ready=()
  if [ -n "$gh_json" ]; then
    while IFS='|' read -r repo num why; do
      [ -n "$num" ] || continue
      ready+=("#$num din · $why")
    done < <(printf '%s' "$gh_json" | jq -r --arg repo "$REPO" --argjson stale "$STALE_DAYS" '
      (.behind_by // {}) as $behind
      | (.data.viewer.login) as $me
      | .data.viewer.pullRequests.nodes[]
      | select(.repository.nameWithOwner == $repo)
      | select(.isDraft | not)
      | (.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $roll
      | (if .updatedAt then (((now - (.updatedAt | fromdateiso8601)) / 86400) | floor) else 0 end) as $age
      | select($age < $stale)
      | select($roll == "SUCCESS" and .reviewDecision == "APPROVED")'"$JQ_SPOKE"'
      # An approval somebody has since written past is not the last word, and
      # this section must not answer for them. Those go to "waiting for you",
      # where the reply owed is the headline and the check mark rides along.
      | select($owed | not)
      | (($behind[(.number | tostring)]) // null) as $bh
      # This section is the only place that says "approved" out loud, so what
      # belongs in it is: approved, green, nobody owed a word, and the only
      # thing left is a step you take yourself. GitHub reports UNKNOWN while it
      # recomputes after main moves, and a line here for something that cannot
      # merge is worse than no line - so each state is named, never assumed.
      | if .mergeStateStatus == "CLEAN" or .mergeStateStatus == "HAS_HOOKS" then
          "\(.repository.nameWithOwner)|\(.number)|kan landes"
        elif .mergeStateStatus == "BEHIND" then
          # Approved, green, and one branch update from landing. This used to
          # be shouted as "oppdater · N bak main" on the waiting list with the
          # approval dropped, which read like chore work on a pull request
          # nobody had looked at, buried under twenty parked decisions. The
          # approval is the bigger fact, so it keeps the section - and the
          # update becomes the qualifier, because the line still has to say
          # that pressing merge alone will not do it.
          "\(.repository.nameWithOwner)|\(.number)|oppdater · \($bh // "?") bak main"
        else empty end' 2>/dev/null)
  fi

  # ---- threads: discussed, not yet started --------------------------------
  # The things that fall through the cracks. Not a pull request, not a running
  # worker - a subject that was raised and parked. Without this the only record
  # of them is somewhere far up a chat log, which is no record at all.
  # Work that exists but has nobody on it. Decisions have moved up to "waiting
  # for you", where they belong, so this is only unstarted work — and it is
  # capped, because a long parked list should not out-shout the live one.
  local threads=()
  if [ -n "$fm_json" ]; then
    while IFS='|' read -r id why; do
      [ -n "$id" ] || continue
      # A task that is live above must not also appear as parked down here.
      local dup=0 prev
      for prev in ${working[@]+"${working[@]}"} ${waiting[@]+"${waiting[@]}"}; do
        case $prev in "$id "*) dup=1; break ;; esac
      done
      [ "$dup" -eq 1 ] && continue
      if [ -n "$why" ]; then threads+=("$id · $why"); else threads+=("$id"); fi
    done < <(printf '%s' "$fm_json" | jq -r '
      .backlog.records[]?
      | select(.state != "done")
      | select(.id | test("-decision-") | not)
      | select(.state == "queued" or ((.hold_kind // "") != ""))
      | "\(.id)|\(.hold_reason // "")"' 2>/dev/null)

    # The decisions the red list above deliberately left out: real questions
    # for the captain, but held behind something else, so they are queued
    # rather than owed. Named with what they are behind, because "why can I
    # not answer this yet" is the only thing he needs from them here.
    while IFS='|' read -r key blocker; do
      [ -n "$key" ] || continue
      threads+=("valg · $key · bak $blocker")
    done < <(printf '%s' "$fm_json" | jq -r '
      .backlog.records[]?
      | select(.state != "done")
      | select((.hold_kind // "") == "captain")
      | select(.id | test("-decision-"))
      | select((.unresolved_blocker_ids // []) | length > 0)
      | "\(.id | sub("^.*-decision-"; ""))|\((.unresolved_blocker_ids // [])[0] | sub("^.*-decision-"; ""))"' 2>/dev/null)
  fi

  # ---- merged recently ----------------------------------------------------
  # What actually landed, so the board shows progress and not only debt.
  # Yours are unmarked; someone else's carries their name, same rule as above.
  local merged=()
  local FM_ME
  FM_ME=$(printf '%s' "$gh_json" | jq -r '.data.viewer.login // ""' 2>/dev/null)
  if [ -n "$gh_json" ]; then
    while IFS='|' read -r num who; do
      [ -n "$num" ] || continue
      if [ "$who" = "$FM_ME" ] || [ -z "$who" ]; then
        merged+=("#$num din")
      else
        merged+=("#$num $who")
      fi
    done < <(printf '%s' "$gh_json" | jq -r --arg repo "$REPO" '
      [ (.data.mergedInvolves.nodes[]?), (.data.mergedReviewed.nodes[]?) ]
      | map(select(.number) | select(.repository.nameWithOwner == $repo))
      | unique_by(.number)
      | sort_by(.mergedAt) | reverse
      | .[]
      | "\(.number)|\(.author.login // "")"' 2>/dev/null)
  fi

  # Cap the two long-tail lists before rendering.
  local shown=${FM_PANEL_THREADS_SHOWN:-4} mshown=${FM_PANEL_MERGED_SHOWN:-5}
  if [ "${#threads[@]}" -gt "$shown" ]; then
    local extra=$(( ${#threads[@]} - shown ))
    threads=("${threads[@]:0:$shown}" "+$extra til")
  fi
  if [ "${#merged[@]}" -gt "$mshown" ]; then
    local mextra=$(( ${#merged[@]} - mshown ))
    merged=("${merged[@]:0:$mshown}" "+$mextra til")
  fi

  # Full sections first in priority order; empty ones greyed at the bottom, so
  # the board leads with what exists instead of what does not.
  local full="" empty="" blk
  emit_section() {
    # Decide by how many items were passed, not by inspecting the rendered
    # text: the bullet is preceded by a colour escape, so matching on the
    # glyph silently never fires.
    blk=$(section "$@")
    if [ "$#" -gt 5 ]; then full="$full$blk"$'\n'; else empty="$empty$blk"$'\n'; fi
  }
  # The hold is emitted only when there IS one - never as an empty header and
  # never as an "off" row. A hold that is off is not waiting for anything, and
  # a permanent line saying so would be one more thing to read past. It goes
  # first because it is the one item here that is invisible everywhere else:
  # the rest of the board is about work you would find anyway.
  if [ "${#awake[@]}" -gt 0 ]; then
    emit_section "VÅKEN" "$YEL" "maskinen sover ikke av seg selv" "○" "$inner" "${awake[@]}"
  fi
  emit_section "VENTER PÅ DEG" "$RED" "står fast, eller bare du kan svare" "●" "$inner" ${waiting[@]+"${waiting[@]}"}
  emit_section "UNDER ARBEID" "$YEL" "noen jobber med det nå" "○" "$inner" ${working[@]+"${working[@]}"}
  # The explanation changed with the section: it now also holds approved work
  # that needs one mechanical step first, so promising "kan landes" for every
  # line would be a lie on the ones that say "oppdater".
  emit_section "KLART" "$GRN" "grønn og godkjent, siste steg er ditt" "$APPROVED" "$inner" ${ready[@]+"${ready[@]}"}
  emit_section "TRÅDER" "$CYA" "i køen, ingen har startet" "·" "$inner" ${threads[@]+"${threads[@]}"}
  emit_section "MERGET siste ${MERGED_DAYS}d" "$GRN" "landet, der du var involvert" "✓" "$inner" ${merged[@]+"${merged[@]}"}
  printf '%s%s' "$full" "$empty"

  # Say so when the GitHub half is missing, rather than quietly showing
  # a board that looks calm because half its sources failed.
  if [ -z "$gh_json" ]; then
    printf '\n  %sGitHub utilgjengelig%s\n' "$CYA" "$R"
  fi

  # Same rule for the board's own source: there is a newer version of this file
  # on disk and it does not parse, so the reload refused it. Said out loud,
  # because the alternative is a stamp above that quietly stops advancing while
  # every edit appears to do nothing - which is the failure this whole
  # mechanism was built to remove.
  if [ "$SELF_BAD" -eq 1 ]; then
    printf '\n  %sfeil i tavlefila – kjører forrige versjon%s\n' "$RED" "$R"
  fi
}

# Has this file changed under us? One stat per pass and nothing else until it
# has, so the steady-state cost is a stat every LOCAL_EVERY seconds.
#
# A changed file is deliberately NOT read straight away. Two things can go
# wrong with an editor writing in place, and both leave a board that is worse
# than a board one edit behind:
#   - the file is half written, so it does not parse. Caught by bash -n.
#   - the file is half written AND cut at a statement boundary, so it parses
#     fine and would run as a board with no loop in it. bash -n cannot see
#     that, so the write also has to have finished first.
# "Finished" is two seconds of quiet, which is not a guess about how fast
# editors are: mtime has one-second resolution, so a file whose stamp is two
# whole seconds old cannot still be the one being written this second.
# Only then is control handed over, and by exec rather than by re-sourcing:
# exec swaps the whole program at once, so there is no state in which half of
# the old file and half of the new one are both live. It keeps the process id,
# the pane and its "fm-board" label, so the ~/.zshrc guard has nothing to
# notice and nothing to fight.
check_reload() {
  local cur age
  cur=$(self_mtime)
  if [ "$cur" = "$SELF_MTIME" ]; then SELF_BAD=0; return 0; fi
  # A stamp in the future is not a write in progress, so only the window
  # between "written this second" and "two seconds old" waits.
  age=$(( $(date +%s) - cur ))
  [ "$age" -ge 0 ] && [ "$age" -lt 2 ] && return 0
  if "$SELF_BASH" -n "$SELF" 2>/dev/null; then
    # Say it happened. The next frame is 15-25 seconds away because of the
    # fleet snapshot, and a board that clears itself with no word for it looks
    # exactly like one that crashed.
    printf '\n  %sny versjon – starter tavla på nytt…%s\n' "$D" "$R"
    exec "$SELF_BASH" "$SELF" ${SELF_ARGV[@]+"${SELF_ARGV[@]}"}
  fi
  # Refused. Keep drawing with the code already parsed, and keep re-checking
  # every pass: a rejection is about the bytes on disk right now, never a
  # verdict on the file, so a repair must be picked up without anyone asking.
  SELF_BAD=1
}

trap 'printf "\033[?25h"' EXIT
printf '\033[?25l'

while :; do
  [ -n "$SELF" ] && check_reload
  refresh_cache || true
  gh_json=""
  [ -f "$cache" ] && gh_json=$(cat "$cache" 2>/dev/null)
  fm_json=""
  [ -x "$snap" ] && fm_json=$("$snap" 2>/dev/null)

  out=$(render "$(width)" "$gh_json" "$fm_json")
  printf '\033[H\033[2J%s' "$out"
  sleep "$LOCAL_EVERY"
done
