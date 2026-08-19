#!/usr/bin/env bash
# Put the status board back in a right-hand Herdr pane.
#
# Herdr remembers the split across a restart but not what was running in it,
# so this is the one command that restores the board. Safe to run twice: if the
# board is already up somewhere it says so and changes nothing, and it never
# takes over a pane that has real work in it.
#
# It also labels the pane it uses. A labelled pane restarts the board by itself
# from the guard at the bottom of ~/.zshrc, so after one run in a given space
# the board comes back on its own - after a Herdr restart and after a reboot.
# Run this by hand only the first time in a new space.
set -u

PANEL=${FM_PANEL_CMD:-$HOME/.local/bin/fm-status-panel.sh}
RATIO=${FM_PANEL_RATIO:-0.22}
# The pane label the ~/.zshrc guard looks for. Change both or neither.
BOARD_LABEL=${FM_PANEL_LABEL:-fm-board}

command -v herdr >/dev/null 2>&1 || { echo "fm-panel: herdr kreves" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "fm-panel: jq kreves" >&2; exit 1; }
[ -x "$PANEL" ] || { echo "fm-panel: finner ikke $PANEL" >&2; exit 1; }

panes_json=$(herdr pane list 2>/dev/null) || { echo "fm-panel: får ikke kontakt med herdr" >&2; exit 1; }

# Is the board actually RUNNING in this pane?
#
# This used to be asked of the pane's whole process listing as text: if the
# board's path appeared anywhere in it, the pane was a board. Anything that
# merely MENTIONS the path answered yes - an agent whose instructions name the
# file, an editor with it open - and --restart then took over that pane and
# killed the process in it. That has happened, to a working agent whose
# instructions listed the file as do-not-touch.
#
# So ask about the program rather than about the text. A board is a foreground
# process whose own executable is a shell and whose first argument is exactly
# this file: "bash /path/to/the/board". Nothing else looks like that. A command
# line that merely quotes the path carries it as a later argument, or buried
# inside one, and no longer matches. Same rule, and the same two fields, as the
# idle-pane test further down - which has always read the process itself.
pane_runs_board() {
  local n
  n=$(herdr pane process-info --pane "$1" 2>/dev/null | jq -r --arg p "$PANEL" '
    [ .result.process_info.foreground_processes[]?
      | select((.argv[1]? // "") == $p)
      | ((.argv[0]? // "") | sub("^.*/"; "")) as $exe
      | select($exe == "bash" or $exe == "sh" or $exe == "zsh") ]
    | length' 2>/dev/null) || return 1
  case ${n:-0} in ''|*[!0-9]*) return 1 ;; esac
  [ "$n" -gt 0 ]
}

# The same question, answered with the process ids instead of a count, for the
# one caller that needs to end those processes rather than merely detect them.
pane_board_pids() {
  herdr pane process-info --pane "$1" 2>/dev/null | jq -r --arg p "$PANEL" '
    .result.process_info.foreground_processes[]?
    | select((.argv[1]? // "") == $p)
    | ((.argv[0]? // "") | sub("^.*/"; "")) as $exe
    | select($exe == "bash" or $exe == "sh" or $exe == "zsh")
    | .pid' 2>/dev/null
}

# Already running? Leave it alone — unless asked to restart, which is what you
# want after editing the board: a running instance keeps rendering the code it
# parsed at launch, so an edit looks like it did nothing.
restart=0
case ${1:-} in --restart|-r) restart=1 ;; esac

# On restart, reuse the pane the board was already in. Letting the normal
# pane-selection run instead splits a fresh one every time, because the pane
# just vacated still holds a dying process and fails the idle test.
reuse=""
while read -r id; do
  [ -n "$id" ] || continue
  if pane_runs_board "$id"; then
    if [ "$restart" -eq 0 ]; then
      echo "panelet kjører allerede i $id (bruk --restart for å laste endringer)"
      exit 0
    fi
    reuse=$id
    echo "stopper kjørende panel i $id"
  fi
done < <(printf '%s' "$panes_json" | jq -r '.result.panes[]?.pane_id')

cur_json=$(herdr pane current 2>/dev/null)
cur=$(printf '%s' "$cur_json" | jq -r '.result.pane.pane_id')
tab=$(printf '%s' "$cur_json" | jq -r '.result.pane.tab_id')

# Reuse a sibling pane only when it is a bare idle shell. Anything with an
# agent, or with a foreground process that is not a shell, is real work.
target="$reuse"
if [ -z "$target" ]; then
while read -r id; do
  [ -n "$id" ] || continue
  info=$(herdr pane process-info --pane "$id" 2>/dev/null) || continue
  busy=$(printf '%s' "$info" | jq -r '
    [.result.process_info.foreground_processes[]?.name]
    | map(select(. != "zsh" and . != "bash" and . != "sh" and . != "login"))
    | length')
  [ "$busy" = "0" ] || continue
  target=$id
  break
done < <(printf '%s' "$panes_json" | jq -r --arg t "$tab" --arg c "$cur" '
  .result.panes[]? | select(.tab_id == $t and .pane_id != $c and (.agent // "") == "") | .pane_id')
fi

if [ -z "$target" ]; then
  target=$(herdr pane split --current --direction right --ratio "$RATIO" --no-focus 2>/dev/null \
    | jq -r '.result.pane.pane_id')
fi

[ -n "$target" ] && [ "$target" != "null" ] || { echo "fm-panel: fikk ingen rute å bruke" >&2; exit 1; }

# Label the pane so it can restart the board on its own. Herdr keeps a pane's
# label across a restart but not the command that ran in it, and a restored pane
# is a login shell - the guard at the bottom of ~/.zshrc reads this label and
# starts the board again. Set it before the run so a retry still leaves it named.
herdr pane rename "$target" "$BOARD_LABEL" >/dev/null 2>&1 \
  || echo "fm-panel: klarte ikke å gi ruta navnet $BOARD_LABEL - tavla starter ikke av seg selv etter omstart" >&2

# Two boards writing to the same pane alternate frames, and the older one keeps
# repainting output from before the last edit - which reads as "my change did
# nothing" rather than as a duplicate process. Leave exactly one.
#
# Only in THIS Herdr session, though. This used to sweep the whole machine with
# pgrep, which was correct while one board existed and became destructive the
# moment a second firstmate home had one: starting the board for one project
# killed the other project's board, in another session, in another window. That
# happened twice within minutes of the second board existing.
#
# The panes listed above are this session's and no other's, so asking each of
# them is the scope. A board whose pane has since closed is not reached and
# keeps running - it paints into nothing and costs a poll, which is a far
# smaller wrong than reaching into a session this command was never pointed at.
while read -r pane; do
  [ -n "$pane" ] || continue
  while read -r stray; do
    [ -n "$stray" ] || continue
    kill "$stray" 2>/dev/null
  done < <(pane_board_pids "$pane")
done < <(printf '%s' "$panes_json" | jq -r '.result.panes[]?.pane_id')
sleep 2

# A pane whose previous occupant is still exiting swallows the first keystroke
# of whatever is typed next, which starts a mangled command instead. Give the
# shell a moment, then confirm the board is actually running before saying so.
sleep 3
attempt=0
while [ "$attempt" -lt 2 ]; do
  attempt=$((attempt + 1))
  herdr pane run "$target" "$PANEL" >/dev/null 2>&1
  sleep 3
  if pane_runs_board "$target"; then
    echo "panelet startet i $target"
    exit 0
  fi
done

echo "fm-panel: fikk ikke startet panelet i $target" >&2
exit 1
