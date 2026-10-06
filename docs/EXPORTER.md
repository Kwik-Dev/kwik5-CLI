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

* **The plugin side is not written.** `src/exporter/` needs: resolve the project
  root (persisted folder token, else scan for `.kwik/project.json`), poll the
  outbox, execute, write the result, delete the command, rewrite the heartbeat.
  Nothing here needs a `network.domains` change.
* **`kwik new` does not seed the mailbox.** Not needed (the CLI creates it on
  first write), but `.kwik/exporter/` is not gitignored in the project manifest
  yet, so a first export leaves an untracked directory.
* **The `.http` reference is documentation, not CI.** `test/http/exporter/run.sh`
  starts the stub from the plugin repo; nothing runs it automatically.
* **`--transport file` is not a flag.** The mailbox is the only transport, so
  there is nothing to choose; `PROTOCOL.md` §9 keeps the seam if that changes.
* **Recording/exports cannot be tested in CI**, so `host/exporter_test.go` and
  `test/internal/exporter/` play the panel with file I/O rather than driving one.
  Anything Photoshop-specific is manual.
