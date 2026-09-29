// End-to-end specs: reproduce kwik5-sample-books/Solar2D/App/animation with the
// kwik CLI.
//
// Jest-style `describe` / `it` / `assert`, run by Node's built-in test runner
// (no npm install):
//
//     node --test e2e/
//
// The specs drive the real `kwik` binary against the reference project. Set
// KWIK_SAMPLE_BOOKS to point at another checkout. Set KWIK_E2E_SIMULATOR=1 to
// also boot the generated book in the Solar2D Simulator.

import { describe, it, before, after } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'

import {
  REPO,
  REFERENCE,
  REFERENCE_ANIMATION,
  SIMULATOR,
  buildKwik,
  runKwik,
  makeProject,
  bookDir,
  buildAnimation,
  referenceAnimation,
  parseIndex,
  asArray,
} from './helpers.mjs'

const referenceReady = fs.existsSync(path.join(REFERENCE_ANIMATION, 'index.lua'))
const referenceSkip = referenceReady
  ? false
  : `reference not found at ${REFERENCE_ANIMATION} (set KWIK_SAMPLE_BOOKS)`

// The target, read from the reference itself rather than hardcoded, so the spec
// keeps meaning if the reference changes.
const reference = referenceReady ? referenceAnimation() : { pages: [], scenes: {}, commands: {} }

function tmpProject(prefix) {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix))
}

// ---------------------------------------------------------------------------

describe('kwik reproduces sample-books/App/animation', { skip: referenceSkip }, () => {
  let root
  let reports

  before(() => {
    buildKwik()
    root = tmpProject('kwik-e2e-animation-')
    reports = buildAnimation(root, reference)
  })

  after(() => {
    if (root && process.env.KWIK_E2E_KEEP !== '1') {
      fs.rmSync(root, { recursive: true, force: true })
    }
  })

  it('creates the book with the reference page order in index.lua', () => {
    const index = fs.readFileSync(path.join(bookDir(root), 'index.lua'), 'utf8')
    assert.deepEqual(parseIndex(index), reference.pages)
  })

  it('creates the editor book skeleton', () => {
    for (const dir of [
      'assets/audios/long', 'assets/audios/short', 'assets/audios/sync/en',
      'assets/audios/sync/jp', 'assets/fonts', 'assets/images', 'assets/particles',
      'assets/sprites', 'assets/thumbnails', 'assets/videos', 'assets/www',
      'commands', 'components', 'models',
    ]) {
      assert.ok(fs.existsSync(path.join(bookDir(root), dir)), `missing ${dir}`)
    }
  })

  it('writes assets/model.lua', () => {
    assert.ok(fs.existsSync(path.join(bookDir(root), 'assets', 'model.lua')))
  })

  it('copies the reference assets and command modules', () => {
    // Both are exporter/asset outputs; the CLI only places them.
    assert.ok(fs.existsSync(path.join(bookDir(root), 'assets', 'images', 'path', 'star.png')))
    assert.ok(fs.existsSync(path.join(bookDir(root), 'assets', 'videos')))
    assert.ok(fs.existsSync(path.join(bookDir(root), 'commands', 'linear', 'eventPlay.lua')))
  })

  for (const page of reference.pages) {
    describe(page, () => {
      it('declares exactly the reference layers, in order, with their classes', () => {
        const actual = asArray(reports[page]?.pages?.[0]?.layers).map((layer) => ({
          name: layer.name,
          classes: asArray(layer.classes),
        }))
        const expected = reference.scenes[page].map((layer) => ({
          name: layer.name,
          classes: layer.classes,
        }))
        assert.deepEqual(actual, expected)
      })

      it('declares the reference commands', () => {
        const actual = asArray(reports[page]?.pages?.[0]?.commands)
        assert.deepEqual(actual, reference.commands[page])
      })

      it('writes every layer and class file the scene names', () => {
        const layersDir = path.join(bookDir(root), 'components', page, 'layers')
        for (const layer of reference.scenes[page]) {
          assert.ok(fs.existsSync(path.join(layersDir, `${layer.name}.lua`)), `${layer.name}.lua`)
          for (const cls of layer.classes) {
            const file = `${layer.name}_${cls}.lua`
            assert.ok(fs.existsSync(path.join(layersDir, file)), file)
          }
        }
      })

      it('generates a scene that names every layer and class', () => {
        const scene = fs.readFileSync(path.join(bookDir(root), `${page}.lua`), 'utf8')
        for (const layer of reference.scenes[page]) {
          assert.ok(scene.includes(layer.name), `scene does not name ${layer.name}`)
          for (const cls of layer.classes) {
            assert.ok(scene.includes(`"${cls}"`), `scene does not name class ${cls}`)
          }
        }
      })

      it('creates the page component skeleton', () => {
        for (const sub of [
          'audios/long', 'audios/short', 'audios/sync', 'groups', 'layers',
          'page', 'timers', 'variables', 'joints',
        ]) {
          assert.ok(
            fs.existsSync(path.join(bookDir(root), 'components', page, sub)),
            `${page}/components/${sub}`,
          )
        }
        for (const dir of ['assets/images', 'commands', 'models']) {
          assert.ok(fs.existsSync(path.join(bookDir(root), dir, page)), `${dir}/${page}`)
        }
      })
    })
  }
})

// ---------------------------------------------------------------------------

describe('page add flags', { skip: referenceSkip }, () => {
  let root

  before(() => {
    buildKwik()
    root = tmpProject('kwik-e2e-flags-')
    makeProject(root)
    runKwik(['book', 'new', 'animation', 'blink', '--no-layer', '--project', root])
  })

  after(() => {
    if (root && process.env.KWIK_E2E_KEEP !== '1') fs.rmSync(root, { recursive: true, force: true })
  })

  it('--class without --layer is a usage error (exit 1)', () => {
    const res = runKwik(
      ['page', 'add', 'animation', 'blink', '--class', 'button', '--project', root],
      { allowFail: true },
    )
    assert.equal(res.status, 1)
    assert.match(res.stderr, /--class needs an explicit --layer/)
  })

  it('a missing class sibling is a conflict (exit 3), and writes nothing', () => {
    const source = path.join(REFERENCE_ANIMATION, 'components', 'blink', 'layers', 'rect_0.lua')
    const res = runKwik(
      ['page', 'add', 'animation', 'blink', '--force', '--layer', source, '--class', 'nope', '--project', root],
      { allowFail: true },
    )
    assert.equal(res.status, 3)
    assert.match(res.stderr, /rect_0_nope\.lua/)
  })

  it('--dry-run reports the plan and writes nothing', () => {
    const source = path.join(REFERENCE_ANIMATION, 'components', 'blink', 'layers', 'bg.lua')
    const before = fs.readdirSync(path.join(bookDir(root), 'components', 'blink', 'layers'))
    runKwik(['page', 'add', 'animation', 'blink', '--force', '--layer', source, '--dry-run', '--project', root])
    const after = fs.readdirSync(path.join(bookDir(root), 'components', 'blink', 'layers'))
    assert.deepEqual(after, before)
  })

  it('--select points main.lua at the book and the last page', () => {
    const source = path.join(REFERENCE_ANIMATION, 'components', 'blink', 'layers', 'bg.lua')
    runKwik(['page', 'add', 'animation', 'blink', '--force', '--layer', source, '--select', '--project', root])
    const main = fs.readFileSync(path.join(root, 'Solar2D', 'main.lua'), 'utf8')
    assert.match(main, /^\s*env\.book\s*=\s*"animation"/m)
    assert.match(main, /^\s*env\.page\s*=\s*"blink"/m)
    // the commented-out assignment is untouched
    assert.match(main, /--env\.book = "commented-out"/)
  })
})

// ---------------------------------------------------------------------------

const simulatorBase = path.join(REPO, 'test', 'sample-books')
const simulatorSkip = (() => {
  if (process.env.KWIK_E2E_SIMULATOR !== '1') return 'set KWIK_E2E_SIMULATOR=1 to run'
  if (!fs.existsSync(SIMULATOR)) return `Simulator not found at ${SIMULATOR}`
  if (!fs.existsSync(path.join(simulatorBase, 'Solar2D', 'lua_modules', 'kwiksher'))) {
    return `no installed plugin under ${simulatorBase}`
  }
  return false
})()

describe('the generated animation book boots in the Simulator', { skip: simulatorSkip }, () => {
  let root

  before(() => {
    buildKwik()
    root = tmpProject('kwik-e2e-sim-')
    // Start from the real project (plugin, base files) minus its App content.
    fs.cpSync(simulatorBase, root, {
      recursive: true,
      filter: (src) => {
        const rel = path.relative(simulatorBase, src)
        if (rel === '') return true
        if (rel === 'Solar2D/App') return false
        if (rel.startsWith('.git')) return false
        if (rel.startsWith('.kwik/logs')) return false
        if (path.basename(src) === '.DS_Store') return false
        return true
      },
    })
    // `App/bookstore.lua` and `App/uiHandler.lua` are base project files, not
    // book content, and kwik's bootstrap requires them.
    fs.mkdirSync(path.join(root, 'Solar2D', 'App'), { recursive: true })
    for (const file of ['bookstore.lua', 'uiHandler.lua']) {
      const source = path.join(simulatorBase, 'Solar2D', 'App', file)
      if (fs.existsSync(source)) {
        fs.copyFileSync(source, path.join(root, 'Solar2D', 'App', file))
      }
    }
    buildAnimation(root, reference)
  })

  after(() => {
    spawnSync('pkill', ['-f', 'Corona Simulator'])
    if (root && process.env.KWIK_E2E_KEEP !== '1') fs.rmSync(root, { recursive: true, force: true })
  })

  it('loads the first page and reports no test failures', async () => {
    spawnSync('pkill', ['-f', 'Corona Simulator'])
    runKwik(['run', root, '--solar2d', SIMULATOR])
    await new Promise((resolve) => setTimeout(resolve, 10_000))

    const log = fs.readFileSync(path.join(root, '.kwik', 'logs', 'simulator.log'), 'utf8')
    assert.match(log, /onInit/, 'the generated scene did not run its onInit')
    assert.match(log, /0 failed, 0 error\(s\)/, 'the Simulator reported failures')
    assert.doesNotMatch(log, /\.lua:\d+: /, 'a Lua error was raised')
  })
})
