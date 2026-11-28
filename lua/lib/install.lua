-- lib.install — installing the plugin modules and the Simulator skins.
--
-- The native installer (SPEC.md §27.2, D-E as revised): resolve the release,
-- verify the asset's sha256, extract into a temporary tree and swap
-- `Solar2D/lua_modules/kwiksher` only once the new tree is complete, copy the
-- release's other `lua_modules`, install the four Simulator skins, and record the
-- tag and digest in the manifest. There is no script path: the template's
-- `update_kwik.sh` / `.bat` were retired (Q5), so `--installer script` is gone.
--
-- Nothing is written before the caller approves: `install()` resolves a plan,
-- offers it to `opts.approve`, and only then touches the project (step 0 of
-- SPEC.md §27.2 — installing also writes into the machine-global skins
-- directory, which is what makes `--yes` mean something, ISSUES #7).
--
-- `kwik install`, `kwik update` and `kwik new` all come through here. The two
-- pieces of their shared surface live here too, so the three cannot drift:
-- `check()` validates the source flags, and `ask()` is the approval prompt. A
-- caller that owns its manifest instead of reading the file passes
-- `opts.manifest` (SPEC.md §27.2 step 6) — see `install()`.
--
-- Exit codes are SPEC.md §13's: 1 usage, 4 network or checksum, 5 no usable
-- release asset, 8 an install step failed, 9 not a kwik project.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")

local M = {}

M.PLUGIN_DIR = "Solar2D/lua_modules/kwiksher"
M.MODULES_DIR = "Solar2D/lua_modules"

-- Everything the installer stages lives under here, inside the project, so the
-- final swap is a same-filesystem move. Both directories are removed on every
-- exit path, including a failure.
M.SCRATCH = ".kwik/tmp"
M.STAGING = M.SCRATCH .. "/install"

-- The plugin's own entry file. `kwik new` and `doctor` check the same path, and
-- it is the post-condition of the swap: a tree without it is not installed.
M.ENTRY = "kwik.lua"

-- The source tarball's `Scripts/<source>` becomes the Simulator's
-- `Skins/<dest>`: the script drops the `_mac` suffix, and the result is the name
-- `kwik doctor` looks for (its SKINS list is the same four names).
M.SKINS = {
  { source = "kwikEditorLandscape_mac.lua", dest = "kwikEditorLandscape.lua" },
  { source = "kwikEditorLandscape2x_mac.lua", dest = "kwikEditorLandscape2x.lua" },
  { source = "kwikEditorPortrait_mac.lua", dest = "kwikEditorPortrait.lua" },
  { source = "kwikEditorPortrait2x_mac.lua", dest = "kwikEditorPortrait2x.lua" },
}

function M.plugin_dir(root)
  return root .. "/" .. M.PLUGIN_DIR
end

function M.modules_dir(root)
  return root .. "/" .. M.MODULES_DIR
end

function M.staging_dir(root)
  return root .. "/" .. M.STAGING
end

-- scratch_dir(root) -> the directory the staging tree lives in. It is removed
-- with it when nothing else is left in it, so a finished install leaves no trace.
function M.scratch_dir(root)
  return root .. "/" .. M.SCRATCH
end

-- skins_dir() -> the Simulator's machine-global Skins directory. A module
-- function rather than a direct call, so a test can point the installer at a
-- scratch directory instead of the user's own (~/Library/…/Skins).
function M.skins_dir()
  return kwik.skins_dir()
end

-- The short digest form the reports and prompts use; the full one stays in the
-- JSON document and the manifest.
local function short(digest)
  return tostring(digest):sub(1, 12)
end

-- ---------------------------------------------------------------------------
-- the command surface (`kwik install`, `kwik update`, `kwik new`)
-- ---------------------------------------------------------------------------

-- check(opts) -> raises exit 1 for a bad source flag combination--
-- The flags are validated rather than ignored, so a typo cannot silently do
-- something else. The rule lives here because all three commands offer the same
-- flags (SPEC.md §27.2).
--
-- opts.tag        the release to pin; opts.plugin a local tarball instead
-- opts.modules / opts.skins   false for --no-modules / --no-skins
function M.check(opts)
  if opts.tag and not opts.tag:match("^[%w][%w%.%-_]*$") then
    log.failure(1, string.format("%q is not a usable tag", opts.tag), "tags look like 20260518-1743")
  end
  if opts.tag and opts.plugin then
    log.failure(1, "--tag and --plugin name two different sources",
      "usage: --tag <tag> or --plugin <file.tgz>")
  end
  -- `--frozen` is "install exactly the pins" (§9.6.3), so it cannot be combined
  -- with a flag that names a different source.
  if opts.frozen then
    if opts.tag or opts.plugin then
      log.failure(1, "--frozen installs the manifest's pins, so it cannot take --tag or --plugin",
        "run without --frozen to choose a release, or drop the flag to install the pins")
    end
  end
end

-- reject_removed(ctx): `--installer` was removed with the template's script.
--
-- Silently ignoring a flag that once selected a different installer would make a
-- `--installer script` invocation look like it worked, so it is a usage error.
function M.reject_removed(ctx)
  if args.value(ctx, "installer") ~= nil then
    log.failure(1, "--installer was removed",
      "the native installer is the only path now; delete the flag")
  end
end

-- ask(ctx, plan) -> bool
--
-- Step 0 of SPEC.md §27.2. The prompt names the release (or the local tarball),
-- the digest, the plugin target and the skins directory. It goes to stderr so
-- `--json` keeps stdout to the document alone (ISSUES #4), and it is only ever
-- reached when there is work to do: `install()` skips it for `--dry-run` and
-- for an install the manifest already records.
function M.ask(ctx, plan)
  if args.bool(ctx, "yes") then
    log.note("--yes: installing without a prompt")
    return true
  end

  local what
  if plan.tag then
    what = "release " .. plan.tag
  elseif plan.pluginTarball then
    what = tostring(plan.pluginTarball)
  else
    what = "the latest plugin release"
  end
  local lines = {
    "about to install " .. what,
    "  digest  " .. (plan.digest and short(plan.digest) or "(none)"),
    "  plugin  " .. plan.plugin,
  }
  if plan.modules then
    lines[#lines + 1] = "  modules " .. M.modules_dir(plan.project)
  end
  if plan.skins then
    lines[#lines + 1] = "  skins   " .. plan.skinsDir
  end
  io.stderr:write(table.concat(lines, "\n") .. "\n")
  io.stderr:write("install? [y/N] ")

  local answer = io.read("*l")
  if answer == nil then
    -- No terminal, or nothing to read: proceed, and say so. It goes to stderr
    -- with the prompt, so `--json` still reports the assumption.
    io.stderr:write("\nstdin gave no answer; assuming yes\n")
    return true
  end
  return answer:match("^%s*[yY]") ~= nil
end

-- ---------------------------------------------------------------------------
-- the plan (reads: the manifest and, unless --plugin, the release API)
-- ---------------------------------------------------------------------------

-- up_to_date(root, manifest, plan, opts) -> bool, reason
--
-- Skip when the manifest already names this tag, the plugin tree is there and
-- the recorded digest agrees. A release whose asset was re-uploaded under the
-- same tag has a different digest and must be reinstalled (ISSUES #23), which is
-- the point of recording it. The wanted skins count as installed too, so
-- `kwik install` repairs a machine whose Skins directory lost a file. `--force`
-- asks for the work regardless. `reason` says why the plan is not a no-op, which
-- is what a `--json` caller reads.
local function up_to_date(root, manifest, plan, opts)
  if opts.force then
    return false, nil
  end

  local installed = manifest.plugin or {}
  if installed.tag ~= plan.tag then
    return false, nil
  end
  if not kwik.fs.is_file(M.plugin_dir(root) .. "/" .. M.ENTRY) then
    return false, "the plugin tree is missing"
  end
  if installed.digest and plan.digest and installed.digest ~= plan.digest then
    return false, "content changed for tag " .. tostring(plan.tag)
  end
  if plan.skins then
    for _, skin in ipairs(M.SKINS) do
      if not kwik.fs.is_file(plan.skinsDir .. "/" .. skin.dest) then
        return false, "skins are missing"
      end
    end
  end
  return true, nil
end

-- plan(root, opts, manifest) -> the resolved plan (raises on a failure)
--
-- opts.tag       pin one release
-- opts.plugin    install a local tarball instead (steps 1-2 skipped)
-- opts.modules / opts.skins   false for `--no-modules` / `--no-skins`
-- opts.force / opts.dry_run
function M.plan(root, opts, manifest)
  local plan = {
    project = root,
    plugin = M.plugin_dir(root),
    modules = opts.modules ~= false,
    skins = opts.skins ~= false,
    skinsDir = M.skins_dir(),
    dryRun = opts.dry_run and true or false,
  }

  if opts.plugin then
    if not kwik.fs.is_file(opts.plugin) then
      log.failure(1, "no such plugin tarball: " .. tostring(opts.plugin),
        "usage: kwik install [path] --plugin <file.tgz>")
    end
    plan.source = "plugin"
    plan.pluginTarball = opts.plugin
    -- A local tarball has no release behind it, so there is no source tarball to
    -- take the modules and the skins from: this installs the plugin tree alone.
    plan.modules, plan.skins = false, false
    local digest = kwik.fs.sha256(opts.plugin)
    plan.digest = digest and digest.sha256 or nil
    return plan
  end

  local resolved, message, hint, code

  if opts.frozen then
    -- `--frozen` is the CI/agent mode (§9.6.3): never ask what the latest is,
    -- install exactly the pin the manifest records, and fail when the pin is
    -- missing or the release no longer publishes that exact asset.
    local pin = manifest and manifest.plugin or nil
    if not (pin and pin.tag and pin.digest) then
      log.failure(3, "this project has no pinned plugin to install",
        "run `kwik install` once without --frozen, or pin a tag with --tag")
    end

    resolved, message, hint, code = release.resolve({ tag = pin.tag })
    if not resolved then
      log.failure(code or 5, message, hint)
    end
    if resolved.asset.digest ~= pin.digest then
      log.failure(3, string.format("release %s publishes %s, but the manifest pins %s",
        tostring(pin.tag), tostring(resolved.asset.digest), tostring(pin.digest)),
        "nothing was installed; run `kwik update` to move the pin deliberately")
    end
  else
    resolved, message, hint, code = release.resolve({ tag = opts.tag })
    if not resolved then
      log.failure(code or 4, message, hint)
    end
  end
  -- `plugin` is the one source that never reaches the API; the other is
  -- `newest` (the B2 guard walked /releases) or `tag` (a pinned release).
  plan.source = resolved.source
  plan.repo = resolved.repo
  plan.tag = resolved.tag
  plan.digest = resolved.asset.digest
  plan.asset = { name = resolved.asset.name, url = resolved.asset.url, bytes = resolved.asset.size }
  plan.tarball = resolved.tarball_url
  plan.upToDate, plan.reason = up_to_date(root, manifest, plan, opts)
  return plan
end

-- ---------------------------------------------------------------------------
-- applying the plan (writes)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- where the third-party modules come from
-- ---------------------------------------------------------------------------

-- modules_in(dir) -> "dir/Solar2D/lua_modules" | nil
local function modules_in(dir)
  if dir and kwik.fs.is_dir(dir .. "/" .. M.MODULES_DIR) then
    return dir .. "/" .. M.MODULES_DIR
  end
  return nil
end

-- modules_source(staging, plan, source) -> dir | nil
--
-- The plugin tarball holds only the plugin; the *other* modules come from a
-- release **source** tarball, in this order:
--
--   1. the release's own (`source`, already extracted);
--   2. the **template** channel's — the repository the modules have always lived
--      in, and the one `kwik new` clones;
--   3. nothing: keep the set the project already has, with a warning.
--
-- Step 2 exists because a plugin release can publish the plugin and no modules at
-- all. `Kwik-Dev/kwik5-plugin` has no `Solar2D/lua_modules` in any commit, and it
-- was private, so the unauthenticated release lookup could not see it and fell
-- back to the template's legacy release — which does carry them. The day the
-- repository became public (issue #21) the plugin's own release won the lookup and
-- every `kwik install` and `kwik new` died at step 4, exit 8, on a missing
-- directory. Failing a whole install because a *refresh* cannot be fetched is the
-- wrong trade: the project already holds a complete set from its clone or from its
-- previous install, and `--no-modules` would have produced the same tree.
local function modules_source(staging, plan, source)
  local from = modules_in(source)
  if from then
    return from
  end

  log.note("%s publishes no %s; asking the template channel",
    tostring(plan.tag or "the release"), M.MODULES_DIR)
  local resolved = release.resolve("template", {})
  if not (resolved and resolved.tarball_url) then
    log.warn("could not resolve a template release to take the modules from")
    log.warn("keeping this project's %s; nothing was refreshed", M.MODULES_DIR)
    return nil
  end

  local file = staging .. "/template-source.tgz"
  local dir = staging .. "/template-src"
  local got = kwik.http.download(resolved.tarball_url, file, { progress = not log.is_quiet() })
  if got and kwik.archive.extract(file, dir, { strip = 1 }) then
    from = modules_in(dir)
    if from then
      log.ok("%s from the template release %s", M.MODULES_DIR, tostring(resolved.tag))
      return from
    end
  end

  log.warn("the template release %s carries no %s either", tostring(resolved.tag), M.MODULES_DIR)
  log.warn("keeping this project's %s; nothing was refreshed", M.MODULES_DIR)
  return nil
end

-- stage_and_swap(root, plan, staging) -> {files, bytes, modules, skins}
--
-- Everything is downloaded and extracted inside `staging` first, so a failure
-- leaves the project exactly as it was: the plugin tree is replaced only once
-- its new copy is complete (SPEC.md §27.2 step 3). Only after both trees are
-- staged does this write to the project and the skins directory.
local function stage_and_swap(root, plan, staging)
  local tarball = plan.pluginTarball
  if not tarball then
    tarball = staging .. "/plugin.tgz"
    log.step("downloading %s", plan.asset.name)
    local result, err = kwik.http.download(plan.asset.url, tarball, {
      sha256 = plan.digest,
      progress = not log.is_quiet(),
    })
    if not result then
      log.failure(4, "cannot download " .. plan.asset.name .. ": " .. tostring(err),
        "the release is " .. tostring(plan.tag)
          .. "; retry, or install a local tarball with --plugin <file.tgz>")
    end
    log.ok("%s (%d bytes, sha256 %s)", plan.asset.name, result.bytes, short(result.sha256))
  end

  local plugin_tree = staging .. "/plugin"
  local extracted, err = kwik.archive.extract(tarball, plugin_tree)
  if not extracted then
    log.failure(8, "cannot extract " .. tarball .. ": " .. tostring(err),
      "the download is not a usable .tgz; retry, or install a local tarball with --plugin <file.tgz>")
  end
  if not kwik.fs.is_file(plugin_tree .. "/" .. M.ENTRY) then
    log.failure(8, tostring(tarball) .. " does not hold the plugin (no " .. M.ENTRY .. ")",
      "the release asset is not a plugin tarball; report it, or install --plugin <file.tgz>")
  end

  -- §16.2 step 3: what does the artifact say about itself? The tarball carries
  -- `version.txt` at its root since the plugin's own release workflow stamps it.
  --
  -- Both failures happen **before** the swap, so the project is untouched:
  --
  --   5  the asset does not declare the tag it was published under — it is not
  --      the thing the release says it is
  --   3  it declares a `requires.cli` floor this CLI cannot meet, which is a
  --      compatibility refusal rather than a broken download
  --
  -- An artifact that declares nothing is installed with a note: every release
  -- published before this landed has no version file, and refusing them would
  -- break the projects that already exist.
  local declared_file = plugin_tree .. "/version.txt"
  if kwik.fs.is_file(declared_file) then
    local declared = release.parse_version_file(kwik.fs.read(declared_file))
    if declared then
      if plan.tag and tostring(declared.version) ~= tostring(plan.tag) then
        log.failure(5, string.format(
          "the tarball says it is %s, but it was published as %s",
          tostring(declared.version), tostring(plan.tag)),
          "nothing was installed; the release asset and its tag disagree")
      end
      local met, detail = release.requirement_met(declared.requires_cli, kwik.host_version())
      if not met then
        log.failure(3, string.format("this plugin %s", tostring(detail)),
          string.format("kwik %s is too old; upgrade the CLI: kwik update", kwik.host_version()))
      end
      plan.declared = declared
    end
  else
    plan.noVersionFile = true
  end

  local source = nil
  if plan.modules then
    source = staging .. "/src"
    local file = staging .. "/source.tgz"
    log.step("downloading the release source tarball")
    local result, err = kwik.http.download(plan.tarball, file, { progress = not log.is_quiet() })
    if not result then
      log.failure(4, "cannot download the release source tarball: " .. tostring(err),
        "the release is " .. tostring(plan.tag) .. "; retry, or skip it with --no-modules --no-skins")
    end
    -- The source tarball has one wrapper directory (kwiksher-kwik5-project-
    -- template-<sha>/), which strip = 1 drops.
    local unpacked, xerr = kwik.archive.extract(file, source, { strip = 1 })
    if not unpacked then
      log.failure(8, "cannot extract the release source tarball: " .. tostring(xerr),
        "retry, or skip it with --no-modules --no-skins")
    end
  end

  local result = { files = extracted.files, bytes = extracted.bytes, modules = 0, skins = 0 }

  -- The plugin tree. The new tree is already complete in `staging`, so the old
  -- one is removed and the staged one renamed in — the project never holds a
  -- half-extracted plugin (SPEC.md §27.2 step 3).
  log.step("installing the plugin into %s", plan.plugin)
  kwik.fs.mkdir(M.modules_dir(root))
  kwik.fs.rm_rf(plan.plugin)
  local staged, serr = os.rename(plugin_tree, plan.plugin)
  if not staged then
    -- an unusual mount layout can refuse the rename; the copy is the slow path
    local copied, cerr = kwik.fs.copy_tree(plugin_tree, plan.plugin)
    if not copied then
      log.failure(8, "cannot install the plugin into " .. plan.plugin .. ": " .. tostring(cerr or serr),
        "check the directory's permissions, then retry")
    end
  end
  log.ok("%d file(s) in place", extracted.files)

  -- The release's other lua_modules, except kwiksher (which the plugin tarball
  -- just installed).
  if plan.modules then
    local from = modules_source(staging, plan, source)
    if from then
      log.step("copying lua_modules")
      kwik.fs.mkdir(M.modules_dir(root))
      local copied = {}
      for _, name in ipairs(kwik.fs.list(from) or {}) do
        if name ~= "kwiksher" then
          local ok, err = kwik.fs.copy_tree(from .. "/" .. name, M.modules_dir(root) .. "/" .. name)
          if not ok then
            log.failure(8, "cannot copy lua_modules/" .. name .. ": " .. tostring(err),
              "check the directory's permissions, then retry")
          end
          copied[#copied + 1] = name
          result.modules = result.modules + 1
        end
      end
      log.ok("%d module(s): %s", #copied, table.concat(copied, ", "))
    end
  end

  -- The skins, into the machine-global Skins directory (`--no-skins` is the
  -- opt-out the template's script never had — ISSUES #15/#17).
  -- The skins come from the **embedded set**, not from the release source
  -- tarball (D19): the template ships no `Scripts/`, so there is nothing there to
  -- copy, and the binary already carries these eight files in
  -- `share/scripts/`. Reading them from the manifest also means one digest per
  -- skin, verified before it is written.
  if plan.skins then
    local scripts = require("lib.scripts")
    log.step("installing %d Simulator skin(s) into %s", #M.SKINS, plan.skinsDir)
    kwik.fs.mkdir(plan.skinsDir)
    local installed = {}
    for _, skin in ipairs(M.SKINS) do
      local name = skin.source:gsub("%.lua$", "")
      local entry, gerr = scripts.get(name)
      local bytes
      if entry then
        bytes = scripts.content(entry)
      end
      if not bytes then
        log.failure(10, "the embedded set has no skin " .. skin.source .. ": "
          .. tostring(gerr or "not in the bundle"), "this is a CLI packaging bug")
      end
      local ok, err = kwik.fs.write(plan.skinsDir .. "/" .. skin.dest, bytes)
      if not ok then
        log.failure(8, "cannot install " .. skin.dest .. ": " .. tostring(err),
          "check the directory's permissions, then retry")
      end
      installed[#installed + 1] = skin.dest
      result.skins = result.skins + 1
    end
    log.ok("installed %s", table.concat(installed, ", "))
  end

  return result
end

-- save_manifest(root, manifest, opts) — step 6 of SPEC.md §27.2.
--
-- A caller that passed `opts.manifest` owns the file and writes it itself: `kwik
-- update` rewrites it after the install (and must not lose the digest recorded
-- here, ISSUES #23), and `kwik new` has not written one yet — it is still being
-- built — so the record goes into the table and nothing is written twice.
local function save_manifest(root, manifest, opts)
  if opts.manifest then
    return
  end
  project.save(root, manifest)
  log.ok("recorded %s in %s", manifest.plugin.digest and short(manifest.plugin.digest)
    or "the install", project.FILE)
end

-- cleanup(root): drop the staging tree, and the scratch directory it lives in
-- when nothing else is left in it, so a finished install leaves no trace.
local function cleanup(root)
  kwik.fs.rm_rf(M.staging_dir(root))
  local scratch = M.scratch_dir(root)
  if #(kwik.fs.list(scratch) or {}) == 0 then
    kwik.fs.rm_rf(scratch)
  end
end

-- apply(root, plan, opts, manifest) -> the step counts
local function apply(root, plan, opts, manifest)
  cleanup(root)          -- a leftover from an interrupted run is ours by construction
  kwik.fs.mkdir(M.staging_dir(root))

  local ok, result = pcall(stage_and_swap, root, plan, M.staging_dir(root))
  cleanup(root)          -- nothing outside the staging tree was touched until the swap
  if not ok then
    if type(result) == "table" and result.kwikError then
      error(result, 0) -- a diagnosed failure: keep its code and its text
    end
    log.failure(8, "module installation failed: " .. tostring(result),
      "the project was left as it was; fix the cause and retry")
  end

  -- step 6: the manifest records what was installed (ISSUES #23)
  manifest.plugin = manifest.plugin or {}
  manifest.plugin.repo = plan.repo or manifest.plugin.repo
  manifest.plugin.tag = plan.tag -- nil for --plugin: no release behind it
  manifest.plugin.digest = plan.digest
  manifest.plugin.installedAt = project.stamp()
  manifest.updatedAt = project.stamp()
  save_manifest(root, manifest, opts)

  result.saved = true
  return result
end

-- ---------------------------------------------------------------------------
-- install
-- ---------------------------------------------------------------------------

-- install(root, opts) -> report, plan
--
-- opts.approve is called with the plan once it is resolved and only when there
-- is work to do and it is not a dry run; a false answer cancels the install
-- (which is a success — nothing failed, and the plan is what the prompt showed).
-- The plan comes back too, so a command can report what a dry run would do.
--
-- opts.manifest is the caller's own manifest table: it replaces the manifest the
-- file holds, and the installer records plugin.tag/digest/installedAt in it
-- (step 6) without writing the file. `kwik new` installs into a fresh checkout
-- before it has written one, and `kwik update` rewrites the file itself; without
-- this, install() reads the project's manifest (exit 9 when there is none) and
-- writes the file back.
function M.install(root, opts)
  opts = opts or {}
  local manifest = opts.manifest or project.require_project(root) -- 9
  local plan = M.plan(root, opts, manifest)

  local report = {
    project = root,
    source = plan.source,
    tag = plan.tag,
    digest = plan.digest,
    asset = plan.asset,
    tarball = plan.tarball,
    plugin = plan.plugin,
    modules = plan.modules,
    skins = plan.skins,
    skinsDir = plan.skins and plan.skinsDir or nil,
    dryRun = plan.dryRun,
    upToDate = plan.upToDate and true or false,
    reason = plan.reason,
    changed = false,
  }

  if plan.upToDate then
    log.ok("%s is already installed (sha256 %s)", tostring(plan.tag), short(plan.digest))
    log.note("--force reinstalls it")
    return report, plan
  end

  if plan.dryRun then
    return report, plan
  end

  if opts.approve and not opts.approve(plan) then
    report.cancelled = true
    log.warn("nothing was installed")
    return report, plan
  end

  local applied = apply(root, plan, opts, manifest)
  report.changed = true
  report.files = applied.files
  report.moduleCount = applied.modules
  report.skinCount = applied.skins

  log.ok("installed %s", plan.tag and (plan.tag .. " (" .. short(plan.digest) .. ")")
    or tostring(plan.pluginTarball))
  return report, plan
end

return M
