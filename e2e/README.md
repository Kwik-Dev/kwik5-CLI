# End-to-end specs

Jest-style `describe` / `it` / `assert` specs, run by Node's built-in test runner
(no `npm install`). They drive the real `kwik` binary — the shipped artifact with
its embedded Lua — so they test what a user runs, not the Lua in isolation.

```bash
cd kwik5-CLI
node --test e2e/*.test.mjs

# verbose, named cases
node --test --test-reporter=spec e2e/*.test.mjs

# also boot the generated book in the Solar2D Simulator (adds ~11 s)
KWIK_E2E_SIMULATOR=1 node --test e2e/*.test.mjs
```

`go test ./...` remains the unit/contract suite; these specs cover the whole
pipeline end to end.

## What `animation.test.mjs` proves

It reproduces `kwik5-sample-books/Solar2D/App/animation` with the CLI:

1. `kwik book new animation <pages> --no-layer --select` — book skeleton, page
   skeletons, `index.lua`, `assets/model.lua`.
2. `kwik page add animation <page> --force` once per page, with that page's
   layers and classes (`--layer <file>@<class>,<class>` …), and `--command` for
   `linear`.
3. The reference's assets and command modules are copied in — they are exporter
   and asset outputs, not something the CLI synthesises.

The **target is read from the reference itself** (`index.lua` and each
`<page>.lua`), not hardcoded, so the spec keeps meaning if the reference changes.

Per page it asserts:

| assertion | why |
|---|---|
| the scene declares exactly the reference layers, in order, with their classes | the reproduction is complete |
| the scene declares the reference commands | `linear` needs `eventPlay` |
| every layer and class file the scene names exists | files and scene agree |
| the generated scene text names every layer and class | independent of `--json` |
| the page component skeleton exists | the editor's layout, not just the scene |
| the book's `index.lua` has the reference page order | merge preserves order |

The Simulator spec additionally runs the book and checks the log for `onInit`
and `0 failed, 0 error(s)`, with no `file.lua:NN: message` runtime error.

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `KWIK_SAMPLE_BOOKS` | `../kwik5-sample-books` | the reference checkout |
| `KWIK_SIMULATOR` | the macOS Corona Simulator | Simulator binary for the boot spec |
| `KWIK_E2E_SIMULATOR` | unset | `1` enables the boot spec |
| `KWIK_E2E_KEEP` | unset | `1` keeps the temporary project for inspection |

The reference is required; without it the specs skip with a message rather than
fail. The boot spec also uses `test/sample-books` (the local fixture project)
for the installed plugin and base files.
