#!/usr/bin/env bash
# Install the status board into ~/.local/bin and wire up the Herdr pane guard.
#
# Usage:
#   ./install.sh                 install, then start the board if we are inside Herdr
#   ./install.sh --repo o/n      also pin which repository the board covers
#   ./install.sh --no-start      install only, never start anything
#
# Safe to re-run. It overwrites the two scripts, appends the shell guard only
# once, and never edits a line it did not write.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
bin=$HOME/.local/bin
rc=${ZDOTDIR:-$HOME}/.zshrc
repo=
start=1

while [ $# -gt 0 ]; do
  case $1 in
    --repo) repo=${2:-}; [ -n "$repo" ] || { echo "install: --repo needs owner/name" >&2; exit 2; }; shift 2 ;;
    --repo=*) repo=${1#--repo=}; shift ;;
    --no-start) start=0; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "install: unknown argument: $1" >&2; exit 2 ;;
  esac
done

# --- prerequisites ----------------------------------------------------------
# Named one by one with where each comes from, because "missing dependency" is
# the failure most likely to be read as "the board is broken".
missing=0
need() {
  command -v "$1" >/dev/null 2>&1 && return 0
  echo "MISSING: $1 - $2" >&2
  missing=1
}
need herdr "the terminal workspace manager the board runs inside; install from https://herdr.dev"
need jq    "brew install jq"
need gh    "brew install gh"
[ "$missing" -eq 0 ] || { echo "install: nothing was changed. Install the above, then run this again." >&2; exit 1; }

if ! gh auth status >/dev/null 2>&1; then
  echo "MISSING: gh is installed but not logged in - run: gh auth login" >&2
  echo "install: nothing was changed. Log in, then run this again." >&2
  exit 1
fi

# --- the two scripts --------------------------------------------------------
mkdir -p "$bin"
install -m755 "$here/fm-status-panel.sh" "$here/fm-panel.sh" "$bin/"
echo "installed: $bin/fm-status-panel.sh"
echo "installed: $bin/fm-panel.sh"

# --- shell guard ------------------------------------------------------------
# Herdr restores a pane's split, cwd and label across a restart, but not the
# command that was running in it. The pane's own label is what brings the board
# back, and this guard is what reads that label.
if grep -q 'fm-board' "$rc" 2>/dev/null; then
  echo "shell guard: already in $rc - left alone"
else
  printf '\n' >> "$rc"
  cat "$here/zshrc-fm-board.snippet" >> "$rc"
  echo "shell guard: appended to $rc"
fi

case ":$PATH:" in
  *":$bin:"*) ;;
  *) echo "PATH: $bin is not on your PATH - add  export PATH=\"\$HOME/.local/bin:\$PATH\"  to $rc" ;;
esac

# --- which repository the board covers --------------------------------------
# The board covers one repository on purpose. It finds it from a firstmate home
# when there is one; otherwise it must be told, and it says so rather than
# guessing.
if [ -n "$repo" ]; then
  if grep -q 'FM_PANEL_REPO' "$rc" 2>/dev/null; then
    echo "repository: FM_PANEL_REPO already set in $rc - left alone, wanted $repo"
  else
    printf '\nexport FM_PANEL_REPO=%s\n' "$repo" >> "$rc"
    export FM_PANEL_REPO=$repo
    echo "repository: pinned to $repo in $rc"
  fi
elif [ -x "$HOME/firstmate/bin/fm-fleet-snapshot.sh" ]; then
  # Deliberately not testing $PWD: the board reads the home from the pane it
  # runs in, later, not from wherever the installer happened to be run.
  echo "repository: a firstmate home is at ~/firstmate - the board reads it when"
  echo "            the pane stands inside it. Standing anywhere else, pin the"
  echo "            repository:  ./install.sh --repo owner/name"
else
  echo "repository: NOT SET. No firstmate home at ~/firstmate, so the board has"
  echo "            nothing to name. Re-run as:  ./install.sh --repo owner/name"
fi

# --- start it, when we can --------------------------------------------------
echo
if [ "$start" -eq 0 ]; then
  echo "Next: from a Herdr pane, run  fm-panel.sh"
elif [ -n "${HERDR_ENV:-}" ]; then
  echo "Inside Herdr - starting the board in a right-hand pane."
  "$bin/fm-panel.sh"
else
  echo "Not inside Herdr, so the board cannot be started from here."
  echo "Next: open Herdr, cd to the directory the board should follow, run  fm-panel.sh"
fi
