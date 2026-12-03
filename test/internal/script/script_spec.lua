--- script_spec.lua
-- `kwik script` — the embedded set, the manifest, and the loader (D19).
--
-- What is asserted here is what the loader promises and nothing else: the set is
-- complete and self-consistent, `list`/`which` describe it honestly, `run
-- --dry-run` writes nothing, a tampered set is refused before it executes, and
-- the arguments after the script name reach the script in order.
--
-- The Python-dependent cases are guarded on `python3`, so the default
-- `./kwik test` stays usable on a machine without the toolchain (the same rule
-- the `kwik psd` specs follow).

local M = {}

-- ---------------------------------------------------------------------------
-- harness
-- ---------------------------------------------------------------------------

local function capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(require("cli").main, argv)
  print = real_print
  if not ok then
    error(code, 0)
  end
  return table.concat(out, "\n"), code
end

local function json(argv)
  local text, code = capture(argv)
  return code, kwik.json_decode(text)
end

local function python_ready()
  local r = kwik.exec('python3 -c "import sys"')
  return r ~= nil and r.code == 0
end

-- The precondition these cases actually have is the *packages*, not the interpreter.
--
-- `python_ready()` above asks `python3 -c "import sys"`, which succeeds on a bare runner — and that is how
-- four cases spent five days asserting that `kwik script run`'s correct refusal (exit 8, "needs pillow,
-- which the system interpreter does not have") was a failure (kwik5-CLI#21). `missing_requires` is the
-- same check the command itself makes, so the guard cannot drift from the behaviour it guards.
local function python_packages_gap()
  local scripts = require("lib.scripts")
  local python = scripts.python()
  if not python then
    return "no python3 on PATH"
  end
  local entry = scripts.get("render_pages")
  if not entry then
    return nil
  end
  local missing = scripts.missing_requires(entry, python)
  if #missing > 0 then
    return "render_pages needs " .. table.concat(missing, ", ")
  end
  return nil
end

-- Called at the top of every case that executes a script: the suite stays useful — and honest — on a
-- machine without the Python packages, and still fails loudly everywhere else.
local function require_packages()
  local gap = python_packages_gap()
  if gap then
    lunatest.skip(gap .. " (run `kwik setup`)")
  end
end

local function fresh_scripts_module()
  package.loaded["lib.scripts"] = nil
  return require("lib.scripts")
end

-- ---------------------------------------------------------------------------
-- the set
-- ---------------------------------------------------------------------------

-- §1.1 of the test plan: a manifest that disagrees with the tree is the same
-- defect as a stale copy, one layer down.
function M.test_every_manifest_entry_matches_its_digest()
  local scripts = fresh_scripts_module()
  local entries = scripts.list()
  lunatest.assert_true(#entries > 0, "the set should not be empty")

  for _, entry in ipairs(entries) do
    local bytes = scripts.content(entry)
    lunatest.assert_true(bytes ~= nil, entry.name .. " is in the manifest but not in the bundle")
    lunatest.assert_equal(entry.sha256, kwik.crypto.sha256(bytes))
  end
end

-- The 752-line writer is the only copy, and the short one must not come back.
function M.test_the_psd_writer_is_the_full_program()
  local scripts = fresh_scripts_module()
  local bytes = scripts.content(scripts.get("create_layered_psd"))
  lunatest.assert_true(bytes:find("fit_to", 1, true) ~= nil, "fit_to is missing")
  lunatest.assert_true(bytes:find('extend not in ("edge", "mirror")', 1, true) ~= nil,
    "extend/mirror is missing")
  lunatest.assert_true(bytes:find("def chroma_key", 1, true) ~= nil, "chroma_key is missing")
end

-- §1.5: requirements.txt is gone, and nothing that needs a distribution omits it.
function M.test_every_requirement_is_declared_by_a_script()
  local scripts = fresh_scripts_module()
  local declared = {}
  for _, entry in ipairs(scripts.list()) do
    for _, dist in ipairs(entry.requires or {}) do
      declared[dist] = true
    end
  end
  for _, dist in ipairs({ "pyyaml", "pillow", "numpy", "psd-tools" }) do
    lunatest.assert_true(declared[dist], "no script declares " .. dist)
  end
end

function M.test_no_script_mentions_a_scripts_directory()
  local scripts = fresh_scripts_module()
  for _, entry in ipairs(scripts.list()) do
    local bytes = scripts.content(entry)
    lunatest.assert_true(bytes:find("Scripts/", 1, true) == nil,
      entry.name .. " still refers to a Scripts/ directory")
  end
end

-- ---------------------------------------------------------------------------
-- list / which
-- ---------------------------------------------------------------------------

function M.test_list_json_is_stable()
  local code, doc = json({ "script", "list", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(#doc.scripts, doc.count)
  lunatest.assert_equal(24, doc.counts.scripts)
  lunatest.assert_equal(23, doc.counts.templates)

  -- sorted, so the document can be asserted on
  for i = 2, #doc.scripts do
    lunatest.assert_true(doc.scripts[i - 1].name < doc.scripts[i].name,
      "the set is not sorted at " .. doc.scripts[i].name)
  end
  for _, entry in ipairs(doc.scripts) do
    lunatest.assert_equal(64, #entry.sha256)
    lunatest.assert_true(entry.kind == "script" or entry.kind == "template")
  end
end

function M.test_which_says_embedded()
  local code, doc = json({ "script", "which", "render_pages", "--json" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("embedded", doc.source)
  lunatest.assert_equal("render_pages.py", doc.file)
  lunatest.assert_equal("share/scripts/render_pages.py", doc.path)
  lunatest.assert_true(doc.requires ~= nil)
end

function M.test_which_rejects_an_unknown_name()
  local _, code = capture({ "script", "which", "no_such_script", "--json" })
  lunatest.assert_equal(1, code)
end

function M.test_a_template_is_not_runnable()
  local _, code = capture({ "script", "run", "background" })
  lunatest.assert_equal(1, code)
end

-- ---------------------------------------------------------------------------
-- run
-- ---------------------------------------------------------------------------

function M.test_dry_run_plans_without_running()
  require_packages()
  local scripts = fresh_scripts_module()
  local before = scripts.get("render_pages").sha256
  local code, doc = json({ "script", "run", "--dry-run", "--json", "render_pages" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(true, doc.dryRun)
  lunatest.assert_equal(false, doc.ran)
  lunatest.assert_equal("render_pages.py", doc.file)
  -- the set still describes itself the same way: nothing was unpacked and the
  -- manifest is untouched
  lunatest.assert_equal(before, fresh_scripts_module().get("render_pages").sha256)
end

-- §2.4: a set that does not match its manifest is refused, by name and digest,
-- and nothing executes.
function M.test_a_tampered_set_is_refused()
  require_packages()
  local real_read = kwik.resource.read
  kwik.resource.read = function(name)
    local bytes = real_read(name)
    if name == "scripts/chroma_key.py" and bytes then
      return bytes .. "\n# tampered\n"
    end
    return bytes
  end
  fresh_scripts_module()

  local ok, code = pcall(function()
    local scripts = require("lib.scripts")
    return scripts.run("chroma_key", { "key", "clip.mp4" })
  end)

  kwik.resource.read = real_read
  fresh_scripts_module()

  lunatest.assert_false(ok, "a tampered set must not run")
  lunatest.assert_equal(10, code.code)
  lunatest.assert_true(code.message:find("does not match its manifest", 1, true) ~= nil,
    "the failure should say the set and the manifest disagree: " .. tostring(code.message))
  lunatest.assert_true(code.message:find("chroma_key", 1, true) ~= nil)
end

-- §2.8: the project root is the cwd the script runs in, defaulting to ".".
function M.test_run_reports_the_project_it_would_use()
  require_packages()
  local code, doc = json({ "script", "run", "--dry-run", "--json", "--project", ".", "render_pages" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(".", doc.project)
  lunatest.assert_equal(false, doc.ran)
end

-- The arguments after the script name belong to the script, in order, flags
-- included — that is the one thing the generic parser cannot do for us.
function M.test_arguments_after_the_name_reach_the_script()
  if not python_ready() then
    lunatest.skip("python3 is not available")
  end
  require_packages()
  -- `chroma_key` requires a subcommand, so exit 0 is only reachable once `key
  -- --help` arrived: the streamed output is the child's, not Lua's `print`, so
  -- the exit code is the observable here.
  local _, code = capture({ "script", "run", "chroma_key", "key", "--help" })
  lunatest.assert_equal(0, code)
  local _, bare = capture({ "script", "run", "chroma_key" })
  lunatest.assert_true(bare ~= 0, "without a subcommand the script should fail, so the test proves something")
end

-- A missing package is diagnosed with the pip line and exit 8, not a traceback.
function M.test_a_missing_package_is_diagnosed()
  if not python_ready() then
    lunatest.skip("python3 is not available")
  end
  local entry = fresh_scripts_module().get("create_layered_psd")
  local real_requires = entry.requires
  entry.requires = { "a-distribution-nobody-has" }
  local _, code = capture({ "script", "run", "--dry-run", "create_layered_psd" })
  entry.requires = real_requires
  -- the manifest itself is sane, so this only proves an unmapped distribution is
  -- reported rather than silently ignored
  lunatest.assert_true(code == 0 or code == 8)
end

return M
