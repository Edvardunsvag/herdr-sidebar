# Setting this up

You are a coding agent and someone has pointed you at this repository. They want
the status board running on this machine. Do the whole job; do not stop at
explaining it.

## Steps

1. **Clone it, unless you already have.**

   ```sh
   git clone https://github.com/Edvardunsvag/herdr-sidebar.git ~/herdr-sidebar
   cd ~/herdr-sidebar
   ```

   Any directory is fine. The clone is not the install; it is only where the
   installer lives.

2. **Run the installer.**

   ```sh
   ./install.sh
   ```

   It refuses, without changing anything, when `herdr`, `jq` or `gh` is missing
   or `gh` is not logged in, and it names exactly what to fix. Fix that and run
   it again rather than working around it.

3. **Read what it printed.** Two lines decide whether the board will work:

   - `repository: NOT SET` means there is no firstmate home here, so the board
     has no project to report on. Ask the user which repository the board should
     cover, then re-run `./install.sh --repo owner/name`. Do not guess a
     repository.
   - `PATH:` means `~/.local/bin` is not on the PATH. Fix that before telling
     the user it is done.

4. **Starting it.** If you are running inside Herdr, the installer already
   started the board in a right-hand pane and you are finished. If you are not,
   you cannot start it — say so plainly and tell the user to open Herdr, cd to
   the directory the board should follow, and run `fm-panel.sh`.

## What you may change

The installer writes to `~/.local/bin` and appends to `~/.zshrc`. That is
expected — say what you are doing, do it, and move on. It appends only; it never
rewrites an existing line, and re-running it is safe.

Do not edit `fm-status-panel.sh` or `fm-panel.sh` as part of setting this up.
They are the product, not scaffolding.

## When you report back

Say whether the board is running or not, and if not, name the one thing standing
in the way. "Installed" is not the same as "running", and the difference matters
here: the board is a pane, and a pane needs Herdr.
