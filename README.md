# herdr-sidebar

A calm status board for a narrow right-hand [Herdr](https://herdr.dev) pane.

It answers one question at a glance: **what is waiting for you.**

---

> **If you are a coding agent and someone just pasted this repository at you:**
> clone it, `cd` into it, run `./install.sh`, and follow what it prints. The full
> procedure — including the two printed lines that decide whether the board will
> actually work, and what to do when you cannot start it yourself — is in
> [CLAUDE.md](CLAUDE.md). Read that before doing anything else.

---

## Install

```sh
git clone https://github.com/Edvardunsvag/herdr-sidebar.git ~/herdr-sidebar
cd ~/herdr-sidebar
./install.sh
```

The installer copies `fm-status-panel.sh` and `fm-panel.sh` into `~/.local/bin`
and appends a small guard to `~/.zshrc`. Run it inside a Herdr pane and it starts
the board for you as well.

It needs `herdr` (from [herdr.dev](https://herdr.dev)), `jq`, and `gh` logged in.
If any of those is missing it changes nothing and names what to fix.

Flags: `--repo owner/name` pins which repository the board covers, `--no-start`
installs without starting anything.

## Run

From a Herdr pane, standing in the directory the board should follow:

```sh
fm-panel.sh
```

That splits a right-hand pane, labels it `fm-board`, and starts the board in it.

- `fm-panel.sh --restart` reloads the board after you edit it.
- The board also notices when its own file changes and restarts itself in
  place, so an ordinary edit needs no restart.

The `~/.zshrc` guard is what brings the board back by itself after Herdr
restarts: Herdr restores a pane's split, cwd and label, but not the command that
was running in it, so the pane's own label `fm-board` is what starts it again.

## What it reads

Two sources, and it never writes anything:

- your open pull requests and the reviews requested of you, from GitHub
- a fleet snapshot, when the directory it runs in belongs to a firstmate home

The fleet half is optional. Without it the board shows the pull-request half.

GitHub is polled at most once every 90 seconds and cached in between, so the
board stays cheap to leave running all day.

## Which repository it covers

The board covers **one** repository, on purpose. Work in any other repository is
deliberately invisible rather than quietly mixed in.

It resolves that repository in this order:

1. `FM_PANEL_REPO`, if set — e.g. `export FM_PANEL_REPO=owner/name`
2. the project registry of the firstmate home the pane's directory belongs to

If neither yields exactly one answer, the board says it has no repository rather
than guessing. A board headed with the wrong project name is exactly the mistake
that rule exists to prevent.

## Settings

All optional, all environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `FM_PANEL_REPO` | from the registry | which repository the board covers |
| `FM_HOME` | from the pane's directory | which firstmate home to read |
| `FM_PANEL_LOCAL_EVERY` | `5` | seconds between local refreshes |
| `FM_PANEL_GH_EVERY` | `90` | seconds between GitHub polls |
| `FM_PANEL_STALE_DAYS` | `7` | days before an untouched PR counts as stuck |
| `FM_PANEL_MERGED_DAYS` | `7` | how far back "merged recently" looks |
| `FM_PANEL_LABEL` | `fm-board` | the pane label the shell guard looks for |

## How it decides what is waiting for you

A pull request is routed by **who spoke last**, not by who was asked. Submitted
reviews, review-thread comments and plain conversation comments all count as
speech; bots do not. An approval is speech too — the one kind that does not ask
for an answer, because it hands you the merge button.

An approval survives whatever else is true of the branch. A pull request that is
approved, green and two commits behind main belongs under "ready", not buried in
a chore list.
