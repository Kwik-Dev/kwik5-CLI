# `kwik exporter` HTTP API — reference

Readable, runnable documentation for the REST API that `kwik exporter serve`
exposes (SPEC §28, contract: `PROTOCOL.md` in `kwik5-exporter`). One file per
topic; each request is preceded by what the endpoint is for, what it takes and
what it answers.

Two layers, one verb catalog: **the mailbox** (`<project>/.kwik/exporter/`) is how
commands reach the Photoshop panel, and **this HTTP API** is how a person, agent
or tool reaches the CLI. The verbs and the result envelope are identical in both.

| File | Covers |
|---|---|
| `01-health.http` | `GET /exporter/health`, `GET /exporter/status` |
| `02-commands.http` | `POST /exporter/enqueue` — every verb, with its parameters |
| `03-verbs.http` | `GET /exporter/verbs` — the machine-readable catalog |
| `04-async.http` | `wait: 0` plus `GET /exporter/result/<id>` |
| `05-errors.http` | the 400/404/405/409 paths |

## Running them

They run against the stub in the sibling plugin repo — no Photoshop, no daemon.
`run.sh` here starts that stub and then runs every file, which is the thing CI
would call:

```bash
test/http/exporter/run.sh
```

By hand, against a stub you keep running:

```bash
# 1. the stub (defaults to 127.0.0.1:8790) — the plugin repo has no runner of
#    its own; this is the server, and run.sh above starts it the same way
bun run ~/GitHub/kwik5-exporter/dev/rest-stub/server.ts --quiet

# 2. the reference
cd ~/GitHub/kwik5-CLI
npx --yes httpyac send test/http/exporter/02-commands.http --all
```

Override the stub's location with `KWIK5_EXPORTER_DIR`, its port with
`KWIK_EXPORTER_PORT`, and the httpyac binary with `HTTPYAC`.

**Writing style.** These files are documentation first: comments explain the
endpoint and each parameter, and the assertions are smoke checks
(`?? status == 200`, `?? body ok isTrue`) rather than an exhaustive suite — the
contract tests live in `test/go/` and `test/internal/exporter/`.

httpyac gotcha worth knowing when *reading* them: a body field is asserted as
`?? body <dotted.path> <op> <value>`. A literal leading `body.` is read as a
property named `body.protocol` and silently fails.
