-- lib.install — installing the plugin modules and the Simulator skins.
--
-- The native port of the template's `update_kwik.sh` / `.bat` (SPEC.md §27.2,
-- D-E as revised): resolve the release, verify the asset's sha256, extract into
-- a temporary tree and swap `Solar2D/lua_modules/kwiksher` only once the new
-- tree is complete, copy the release's other `lua_modules`, install the four
-- Simulator skins, and record the tag and digest in the manifest. The template's
-- script stays available as `--installer script`.
--
-- Nothing is written before the caller approves: `install()` resolves a plan,
-- offers it to `opts.approve`, and only then touches the project (step 0 of
-- SPEC.md §27.2 — installing also writes into the machine-global skins
-- directory, which is what makes `--yes` mean something, ISSUES #7).
--
-- Exit codes are SPEC.md §13's: 1 usage, 4 network or checksum, 5 no usable
-- release asset, 8 an install step failed, 9 not a kwik project.

local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")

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
-- opts.tag       pin one release (native installer only)
-- opts.plugin    install a local tarball instead (steps 1-2 skipped)
-- opts.installer "native" | "script"
-- opts.modules / opts.skins   false for `--no-modules` / `--no-skins`
-- opts.force / opts.dry_run
function M.plan(root, opts, manifest)
  local plan = {
    project = root,
    installer = opts.installer or "native",
    plugin = M.plugin_dir(root),
    modules = opts.modules ~= false,
    skins = opts.skins ~= false,
    skinsDir = M.skins_dir(),
    dryRun = opts.dry_run and true or false,
  }

  if plan.installer == "script" then
    plan.source = "script"
    plan.command = release.installer_command()
    return plan
  end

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

  local resolved, message, hint, code = release.resolve({ tag = opts.tag })
  if not resolved then
    log.failure(code or 4, message, hint)
  end
  -- "newest" (the B2 guard walked /releases) or "tag" (a pinned release);
  -- "plugin" and "script" are the two sources that never reach the API.
  plan.source = resolved.source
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

  local source = nil
  if plan.modules or plan.skins then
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
    local from = source .. "/" .. M.MODULES_DIR
    if not kwik.fs.is_dir(from) then
      log.failure(8, "the release source tarball has no " .. M.MODULES_DIR,
        "install without the modules: kwik install --no-modules")
    end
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

  -- The skins, into the machine-global Skins directory (`--no-skins` is the
  -- opt-out the template's script never had — ISSUES #15/#17).
  if plan.skins then
    local scripts = source .. "/Scripts"
    log.step("installing %d Simulator skin(s) into %s", #M.SKINS, plan.skinsDir)
    kwik.fs.mkdir(plan.skinsDir)
    local installed = {}
    for _, skin in ipairs(M.SKINS) do
      if not kwik.fs.is_file(scripts .. "/" .. skin.source) then
        log.failure(8, "the release source tarball has no Scripts/" .. skin.source,
          "install without the skins: kwik install --no-skins")
      end
      local ok, err = kwik.fs.copy_tree(scripts .. "/" .. skin.source, plan.skinsDir .. "/" .. skin.dest)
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

-- apply_script(root, plan, manifest) -> {files, modules, skins}
--
-- The fallback: the template's own script, exactly as `kwik new`/`kwik update`
-- ran it before (SPEC.md §27.2). It always installs everything, so the plan's
-- `--no-modules`/`--no-skins` are refused before this point, and it knows
-- nothing about digests.
local function apply_script(root, plan, manifest)
  log.step("running %s", plan.command)
  local code = shell.stream(plan.command, { cwd = root })
  if code ~= 0 then
    local reason, advice, exit_code = release.diagnose_install_failure(root)
    log.failure(
      exit_code or 8,
      "module installation failed (update_kwik exit code " .. code .. ")" .. (reason and (": " .. reason) or ""),
      advice or "check your network access"
    )
  end
  if not kwik.fs.is_file(M.plugin_dir(root) .. "/" .. M.ENTRY) then
    log.failure(8, "update_kwik finished but the plugin is still missing",
      "run it manually to see what happened: cd " .. root .. " && sh update_kwik.sh")
  end

  local latest = release.latest()
  manifest.plugin = manifest.plugin or {}
  if latest and latest.tag then
    manifest.plugin.tag = latest.tag
  end
  -- The script downloads without a digest to verify, so there is none to record
  -- (ISSUES #23); a stale one would claim a provenance the install does not have.
  manifest.plugin.digest = nil
  manifest.plugin.installedAt = project.stamp()
  manifest.updatedAt = project.stamp()
  project.save(root, manifest)

  return { files = nil, modules = nil, skins = nil, saved = true }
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
  if plan.installer == "script" then
    return apply_script(root, plan, manifest)
  end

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
  manifest.plugin.tag = plan.tag -- nil for --plugin: no release behind it
  manifest.plugin.digest = plan.digest
  manifest.plugin.installedAt = project.stamp()
  manifest.updatedAt = project.stamp()
  project.save(root, manifest)
  log.ok("recorded %s in %s", plan.digest and short(plan.digest) or "the install", project.FILE)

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
function M.install(root, opts)
  opts = opts or {}
  local manifest = project.require_project(root) -- 9
  local plan = M.plan(root, opts, manifest)

  local report = {
    project = root,
    installer = plan.installer,
    source = plan.source,
    tag = plan.tag,
    digest = plan.digest,
    asset = plan.asset,
    tarball = plan.tarball,
    command = plan.command,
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
