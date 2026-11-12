-- lib.tui — the reducer behind `kwik tui` (docs/TUI-PLAN.md §2, §6).
--
-- Lua owns the state machine and produces a *frame table*; the Go host renders it
-- (bubbletea interactively, JSON under `--headless`). Nothing here writes to a
-- terminal, which is what makes every screen testable without one:
--
--   kwik tui --headless --keys j,enter --json
--
-- A frame is the whole contract with the host:
--   { title, subtitle, body = {{text=,style=}}, footer, quit }
--
-- One file, like lib/editor*.lua: the CLI's loader resolves `lib.X` to
-- `lua/lib/X.lua`, so a package directory would not be found at all.

local cloud = require("lib.cloud")

local M = {}

M.STEPS = { "welcome", "environment", "signin", "project", "pages", "scenes", "render", "run" }

-- ── resume seam ─────────────────────────────────────────────────────────────
-- A half-finished setup must be pickable tomorrow (docs/TUI-PLAN.md §4.2). Only the
-- durable facts are kept — step, book, pages — never a key (§9.6).
--
-- Kept separate from init() on purpose: wiring this into the state machine has failed
-- three times, and a seam with its own specs is what makes the fourth attempt a
-- five-minute change instead of another afternoon.
M.RESUME_PATH = ".kwik/tui.json"

function M.save(state, path)
  path = path or M.RESUME_PATH
  local ok, encoded = pcall(kwik.json_encode, {
    index = state.index,
    book = state.book,
    pages = state.pages,
    saved_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  })
  if not ok then return nil end
  local dir = path:match("^(.*)/[^/]+$")
  if dir then kwik.fs.mkdir(dir) end
  kwik.fs.write(path, encoded .. "\n")
  return path
end

function M.load(path)
  path = path or M.RESUME_PATH
  if not kwik.fs.exists(path) then return nil end
  local ok, decoded = pcall(kwik.json_decode, kwik.fs.read(path))
  if not ok or type(decoded) ~= "table" then return nil end
  return decoded
end

-- Pages are known either from the pages step or, if the wizard starts mid-way
-- (--screen scenes), from the project itself. Both steps below need them.
local function project_pages(state)
  if state.pages and #state.pages > 0 then return state.pages end
  if M.pages then return M.pages(state) end
  local ok, list = pcall(function()
    local manifest = require("lib.project").load(M.root or ".")
    local book = state.book or (manifest and M.project_book(manifest))
    if not book then return {} end
    state.book = book
    local out = {}
    for _, page in ipairs(require("lib.scaffold").list_pages(M.root or ".", book)) do
      out[#out + 1] = page.name
    end
    return out
  end)
  state.pages = (ok and list) or {}
  return state.pages
end

-- The render and scenes steps need the same reader, from a module function declared at
-- the end of this file (`M.wizard_pages`, which also drops the template's demo scenes).
M.project_pages = project_pages

-- A step's exit code becomes the screen's only red line, or clears it.
--
-- Written as explicit branches because Lua has no ternary and the `and`/`or` disguise it does
-- have cannot yield nil: its middle operand is always skipped when the test is true, so the
-- fallback evaluates even on success. Every *successful* command was therefore reported as a
-- red failure ("kwik page add exited 0") and the message leaked into the next screen.
local function set_message(state, ok, message)
  if ok then
    state.message = nil
  else
    state.message = message
  end
  return state
end

-- ── step 1: welcome ─────────────────────────────────────────────────────────
local welcome = {
  title = "Welcome",
  build = function(state, tui)
    return {
      subtitle = "create a Kwik book, step by step",
      body = {
        { text = "This walks a book from nothing to a running Solar2D project.", style = "text" },
        { text = "Local steps work with no account; cloud steps show their price first.", style = "muted" },
      },
      footer = "enter next · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "enter" then return state, "next" end
    return state, nil
  end,
}

-- ── step 2: environment ─────────────────────────────────────────────────────
-- The probe is `M.environment`, which a spec replaces so a headless run is
-- deterministic. A failed check is shown with its fix: a setup wizard that hides
-- the missing thing is pointless.
local environment = {
  title = "Environment",
  enter = function(state, tui)
    local ok, checks = pcall(tui.environment)
    state.checks = ok and checks or { { name = "probe", ok = false, hint = tostring(checks) } }
    return state
  end,
  build = function(state, tui)
    local body, failing = {}, 0
    for _, check in ipairs(state.checks or {}) do
      if check.ok then
        body[#body + 1] = { text = string.format("ok   %s", check.name), style = "ok" }
      else
        failing = failing + 1
        body[#body + 1] = {
          text = string.format("fail %s — %s", check.name, check.hint or "fix it"),
          style = "error",
        }
      end
    end
    return {
      subtitle = failing == 0 and "everything needed is present" or (failing .. " missing"),
      body = body,
      footer = failing == 0 and "enter next · q quit" or "enter anyway · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "enter" then return state, "next" end
    return state, nil
  end,
}

-- ── step 3: sign in ─────────────────────────────────────────────────────────
-- The screen shows a fingerprint and never the key. Not being signed in is not an
-- error: the local steps still work, so the screen offers the skip.
local signin = {
  title = "Sign in",
  enter = function(state, tui)
    local cfg = cloud.load()
    state.signed_in = cfg ~= nil and type(cfg.key) == "string" and cfg.key ~= ""
    state.fingerprint = state.signed_in and cloud.fingerprint(cfg.key) or nil
    return state
  end,
  build = function(state, tui)
    local body = {}
    if state.signed_in then
      body[#body + 1] = { text = "signed in as " .. tostring(state.fingerprint), style = "ok" }
      body[#body + 1] = { text = "endpoint: " .. cloud.endpoint(), style = "muted" }
      body[#body + 1] = { text = "renders and narration bill credits here", style = "text" }
    else
      body[#body + 1] = { text = "not signed in", style = "warn" }
      body[#body + 1] = { text = "local steps still work; cloud steps will ask", style = "muted" }
    end
    return {
      subtitle = state.signed_in and "ready" or "optional",
      body = body,
      footer = state.signed_in and "enter continue · q quit" or "s skip · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "enter" or key == "s" then
      state.skipped_signin = not state.signed_in
      return state, "next"
    end
    return state, nil
  end,
}

-- ── step 4: project ─────────────────────────────────────────────────────────
-- `kwik new` is the whole implementation; the step only decides whether there is
-- already a project and what to call a new one.
local project = {
  title = "Project",
  enter = function(state, tui)
    local manifest = (M.project or function() return require("lib.project").load(".") end)()
    state.project_exists = manifest ~= nil
    -- The book the pages live in, not the project's name (see M.project_book).
    state.book = state.book or (manifest and M.project_book(manifest)) or "MyBook"
    return state
  end,
  build = function(state, tui)
    local body = {}
    if state.project_exists then
      body[#body + 1] = { text = "found a project: " .. tostring(state.book), style = "ok" }
      body[#body + 1] = { text = "enter continue", style = "muted" }
    else
      body[#body + 1] = { text = "no project in this folder", style = "warn" }
      body[#body + 1] = { text = "kwik new " .. tostring(state.book), style = "text" }
    end
    return {
      subtitle = state.project_exists and "ready" or "create one",
      body = body,
      footer = state.project_exists and "enter next · q quit" or "c create · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if state.project_exists and key == "enter" then return state, "next" end
    if not state.project_exists and key == "c" then
      local code = tui.command({ "new", state.book })
      state.project_exists = code == 0
      set_message(state, code == 0, "kwik new exited " .. tostring(code))
      if code == 0 then return state, "next" end
      return state, nil
    end
    return state, nil
  end,
}

-- ── step 5: pages ───────────────────────────────────────────────────────────
-- `kwik page add` again does the work; three pages is the shape every sample book
-- uses, and the count is shown so the render estimate later has something real to
-- multiply.
local pages = {
  title = "Pages",
  enter = function(state, tui)
    state.pages = state.pages or { "p1", "p2", "p3" }
    return state
  end,
  build = function(state, tui)
    return {
      subtitle = string.format("%d pages", #state.pages),
      body = {
        { text = "kwik page add " .. table.concat(state.pages, " "), style = "text" },
        { text = "each page becomes a scene, then an image", style = "muted" },
      },
      footer = "enter create · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "enter" then
      local argv = { "page", "add" }
      for _, page in ipairs(state.pages) do argv[#argv + 1] = page end
      local code = tui.command(argv)
      set_message(state, code == 0, "kwik page add exited " .. tostring(code))
      if code == 0 then return state, "next" end
    end
    return state, nil
  end,
}

-- ── step 6: render ──────────────────────────────────────────────────────────
-- The one step that spends money, so it is also the one that must say how much
-- before it does: `N pages x 2 credits`, the balance, and an explicit `y`. A 402
-- arriving as a surprise is the failure this screen exists to prevent.
-- From lib.cloud, not a copy: `cloud render --dry-run` quotes the same number from the
-- same table (decisions.md D13).
local PAGE_COST = cloud.price("cast_render", 1)

local render = {
  title = "Render",
  enter = function(state, tui)
    local cfg = require("lib.cloud").load()
    state.render_signed_in = cfg ~= nil and type(cfg.key) == "string" and cfg.key ~= ""
    if state.render_signed_in then
      local probe = M.balance or function()
        local res = require("lib.cloud").credits(cfg.key)
        local outcome = require("lib.cloud").classify(res)
        return outcome.kind == "ok" and (res.body or {}).credits_available or nil
      end
      state.balance = probe()
    end
    -- Always rescan. The scenes step writes the files this step prices, so a table
    -- cached on the way in prices a book that no longer exists — and a table cached as
    -- `{}` priced every render at zero (#8). One stat per page is not worth that bug.
    state.scene_files = M.scenes or M.scan_scenes(state)
    return state
  end,
  build = function(state, tui)
    local pages = M.wizard_pages(state)
    local estimable = 0
    for _, page in ipairs(pages) do
      if state.scene_files[page] then estimable = estimable + 1 end
    end
    local body = {
      { text = string.format("%d of %d pages have a scene file", estimable, #pages), style = estimable == #pages and "ok" or "warn" },
      { text = string.format("%d pages x %d credits = %d credits", estimable, PAGE_COST, estimable * PAGE_COST), style = "text" },
    }
    if state.render_signed_in then
      body[#body + 1] = { text = "balance: " .. tostring(state.balance or "unknown"), style = "muted" }
    else
      body[#body + 1] = { text = "not signed in: kwik cloud login", style = "warn" }
    end
    local can = estimable > 0 and state.render_signed_in
    return {
      subtitle = can and string.format("%d credits", estimable * PAGE_COST) or "nothing to spend yet",
      body = body,
      footer = can and "y render · s skip · q quit" or "s skip · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "s" then return state, "next" end
    if key ~= "y" then return state, nil end
    if not state.render_signed_in then
      state.message = "sign in first: kwik cloud login"
      return state, nil
    end
    local failures = 0
    for _, page in ipairs(M.wizard_pages(state)) do
      local scene = state.scene_files[page]
      if scene then
        local code = tui.command({
          "cloud", "render", "--scene", scene, "--book", state.book or "", "--page", page,
        })
        if code ~= 0 then failures = failures + 1 end
      end
    end
    set_message(state, failures == 0, failures .. " page(s) failed to queue")
    if failures == 0 then return state, "next" end
    return state, nil
  end,
}

-- ── step 7: build and run ───────────────────────────────────────────────────
-- The asset gate first, because a book that runs with a broken asset graph is
-- worse than one that refuses to start.
local run = {
  title = "Build & run",
  enter = function(state, tui)
    state.asset_code = tui.command({ "asset", "check" })
    return state
  end,
  build = function(state, tui)
    local gate_ok = state.asset_code == 0
    local body = {
      { text = "kwik asset check -> exit " .. tostring(state.asset_code), style = gate_ok and "ok" or "error" },
      { text = "kwik run launches the Simulator", style = "muted" },
    }
    if not gate_ok then
      -- The gate reports; it does not veto. The stock template ships demo assets
      -- its own model.lua does not describe, so a brand-new project fails this check
      -- — refusing to launch there would make the wizard unusable out of the box.
      body[#body + 1] = { text = "enter runs anyway: the findings above stay in the log", style = "warn" }
    end
    return {
      subtitle = gate_ok and "asset gate passed" or "asset gate failed",
      body = body,
      footer = gate_ok and "enter run · q quit" or "enter run anyway · q quit",
    }
  end,
  on_key = function(state, key, tui)
    if key == "enter" then
      state.ran_with_failed_gate = state.asset_code ~= 0
      local code = tui.command({ "run" })
      set_message(state, code == 0, "kwik run exited " .. tostring(code))
      if code == 0 then return state, "next" end
    end
    return state, nil
  end,
}

-- ── step 6: scenes ──────────────────────────────────────────────────────────
-- A render needs two facts per page: which @cast tags are in the frame, and one
-- sentence of action. `kwik book set` is the command that writes them; this screen
-- is the text input in front of it.
--
-- The input is character-by-character on purpose: the host's prompt frame is not in
-- every build yet, and a reducer that only appends what it is given is testable
-- headlessly with --keys e,l,l,i,e.
local scenes = {
  title = "Scenes",
  enter = function(state, tui)
    state.scene_files = state.scene_files or M.scenes or M.scan_scenes(state)
    state.queue, state.buffer, state.collected = {}, "", {}
    for _, page in ipairs(M.wizard_pages(state)) do
      if not state.scene_files[page] then
        state.queue[#state.queue + 1] = { page = page, field = "tags" }
        state.queue[#state.queue + 1] = { page = page, field = "action" }
      end
    end
    -- Nothing to ask: skip the screen entirely rather than showing an empty form.
    if #state.queue == 0 then state.scene_done = true end
    return state
  end,
  build = function(state, tui)
    local current = state.queue and state.queue[1]
    if not current then
      return {
        subtitle = "every page has a scene",
        body = { { text = "enter next", style = "muted" } },
        footer = "enter next · q quit",
      }
    end
    local body = {}
    for _, page in ipairs(M.wizard_pages(state)) do
      local done = state.scene_files[page] or (state.collected[page] and "typed")
      body[#body + 1] = { text = string.format("%s  %s", page, done and "ok" or "…"), style = done and "ok" or "muted" }
    end
    body[#body + 1] = { text = string.format("%s · %s: %s_", current.page, current.field, state.buffer), style = "text" }
    return {
      subtitle = string.format("%d field(s) to fill", #state.queue),
      body = body,
      footer = "type · enter next · backspace erase · q quit",
    }
  end,
  on_key = function(state, key, tui)
    local current = state.queue and state.queue[1]
    if not current then
      if key == "enter" then return state, "next" end
      return state, nil
    end

    if key == "backspace" then
      state.buffer = state.buffer:sub(1, -2)
      return state, nil
    end
    if key == "enter" then
      state.collected[current.page] = state.collected[current.page] or {}
      state.collected[current.page][current.field] = state.buffer
      state.buffer = ""
      table.remove(state.queue, 1)
      if #state.queue == 0 then
        -- Write them all now, in one pass, so a half-filled page is never written.
        local failures = 0
        for page, fields in pairs(state.collected) do
          if fields.tags and fields.action and fields.tags ~= "" and fields.action ~= "" then
            local code = tui.command({
              "book", "set", state.book or "", page,
              "--tags", fields.tags, "--action", fields.action,
            })
            if code ~= 0 then failures = failures + 1 end
          end
        end
        set_message(state, failures == 0, failures .. " scene(s) were refused")
        if failures == 0 then return state, "next" end
      end
      return state, nil
    end
    if #key == 1 then
      state.buffer = state.buffer .. key
      return state, nil
    end
    return state, nil
  end,
}

local steps = { welcome = welcome, environment = environment, signin = signin,
                project = project, pages = pages, scenes = scenes, render = render, run = run }

-- Test seams. `probe` keeps the environment step deterministic; `run_cmd` replaces
-- the command the step front-ends, so a spec asserts the argv without creating a
-- project on disk. Rule 3 of the plan: a step owns no logic a command does not
-- already have, so every step action is one of these calls.
M.probe = nil
-- The project the wizard asks about. `kwik tui` always runs in the project root; a spec
-- has to point the same reducer at a throwaway one, and the host cannot chdir.
M.root = nil
M.run_cmd = nil
M.project = nil
M.balance = nil
-- page -> scene JSON path. A page without one cannot be rendered, and saying so is
-- the whole point of the render screen's arithmetic.
M.scenes = nil

function M.command(argv)
  if M.run_cmd then return M.run_cmd(argv) end
  return require("cli").main(argv)
end

function M.step_module(name) return steps[name] end

-- The file lives in the project the wizard is working on (M.root is the spec seam).
function M.resume_path() return (M.root or ".") .. "/" .. M.RESUME_PATH end

-- Where to pick the wizard up, or nil for a clean start.
--
-- A position is worth resuming only if it is still about *this* project: an index the
-- step list has outgrown, a corrupt file, or a file written for a different book are all
-- ignored rather than guessed at. Step 1 is the clean start, so resuming to it would only
-- produce a notice about nothing.
local function resume_from(saved)
  if type(saved) ~= "table" then return nil end
  local index = tonumber(saved.index)
  if not index or index < 2 or index > #M.STEPS then return nil end
  if saved.book ~= nil and type(saved.book) ~= "string" then return nil end

  local manifest = require("lib.project").load(M.root or ".")
  if not manifest then return nil end
  local book = M.project_book and M.project_book(manifest)
  if book and saved.book and saved.book ~= book then return nil end

  return {
    index = math.floor(index),
    book = saved.book,
    pages = type(saved.pages) == "table" and saved.pages or nil,
    saved_at = type(saved.saved_at) == "string" and saved.saved_at or nil,
  }
end

-- Writing the position is a courtesy, never a failure mode: a wizard that cannot write
-- .kwik/tui.json still works, it just forgets.
local function save_position(state)
  -- Nothing to resume into before the project exists — and, for a spec running in this
  -- repository, nothing that should be written here either.
  if not require("lib.project").load(M.root or ".") then return end
  pcall(M.save, state, M.resume_path())
end

function M.init(opts)
  opts = opts or {}
  -- The real terminal, not a guess: the host owns the window (host/tui.go), and its
  -- size is the only honest default for a frame's width/height.
  local size = { w = 80, h = 24 }
  if kwik.tui and kwik.tui.size then
    local ok, measured = pcall(kwik.tui.size)
    if ok and type(measured) == "table" and (measured.w or 0) > 0 and (measured.h or 0) > 0 then
      size = measured
    end
  end
  local state = {
    index = 1,
    quit = false,
    message = nil,
    width = opts.width or size.w,
    height = opts.height or size.h,
    answers = {},
  }
  if opts.screen and steps[opts.screen] then
    for i, name in ipairs(M.STEPS) do
      if name == opts.screen then state.index = i end
    end
  else
    -- A half-built book must be pickable tomorrow, and a resume must never be silent.
    local saved = resume_from(M.load(M.resume_path()))
    if saved then
      state.index = saved.index
      state.book = saved.book
      state.pages = saved.pages
      state.notice = string.format("resumed from Step %d of %d%s", saved.index, #M.STEPS,
        saved.saved_at and (", saved " .. saved.saved_at) or "")
    end
  end
  return M.enter(state)
end

function M.current(state)
  return steps[M.STEPS[state.index]]
end

function M.enter(state)
  local step = M.current(state)
  if step and step.enter then
    local ok, next_state = pcall(step.enter, state, M)
    if ok and type(next_state) == "table" then return next_state end
  end
  return state
end

-- reduce(state, event) -> state, frame
function M.reduce(state, event)
  local step = M.current(state)

  if event and event.type == "key" then
    if event.key == "q" then
      state.quit = true
      return state, M.frame(state)
    end
    local before = state.index
    if step and step.on_key then
      local ok, next_state, action = pcall(step.on_key, state, event.key, M)
      if ok then
        state = next_state or state
        if action == "next" then
          if state.index < #M.STEPS then
            state.index = state.index + 1
            state = M.enter(state)
          else
            state.quit = true
          end
        elseif action == "back" and state.index > 1 then
          state.index = state.index - 1
          state = M.enter(state)
        end
        state.notice = nil
        -- Only a transition is worth a write. Keystrokes are not: the state also carries
        -- the buffer being typed, and none of that is durable.
        if state.index ~= before then save_position(state) end
      else
        state.message = "internal error: " .. tostring(next_state)
      end
    end
  end

  return state, M.frame(state)
end

-- frame(state) — the only thing the host renders.
function M.frame(state)
  local step = M.current(state)
  local frame = step.build(state, M)
  frame.title = string.format("Step %d of %d · %s", state.index, #M.STEPS, frame.title or step.title)
  frame.quit = state.quit == true
  frame.width = state.width
  frame.height = state.height
  if state.notice then
    frame.body = frame.body or {}
    table.insert(frame.body, 1, { text = state.notice, style = "ok" })
  end
  if state.message then
    frame.body = frame.body or {}
    table.insert(frame.body, 1, { text = state.message, style = "error" })
  end
  return frame
end

-- The real probe: the Simulator and the two tools every install needs.
-- `kwik new`'s template ships three demo scenes in index.lua — landscape, portrait and
-- shape. They are not pages anyone authored and they have no scenes, so counting them
-- made the wizard price a three-page book as "2 of 6 pages" (#8). Excluding the names is
-- safe: `kwik page add` skips an existing page file, so no one can create a page under
-- one of them in a template project.
local TEMPLATE_PAGES = { landscape = true, portrait = true, shape = true }

-- The book this project actually holds, resolved the way `kwik page add` resolves it:
-- `env.book` in main.lua, then the only book under Solar2D/App. `manifest.project` is the
-- *project*'s name — `kwik new MyBook` writes "MyBook" there while its pages live in the
-- book called `book` — so using it asked `kwik book set MyBook p1` and the scenes step
-- could never write anything (#9).
function M.project_book(manifest)
  local root = M.root or "."
  local ok, book = pcall(require("lib.scaffold").resolve_book, root, {})
  if ok and book then return book end
  return manifest and manifest.project
end

-- The pages the wizard prices.
function M.wizard_pages(state)
  if not state.book then state.book = M.project_book(require("lib.project").load(M.root or ".")) end
  local out = {}
  for _, page in ipairs(M.project_pages(state)) do
    if not TEMPLATE_PAGES[page] then out[#out + 1] = page end
  end
  return out
end

-- Which pages have a scene, read from disk: `kwik book set` writes
-- .kwik/scenes/<book>/<page>.json, so this is one stat per page.
function M.scan_scenes(state)
  local base = M.root or "."
  local found = {}
  for _, page in ipairs(M.wizard_pages(state)) do
    local path = string.format("%s/.kwik/scenes/%s/%s.json", base, state.book or "", page)
    if kwik.fs.exists(path) then found[page] = path end
  end
  return found
end

function M.environment()
  if M.probe then return M.probe() end
  local checks = {}
  local sim = kwik.exec("test -d '/Applications/Corona/Corona Simulator.app' && echo yes || echo no")
  checks[#checks + 1] = {
    name = "Solar2D Simulator",
    ok = sim and (sim.stdout or ""):match("yes") ~= nil,
    hint = "install Solar2D",
  }
  for _, tool in ipairs({ "git", "curl" }) do
    local probe = kwik.exec("command -v " .. tool .. " >/dev/null 2>&1; echo $?")
    checks[#checks + 1] = {
      name = tool,
      ok = probe and (probe.stdout or ""):gsub("%s", "") == "0",
      hint = "install " .. tool,
    }
  end
  return checks
end

return M
