# Testing `kwik exporter` against Photoshop — manual procedure

Everything else about the exporter is covered by tests that run anywhere: the
CLI's mailbox mechanics and the panel's protocol logic both run headless. **The
round trip through a real Photoshop does not**, because CI cannot open a panel in
a GUI application. This is how to do that step by hand, and what to write down.

It is the last open item in SPEC §28 / the exporter goal: nothing else about the
feature is unverified.

## 0. What must be true first

```bash
cd ~/GitHub/kwik5-exporter
bun install
./copy_photoshop.sh && ./copy_solar2d.sh   # only if plugin/kwik/base-proj/ is missing
bun run build                              # → dist/
bun run test:exporter                      # 19 tests, no Photoshop needed
```

Check the build actually contains the client before loading it — this is the
one-command version of the warning below:

```bash
grep -c "/.kwik/exporter" dist/main.js    # must be >= 1
grep -c "exporter: this build cannot answer" dist/main.js   # must be 1
```

If either is 0 you are about to load a panel that cannot poll, and every command
will time out with no explanation. `dist/manifest.json` should read
`com.kwiksher.kwik5.exporter 0.1.0` with `loadEvent: "use"` and — this is the
design working — **no `http://localhost` in `requiredPermissions.network`**: the
mailbox needs no network permission at all (PROTOCOL.md §1.1).

**Do not install the `.ccx` at the repo root.** It is dated 2026-07-10 and
predates `src/exporter/` entirely — it has no mailbox client, so the panel would
never poll and every command would time out. Same warning for
`kwik update --exporter`: that downloads the *published* bundle, which will not
contain this work until the branch ships. Install what you just built.

## 1. Load the panel into Photoshop

Development path (preferred — it reloads on rebuild):

1. Open **Adobe UXP Developer Tools**.
2. **Add Plugin** → select `~/GitHub/kwik5-exporter/dist/manifest.json`.
3. **Load**. It should appear as *Kwik Exporter* with no errors in the console.

Release-shaped path, if you want to test what a user gets: use UDT's **Package**
action to produce a `.ccx` from `dist/`, then double-click it to install.

Photoshop 2026 is installed at `/Applications/Adobe Photoshop 2026/`, which is
where `kwik exporter launch` looks.

## 2. Open the panel on a project

In Photoshop: **Plugins ▸ Kwik Exporter**, then **Settings ▸ Select Folder** and
pick a kwik project root (the directory holding `.kwik/project.json`). This is
what starts the client — the panel exists only while it is open
(`loadEvent: "use"`), which is the whole reason "connected" means "the heartbeat
is recent".

From the terminal, in that project:

```bash
kwik exporter status
```

Expect: **Photoshop is running**, **exporter panel connected** with a heartbeat
age of 0–1 s, and a mailbox line. If the panel row says "not connected", the
panel is not polling — check the UDT console for `exporter: cannot start`.

## 3. The round trip

```bash
kwik exporter ping                          # exit 0, "the panel answered"
kwik exporter run project.open --arg root="$PWD"
kwik exporter run psd.scan --arg folder="$PWD/Photoshop/book01"
kwik exporter export page01 --images --code
kwik exporter status                        # queue back to 0 waiting / 0 unread
```

`project.open` must come first: a command carries no panel state, so the session
(it resolves the book and both folders from the root) is what the export verbs
need. An export verb run without it fails with "run project.open first" rather
than hanging — check that message reads that way.

## 4. The failure paths, which matter more than the happy one

| Do this | Expect |
|---|---|
| Close the Kwik Exporter panel, then `kwik exporter status` | Photoshop running, panel **not** connected (heartbeat age grows past 30 s) |
| …then `kwik exporter ping` | exit **12**, "the exporter panel is not polling", nothing left in `outbox/` |
| `kwik exporter run simulator.load` (no `--arg path`) | exit **1**, a usage error — the CLI refuses before writing |
| `kwik exporter run groups.unmerge --arg groups=x` | exit **3**, a result saying the panel does not implement it yet |
| `kwik exporter run project.open --arg root=/nope` | exit **3** with the panel's own message, not a timeout |
| Open a second project folder from the panel | the old loop stops; `status` follows the new root |
| `ls .kwik/exporter/` after a completed command | `outbox/` and `inbox/` both empty — results are reaped, commands removed |
| Start a long export, then `kwik exporter status` **while it runs** | heartbeat age climbs past 30 s and the panel reads as disconnected. **This is expected** (one JS thread cannot beat during a verb); check that a second command with `--wait 0` is still accepted |
| `cat .kwik/exporter/plugin.json` repeatedly during an export | the file must always exist — never absent, never half-written. A gap means the atomic write regressed to delete-then-rename |
| Run a second command while an export is in flight | exit 12 after `--wait`; the second command's file is removed from `outbox/` (a timeout cancels its own command), and the first keeps running |
| An export stops producing files and no result appears | look at Photoshop: the panel's thread is idle-and-awaiting, so the heartbeat stays **fresh** and a modal dialog looks exactly like a hang from the CLI's side. Dismiss it and the result lands. The interrupted CLI has lost nothing — `kwik exporter result <id>` still reads the answer |

**Where an export stalls, if it does.** The live run stopped right after the
images were written, with the psd still open. That is precisely where
`publishSelectionsHandler` finishes its work and calls
`app.activeDocument.closeWithoutSaving()` — so the usual cause is Photoshop's
"save changes before closing?" prompt, i.e. the *close*, not the export. Worth
watching for, because it looks like a hang from the CLI's side and the export's
output is already complete and correct on disk at that point.

**If a CLI waiting on an export is killed** (Ctrl-C, a timeout, a closed
terminal), the panel carries on and writes the result anyway. Collect it with
`kwik exporter result <id>`, or `kwik exporter status` to see it as an unread
result. That is the whole reason `--wait 0` and `result` exist.

## 5. The HTTP layer

```bash
kwik exporter serve            # then, in another shell:
kwik5-CLI/test/http/exporter/run.sh    # or point it at --port
curl -s localhost:8790/exporter/status
```

The `.http` reference is written against the stub, so a few data assertions are
dummy values; the **shapes** are the contract and must match.

## 6. What to record

Append to `docs/EXPORTER.md` under "Open / next", or replace that entry:

- whether every row above behaved as stated, and any that did not;
- the Photoshop version and the plugin version (`kwik exporter status` prints both);
- which verbs were actually exercised, and anything that only failed on the
  second run;
- the time it took a real `export.selections` on a real page — it is the number
  that decides whether the default `--wait 120` is generous enough.

If a verb turned out to be implementable after all, move it out of `NOT_WIRED` in
`src/exporter/verbs.ts` and note it here. That list is a statement of fact, not a
wish: it should shrink as the panel's state is threaded through, never just rot.
