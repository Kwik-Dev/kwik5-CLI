# Tests

Two layers:

| | |
|---|---|
| `go test ./...` | unit and contract tests for the Go host and the Lua libs |
| `kwik test` | lunatest specs that drive the real CLI, headlessly |

## lunatest specs

`test/lunatest.lua` is the same library the Solar2D projects bundle
(`Solar2D/lua_modules/lunatest.lua`, MIT, © 2009 Scott Vokes). `kwik test` runs
it inside the CLI's own Lua VM — no Lua interpreter, no Node, no npm.

```bash
cd kwik5-CLI
./kwik test                                   # every spec in test/specs/
./kwik test test/specs/animation_spec.lua     # one spec
./kwik test --verbose                         # keep the CLI's own output
./kwik test --json                            # machine-readable summary
```

`lunatest` prints progress dots, the totals line, and a `FAIL:`/`SKIP:` block per
problem; `kwik test` exits 1 when anything failed or errored, 0 otherwise.

Specs are modules returning a table — exactly the Solar2D suite shape:

```lua
local cli = require("cli")
local M = {}

function M.suite_setup() ... end                 -- optional, once
function M.test_something()
  lunatest.assert_equal(0, cli.main({ "doctor", "--offline" }))
end

return M
```

Two small shims make lunatest work outside Solar2D, both in
`lua/commands/test.lua`: its `setvbuf("line")` call is proxied (gopher-lua
accepts only `no`/`full`), and the CLI's own progress output is silenced so the
runner's output stays readable. Real failures are still reported.

## `animation_spec.lua`

Reproduces `kwik5-sample-books/Solar2D/App/animation` with the CLI:

1. `kwik book new animation <pages> --no-layer --select`
2. `kwik page add animation <page> --force` once per page, with that page's
   layers and classes (`--layer <file>@<class>,<class>`) and `--command` for
   `linear`
3. the reference's assets and command modules are copied in — exporter and asset
   outputs, not something the CLI synthesises

The **target is read from the reference itself** (`index.lua` and each
`<page>.lua`), not hardcoded. Per page it asserts the layers, classes, commands,
the layer/class files, the generated scene's names, and the component skeleton;
plus the book skeleton, `index.lua` order, and `assets/model.lua`.

| variable | default | meaning |
|---|---|---|
| `KWIK_SAMPLE_BOOKS` | `$HOME/GitHub/kwik5-sample-books` | the reference checkout; without it the spec skips |
| `KWIK_LUNATEST` | `test/lunatest.lua` | where `kwik test` finds lunatest |
| `KWIK_E2E_KEEP` | unset | `1` keeps the spec's temporary project |

`test/sample-books/` and `test/MyBook/` are scratch projects (gitignored); only
`test/lunatest.lua` and `test/specs/` are committed.
