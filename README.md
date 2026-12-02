# open-aiq/.github

The shared bits for every Open AIQ repository: the issue forms, the
workflow that puts new issues on the roadmap board, and the one script for
creating and changing planned work.

## How work is tracked

The [roadmap board](https://github.com/orgs/open-aiq/projects/1) is the
plan. Every open issue in the public repos sits on it with three fields:

- **Status:** Triage → Todo → In Progress → Done. Triage means nobody has
  looked at it yet.
- **Phase:** 1 First device for devs, 2 Ready for makers, 3 Ready for
  everyone, or Later.
- **Area:** Hardware, Firmware, Backend, Web, App, Design or Ops.

Big pieces of work are top-level **goals**. Their steps are sub-issues, even
when the steps live in other repos. The
[docs status page](https://docs.air-iq.net/project-status/) shows each
phase's goals and how far along they are.

The board's Phase field is the source of truth. `make board:sync`, which
runs every hour, copies it to the `phase:N` labels that the docs read.

## Creating and changing work

From this folder:

```sh
make board:add repo=docs title="Explain the status LED colours" \
  phase=2 area=Design parent=docs#6
make board:set ref=device#25 status="In Progress"
make board:audit
```

`board:add` creates the issue, puts it on the board, sets Status, Phase and
Area, links the parent and adds the phase label, all in one go. Please use
it (and `board:set`) instead of creating or editing issues by hand, so
nothing ends up off the board. Closing an issue from a pull request with
`Fixes open-aiq/<repo>#N` is fine.

You need `gh` signed in with the `project` and `repo` scopes, and `jq`.

## Issues from anyone

The forms in `ISSUE_TEMPLATE/` apply to every repo here that doesn't have
its own. Each new issue gets the `triage` label and lands on the board in
Triage. Someone from outside the org gets a short thank-you.

Once a week I go through Triage:

- **Real work:** give it a phase and an area, put it under a goal, and move
  it to Todo.
- **Already fixed or a duplicate:** link the other issue and close it
  kindly.
- **A good idea, not now:** Phase Later.
- **A question:** answer it and close it.

## Keeping it honest

`board-audit.yml` runs every day at 02:30 UTC. It syncs the labels, then
updates the pinned **Board health** issue. The issue lists anything off
the board, items missing a field, closed issues that aren't Done, and
Triage items older than two weeks.

## Setup

- `BOARD_TOKEN`: an org secret, visible to public repos. It's a
  fine-grained token for the `open-aiq` org with Projects read/write and,
  on all repos, Issues read/write.
- Every repo has a `.github/workflows/board.yml` that calls
  `add-to-board.yml` here.
- The board's built-in "Item added to project" workflow sets Status to
  Triage.
- `make labels:sync` keeps the `triage` and `phase:*` labels the same
  everywhere.
