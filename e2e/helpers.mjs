// Helpers for the Jest-style end-to-end specs.
//
// The specs drive the real `kwik` binary (the shipped artifact, with its
// embedded Lua) against the reference project in `kwik5-sample-books`, so they
// test exactly what a user runs.

import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
export const KWIK = path.join(REPO, 'kwik')

// The reference repo. Override with KWIK_SAMPLE_BOOKS to test against another
// checkout.
export const REFERENCE =
  process.env.KWIK_SAMPLE_BOOKS ?? path.resolve(REPO, '..', 'kwik5-sample-books')
export const REFERENCE_ANIMATION = path.join(REFERENCE, 'Solar2D', 'App', 'animation')

export const SIMULATOR =
  process.env.KWIK_SIMULATOR ??
  '/Applications/Corona/Corona Simulator.app/Contents/MacOS/Corona Simulator'

// buildKwik compiles the binary once, so a spec run is self-contained.
export function buildKwik() {
  const res = spawnSync('go', ['build', '-o', KWIK, './cmd/kwik'], {
    cwd: REPO,
    encoding: 'utf8',
  })
  if (res.status !== 0) {
    throw new Error(`go build failed:\n${res.stdout}\n${res.stderr}`)
  }
}

// runKwik invokes the binary. Non-zero exit throws unless allowFail is set.
export function runKwik(args, { cwd = REPO, allowFail = false } = {}) {
  const res = spawnSync(KWIK, args, { cwd, encoding: 'utf8' })
  if (!allowFail && res.status !== 0) {
    throw new Error(
      `kwik ${args.join(' ')} exited ${res.status}\n--- stdout\n${res.stdout}--- stderr\n${res.stderr}`,
    )
  }
  return res
}

// runKwikJson asserts the command produced machine-readable output and returns
// it. `--json` is the CLI's stable contract for agents.
export function runKwikJson(args, opts) {
  const res = runKwik([...args, '--json'], opts)
  try {
    return JSON.parse(res.stdout)
  } catch {
    throw new Error(
      `expected JSON from \`kwik ${[...args, '--json'].join(' ')}\`\n--- stdout\n${res.stdout}--- stderr\n${res.stderr}`,
    )
  }
}

// makeProject writes the smallest thing `kwik book` / `kwik page` accept: a
// manifest and a Solar2D/main.lua with the env lines `--select` patches.
export function makeProject(root, { name = 'sample-books' } = {}) {
  fs.mkdirSync(path.join(root, '.kwik'), { recursive: true })
  fs.writeFileSync(
    path.join(root, '.kwik', 'project.json'),
    JSON.stringify({ manifestVersion: 1, project: name }) + '\n',
  )
  fs.mkdirSync(path.join(root, 'Solar2D', 'App'), { recursive: true })
  fs.writeFileSync(
    path.join(root, 'Solar2D', 'main.lua'),
    [
      'local env = require("env")',
      '--env.book = "commented-out"',
      'env.book   = ""',
      'env.page = ""',
      '',
      'if env.setPlugin(env.mode) then',
      '  require("kwiksher.kwik").bootstrap({ name = env.book, gotoPage = env.page })',
      'end',
      '',
    ].join('\n'),
  )
  return root
}

// Lua's empty table encodes as `{}`, so a list field may arrive as either an
// array or an empty object. Normalise before comparing.
export function asArray(value) {
  return Array.isArray(value) ? value : []
}

// parseIndex reads the page names out of `index.lua` (either quote style).
export function parseIndex(source) {
  const body = source.match(/local\s+scenes\s*=\s*{([\s\S]*?)}/)
  if (!body) throw new Error('not a scenes list:\n' + source)
  return [...body[1].matchAll(/['"]([^'"]+)['"]/g)].map((m) => m[1])
}

// parseSceneLayers reads the reference's editor-style `<page>.lua`
// (`local model = { components = { layers = { { name = { class = { "x" } } } } } }`)
// and returns the layers in order, each with its classes.
export function parseSceneLayers(source) {
  const start = source.indexOf('layers = {')
  if (start < 0) throw new Error('no layers table:\n' + source)
  const end = source.indexOf('\n    },', start)
  const block = source.slice(start, end < 0 ? source.length : end)

  const layers = []
  let current = null
  for (const line of block.split('\n')) {
    const name = line.match(/^\s{8}([A-Za-z_][\w]*)\s*=\s*{/)
    if (name) {
      current = { name: name[1], classes: [] }
      layers.push(current)
      continue
    }
    if (!current) continue
    const classes = line.match(/class\s*=\s*{([^}]*)}/)
    if (classes) {
      for (const q of classes[1].matchAll(/"([^"]+)"/g)) current.classes.push(q[1])
    }
  }
  return layers
}

// referenceAnimation reads the reference book: its page order and, per page,
// the layers and classes its scene declares.
export function referenceAnimation(dir = REFERENCE_ANIMATION) {
  const pages = parseIndex(fs.readFileSync(path.join(dir, 'index.lua'), 'utf8'))
  const scenes = {}
  const commands = {}
  for (const page of pages) {
    const scene = fs.readFileSync(path.join(dir, `${page}.lua`), 'utf8')
    scenes[page] = parseSceneLayers(scene)
    const cmd = scene.match(/commands\s*=\s*{([^}]*)}/)
    commands[page] = cmd ? [...cmd[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]) : []
  }
  return { pages, scenes, commands }
}

// layerArgs turns a page's parsed layers into the `kwik page add` flags, using
// the reference's own generated layer files as the sources.
export function layerArgs(pageDir, layers) {
  const args = []
  for (const layer of layers) {
    const spec = path.join(pageDir, `${layer.name}.lua`)
    args.push('--layer', layer.classes.length > 0 ? `${spec}@${layer.classes.join(',')}` : spec)
  }
  return args
}

// bookDir is where a book lives inside a project.
export function bookDir(root, book = 'animation') {
  return path.join(root, 'Solar2D', 'App', book)
}

// buildAnimation is the reproduction itself: it scaffolds the whole book with
// the CLI, page by page, from the reference's generated layer files, then
// copies the reference's assets and command modules (exporter/asset outputs,
// which are not the CLI's job to synthesise).
//
// Returns the `--json` report of each `page add`, keyed by page.
export function buildAnimation(root, ref, { referenceDir = REFERENCE_ANIMATION } = {}) {
  if (!fs.existsSync(path.join(root, '.kwik', 'project.json'))) makeProject(root)
  // `--select` points the Simulator at the book (and its last page), which is
  // what makes the result runnable without hand-editing main.lua.
  runKwik(['book', 'new', 'animation', ...ref.pages, '--no-layer', '--select', '--project', root])

  const reports = {}
  for (const page of ref.pages) {
    const pageDir = path.join(referenceDir, 'components', page, 'layers')
    const args = [
      'page', 'add', 'animation', page, '--force', '--project', root,
      ...layerArgs(pageDir, ref.scenes[page]),
    ]
    if (ref.commands[page].length > 0) args.push('--command', ref.commands[page].join(','))
    reports[page] = runKwikJson(args)
  }

  fs.cpSync(
    path.join(referenceDir, 'assets'),
    path.join(bookDir(root), 'assets'),
    { recursive: true, force: true },
  )
  fs.cpSync(
    path.join(referenceDir, 'commands'),
    path.join(bookDir(root), 'commands'),
    { recursive: true, force: true },
  )
  return reports
}
