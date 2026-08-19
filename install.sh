#!/usr/bin/env bash
# Install the status board into ~/.local/bin and wire up the Herdr pane guard.
# Safe to re-run: it overwrites the two scripts and appends the shell guard only
# once.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
bin=$HOME/.local/bin
zshrc=$HOME/.zshrc

missing=
for tool in herdr jq gh; do
  command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [ -n "$missing" ]; then
  echo "install: missing required tools:$missing" >&2
  echo "install: install them first, then run this again." >&2
  exit 1
fi

mkdir -p "$bin"
install -m755 "$here/fm-status-panel.sh" "$here/fm-panel.sh" "$bin/"
echo "installed: $bin/fm-status-panel.sh"
echo "installed: $bin/fm-panel.sh"

if grep -q 'fm-board' "$zshrc" 2>/dev/null; then
  echo "shell guard: already present in $zshrc - left alone"
else
  printf '\n' >> "$zshrc"
  cat "$here/zshrc-fm-board.snippet" >> "$zshrc"
  echo "shell guard: appended to $zshrc"
fi

case ":$PATH:" in
  *":$bin:"*) ;;
  *) echo "note: $bin is not on your PATH - add it in $zshrc" ;;
esac

echo
echo "Next: open a Herdr pane, cd to the directory the board should follow,"
echo "then run  fm-panel.sh"
