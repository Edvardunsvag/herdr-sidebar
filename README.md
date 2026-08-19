# herdr-sidebar

A calm status board for a narrow right-hand [Herdr](https://github.com/) pane.

It answers one question at a glance: **what is waiting for you.**

The board reads three sources and never writes anything:

- your open pull requests and the reviews requested of you, from GitHub
- a fleet snapshot, when the directory it runs in belongs to a firstmate home
- whether the Mac is currently being held awake, if something is holding it

It polls GitHub at most once every 90 seconds and caches in between, so it stays
cheap to leave running all day.

## Requirements

- `herdr`
- `jq`
- `gh`, logged in (`gh auth status`)

The fleet half is optional. Without it the board simply shows the pull-request
half.

The sleep hold is optional too. It is read from the state a separate `wake`
command leaves in `${XDG_CACHE_HOME:-~/.cache}/wake` — a pid and a deadline —
and it counts only while that pid is still a live `caffeinate`, so a recycled
pid or a leftover file never reads as a hold. Nothing installs or requires
`wake`; without it the board shows nothing for it and carries on.

## Install

```sh
git clone https://github.com/Edvardunsvag/herdr-sidebar.git
cd herdr-sidebar
./install.sh
```

That copies `fm-status-panel.sh` and `fm-panel.sh` into `~/.local/bin` and
appends a small guard to `~/.zshrc`. The guard is what brings the board back by
itself after Herdr restarts: Herdr restores a pane's split, cwd and label, but
not the command that was running in it, so the pane's own label `fm-board` is
what starts the board again.

Make sure `~/.local/bin` is on your `PATH`.

## Run

From a Herdr pane, standing in the directory the board should follow:

```sh
fm-panel.sh
```

That splits a right-hand pane, labels it `fm-board`, and starts the board in it.

- `fm-panel.sh --restart` reloads the board after you edit it.
- The board also notices when its own file changes and restarts itself in
  place, so an ordinary edit needs no restart.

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

## When the Mac is held awake

A machine held awake is easy to forget, because nothing on screen says so. When
a hold is on, the board says it in one line at the top, with how much is left or
that there is no limit. When there is no hold the board says nothing at all —
no header, no "off" row. A hold that is off is not waiting for anything.

## How it decides what is waiting for you

A pull request is routed by **who spoke last**, not by who was asked. Submitted
reviews, review-thread comments and plain conversation comments all count as
speech; bots do not. An approval is speech too — the one kind that does not ask
for an answer, because it hands you the merge button.

An approval survives whatever else is true of the branch. A pull request that is
approved, green and two commits behind main belongs under "ready", not buried in
a chore list.
