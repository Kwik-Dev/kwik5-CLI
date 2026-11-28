# Contributing to the `kwik` CLI

## Set up

```bash
git clone https://github.com/Kwik-Dev/kwik5-CLI && cd kwik5-CLI
make check          # this is the bar; a PR that cannot run it is not reviewable
```

Go 1.26+. Nothing else: the Lua specs run inside the built binary.

## Where things live

| path | what |
| --- | --- |
| `host/` | the Go host: archive, fs, http, process, the Lua bridge |
| `lua/commands/`, `lua/lib/` | every command, in Lua, against the host API (`SPEC.md` §4) |
| `share/scripts/` | the Python/Lua set the binary ships and verifies by digest (D19) |
| `test/` | `go test` fixtures, the Lua specs, the `.http` collections |
| `SPEC.md` | the contract; a behaviour change is a spec change, in the same PR |

## Rules that bite

* **One concern per PR.** A rename that touches 300 files hides the three lines that matter.
* **The spec first.** If `SPEC.md` and the code disagree, the PR says which one moved.
* **Exit codes are an API** (`SPEC.md` §13). Changing one is a breaking change, and it is documented.
* **No new dependency without a reason in the PR body.** The host is deliberately thin.
* **Do not reformat what you did not change.** `gofmt` on the file you edited, nothing else.
