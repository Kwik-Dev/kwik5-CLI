# `kwik exporter` — design note

The contract is **`SPEC.md §28`** (the CLI's side) and **`PROTOCOL.md`** in the
`kwik5-exporter` repo (the wire). This note is the reasoning that does not fit in
either, plus the things still open. Read `SPEC.md §28` first.

## The one constraint everything follows from

Kwik Exporter is a UXP plugin. UXP gives a plugin a WebSocket *client*, `fetch`
and `XHR`, and **no way to listen** — an HTTP server needs a C++ hybrid plugin.
So the panel is always the client and the CLI always initiates.

That leaves two ways to initiate: an HTTP request (needs a `network.domains`
grant for loopback, a port, a token, a discovery file, and inherits UXP's
version-dependent localhost/ATS behaviour) or **a file** (needs nothing; the
panel already has `localFileSystem: "fullAccess"`). We took the file.

This is not a compromise forced by laziness: it removes an entire class of
failure. There is no port to collide, no token to leak, no manifest permission to
get wrong, and no "it works on Photoshop 2024 but not 2025" to debug.

## Three prerequisites, reported separately

`kwik exporter status` does not answer "is it working?". It answers three
questions, because the fixes are different:

| Question | How it is known | Fix |
|---|---|---|
| Is Photoshop up? | `pgrep` / `tasklist` | `kwik exporter launch` |
| Is the panel polling? | `plugin.json` heartbeat under 30 s | open the panel |
| Is work queued or unread? | outbox / inbox counts | `--wait`, or read the result |

Collapsing these into one boolean is what makes "it didn't work" useless.
The middle row is the one users hit: the panel does not exist until it is opened
(`loadEvent: "use"`), so a fresh project is *always* "not connected" until
somebody clicks.

## Decisions worth remembering

* **The panel owns the wire contract.** `PROTOCOL.md` lives in the plugin repo
  because the plugin is the side with the constraint. The CLI mirrors it.
* **`run` is the general door.** Any verb, `--arg k=v`. A new panel capability
  should not need a CLI release; the named subcommands are only the ones worth
  typing.
* **A timeout cancels.** A blocking command removes its own command file when it
  gives up, so a panel that starts polling later cannot run an export the user was
  already told had failed.
* **Counting and deleting are different acts.** `status` only counts; the sweep
  runs in `serve` (start, then every 10 s) and once before each `send`. An
  earlier version swept inside the HTTP `status` handler and ate `wait: 0`
  commands before any panel could poll them.
* **A queued command needs a horizon.** `wait: 0` writes a deadline ten minutes
  out, not "now" — otherwise the sweep it would race deletes it immediately.
* **Refusals happen before the write.** `require_panel` on the CLI and the
  `409 no_plugin` check in the HTTP layer both run before a command file exists,
  so a refused request leaves nothing for a later panel to pick up.
* **Ids are file names, so they are validated.** `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`
  in both entry points; without it `..` climbs out of the mailbox.
* **`require_panel` refuses before writing.** Same reason in reverse: a refused
  command must never be left in the mailbox.
* **Protocol mismatch is its own error.** It is reported as a mismatch with an
  update hint, not as "not connected" — the exit code is the same (12) but the
  message is the whole point.
* **`export` does not default its outputs.** The panel's own Publish popup does
  not default either; guessing would silently publish the wrong thing.
* **The HTTP layer is optional and separate.** `serve` is for tools and agents,
  not for the panel. `test/http/exporter/` documents it.
* **Photoshop is optional too.** Only the panel must run. The CLI reports, never
  requires — a book can be built on a machine without Photoshop at all.

## Open / next

* **`kwik new` does not create the mailbox**, and `.kwik/exporter/` is not in the
  project manifest's ignore list, so a first export leaves an untracked dir.
* **A verb longer than 30 s makes the panel look disconnected.** The panel is one
  JS thread, so the heartbeat stops while a verb runs; a second blocking command
  then fails `require_panel` with exit 12 although the panel is alive and working.
  `--wait 0` queues without needing a heartbeat, which is the workaround. A real
  fix means treating an unexpired outbox entry as liveness, which is a
  PROTOCOL.md change (recorded there).
* **The plugin side is written, but only partly wired.** `src/exporter/` in
  `kwik5-exporter` (branch `feat/mailbox-client`) resolves the project root, polls
  the outbox, writes results and keeps the heartbeat. All twenty verbs act: the
  three `groups.*` verbs the first cut wrongly called unimplementable, and
  `project.new` / `book.new` / `book.select`, which needed the panel's own code to
  cooperate (see below). The catalog still lists exactly those twenty because
  the catalog is the contract. No `network.domains` change was needed after all.
* **Verified against a real Photoshop, 2026-10-06** (Photoshop 2026 on macOS, the
  panel loaded from `dist/` through the Adobe UXP Developer Tool). The panel's
  client polled a project, wrote a valid `plugin.json` (`protocol: 1`,
  `plugin: "0.1.0"`) and executed a command. Driving it from the CLI on a scratch
  project:

  | Command | Result |
  |---|---|
  | `kwik exporter status` | exit 0 — "Photoshop is running (Adobe Photoshop 2026)", "exporter panel connected (plugin 0.1.0, heartbeat 0s ago)" |
  | `kwik exporter ping` | exit 0, "pong" — a full blocking round trip |
  | `run project.status` / `psd.scan` / `history.list` | `done`, 390–500 ms each |
  | `export page01 --images` | exit 3, "no psdFolder and bookFolder in …" |
  | `run groups.unmerge --arg groups=x` | exit 3 — and *not* "does not implement", which is what proves the verb is actually wired |
  | `run safeArea.create` / `validate.layers` | exit 3 with Photoshop's own error (no document open) |

  That run found three defects, all since fixed: the heartbeat reported an empty
  Photoshop version (the DOM has no `app.version`), `kwik exporter status` printed
  that empty value as if it were one, and — the real one — `--json` printed
  `"psds": {}` where the wire said `"psds": []`, because Lua cannot tell an empty
  array from an empty table. The result now carries its own JSON text and `--json`
  prints that.

* **A real export, 2026-10-06** — `kwik exporter export page1 --images --code`
  against a copy of the `snowMan` book. `project.open` resolved the book and both
  psd files, and the export produced **86 real files**: `models/page1/*.json`
  (13), `components/page2/**/*.lua` including `*_properties.lua`, 34 PNGs under
  `assets/images/page2/` at 1x/2x/4x, and a rewritten `index.lua`. Two queue
  rules were confirmed at the same time: a verb is never run twice over (a second
  `ping` issued mid-export failed with exit 12 rather than interleaving), and a
  timed-out command **cancels itself** — that ping's file was gone from the
  outbox, so nothing was left for a later panel to run.

  The run did not post a result: output stopped after the first minute while
  `page1.psd` stayed open, with the heartbeat still fresh (`at` advancing), which
  means Photoshop was awaiting a modal dialog rather than the panel being stuck.
  The interrupted CLI did no harm — the result is collectable by id whenever it
  lands (`kwik exporter result <id>`), which is what the async path is for.
* **A complete export, 2026-10-06** — `export cabin --images --code` on a copy of
  the `TheLastSpark` book, queued with `--wait 0` and collected with
  `kwik exporter result`: **exit 0**, `ok: true`, `status: "done"`,
  `log: ["1 files are published in 30.231sec"]`, `data.pages: ["cabin"]`.

  | | |
  |---|---|
  | files produced | 163 — 33 `models/`, 32 `components/`, 98 `assets/images/cabin/` |
  | reference files missing from it | **0** |
  | files differing from the reference | **0** |
  | `cabin.lua`, `index.lua` | byte-identical |
  | files it adds | 103, all images — the reference's `assets/images/*` folders are empty |

  It also found a bug in the panel that had nothing to do with the mailbox:
  `publishSelectionsHandler` closed the exported document from *outside* its
  `executeAsModal` scope, so current Photoshop rejected the close with
  "saveDocumentSelection may modify the state of Photoshop", and the handler's
  catch-all turned that into a `"Error in publish all"` toast **after a
  successful publish**. That is why the first attempt returned exit 3 with the
  work already done and byte-perfect on disk. Fixed in `fix/close-without-modal`
  (commit `xvx`); the panel's own Publish button was affected too.

* **Two handlers had to change for the CLI to reach them.** `newProjectHandler`
  and `newBookHandler` ended in `alert("Done")` — a modal a command cannot
  dismiss — so they take `{ notify: false }` now. `book.select` and `psd.scan`
  take a path instead of opening the panel's native picker, and set the working
  folders the way the panel's Open button and History tab do. The panel's own
  behaviour is unchanged: it still alerts, and still opens pickers.
* **`--arg k=v` is a string; `--arg k:=<json>` is a real value.** The `:=` form is
  the only way to send a boolean, a number or an array: `--arg selectionOnly=false`
  transmits the string `"false"`, which is truthy in the panel's JS, and an array
  cannot be expressed as a string at all. The catalog knows each argument's type,
  so using `=` for something that is not a string warns rather than passing
  silently. The named subcommands always build real types.
* **The panel holds the root, and that is now remembered.** The panel's chosen
  folder and `project.open` are separate things, and a plugin reload used to
  revert to the panel's folder — so a command queued under a root the panel had
  left was never seen. That cost real time to diagnose. The client now remembers
  the root it last polled, including one set by `project.open`, and resumes from
  it in `plugin.create()` and `PanelController.show()`, so a reload no longer
  undoes where you were working.

  The panel's folder picker and `project.open` still name different things, and
  **whichever runs last wins after a reload**: `plugin.create()` resumes the
  remembered root, and if the panel re-mounts, its own chosen folder takes over.
  That is deliberate, not a bug to fix: the picker is the user's own selection and
  the panel must stay the source of truth for what it displays, so `project.open`
  is a session move rather than a preference. The practical rule is simple —
  **keep the panel on the root you want to work on**, or issue `project.open`
  again after a reload. The remembered root exists for the case where the panel is
  not shown at all, which is the case that used to leave the plugin silently doing
  nothing.
* **Not exercised:** the standalone `export.code` and `export.images` verbs, and
  `serve`'s HTTP endpoints against a live panel. The full `export.selections` path
  was exercised against a real book, so the pipeline they share is covered; the
  thinner verbs are not. A real export took ~30 s per page here, which is the
  number to read the `--wait 120` default against.
* **`kwik new` does not seed the mailbox.** Not needed (the CLI creates it on
  first write), but `.kwik/exporter/` is not gitignored in the project manifest
  yet, so a first export leaves an untracked directory.
* **The `.http` reference is documentation, not CI.** `test/http/exporter/run.sh`
  starts the stub from the plugin repo; nothing runs it automatically.
* **`--transport file` is not a flag.** The mailbox is the only transport, so
  there is nothing to choose; `PROTOCOL.md` §9 keeps the seam if that changes.
* **`project` is the raw `--project` value**, so `/exporter/health` answers `"."`
  for the documented usage. The CLI has no absolute-path primitive; absolutising
  in `serve` would fix the API without changing anything else.
* **Photoshop detection is best-effort.** The Windows `tasklist` parse keys on the
  English "no tasks" string, so a localized Windows reports Photoshop as always
  running, and `pgrep -f` treats the needle as a regex. Low impact: the panel
  heartbeat, not this check, is the real availability signal.
* **`queue.completed` is per server session** on both the CLI and the stub: it
  counts results that server consumed, not all time.
* **Recording/exports cannot be tested in CI**, so `host/exporter_test.go` and
  `test/internal/exporter/` play the panel with file I/O rather than driving one.
  Anything Photoshop-specific is manual.
