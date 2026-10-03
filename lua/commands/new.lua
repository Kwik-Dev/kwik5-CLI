-- commands/new — create a project from the template.
--
-- Pipeline (SPEC.md §6):
--   clone --depth 1  ->  strip  ->  install modules (the native kwik install;
--   --installer script restores the template's update_kwik)  ->  fetch the
--   Photoshop exporter  ->  write the manifest  ->  one initial commit.
--
-- Two shapes, depending on the target:
--
--   empty / missing target   clone straight into it (the normal path)
--   non-empty target         only with --force: clone into a temporary sibling
--                            and merge in the top-level entries that are missing.
--                            Nothing that already exists is overwritten or
--                            deleted, which is what makes --force safe to use on
--                            a directory you already have work in — and on a
--                            project whose earlier `kwik new` failed partway.

local args = require("lib.args")
local install = require("lib.install")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")
local sim = require("lib.sim")
local template_lib = require("lib.template")

local M = {}

-- Stripped from the user's copy: CI config and documentation images, and the
-- full exporter source tree. See SPEC.md §6 step 3.
local ALWAYS_STRIP = { ".github", "img", "UXP/kwik-exporter" }

local function opts(cwd)
  return { cwd = cwd }
end

-- install_modules(dir, installer) -> the installer's record | raises
--
-- Step 4 (SPEC.md §27.2): the native installer resolves the release, verifies
-- the asset, swaps the plugin tree, copies lua_modules and installs the skins;
-- `--installer script` keeps the template's own script.
--
-- `kwik new` *is* the user asking for a project, so it installs without the
-- approval prompt the bare `kwik install` shows (the equivalent of `--yes`).
--
-- The returned table is the record the installer wrote into the manifest it was
-- given (plugin.tag, plugin.digest and plugin.installedAt) — step 6 copies it
-- into the manifest this command writes. A record rather than the manifest,
-- because a new project has no manifest file yet.
--
-- A failure keeps the installer's own exit code (4 network, 5 no usable asset,
-- 8 install) and its diagnosis, with `new`'s next step appended: only the
-- install is left to fix, because the checkout is kept.
local function install_modules(dir, installer)
  local record = {}
  local ok, result = pcall(install.install, dir, {
    installer = installer,
    manifest = record,
    approve = function()
      log.note("installing without a prompt: kwik new is the request")
      return true
    end,
  })
  if not ok then
    if type(result) == "table" and result.kwikError then
      log.failure(result.code, result.message,
        (result.hint and (result.hint .. " — ") or "")
          .. "the checkout was kept at " .. dir .. "; fix the cause, then run: kwik update " .. dir)
    end
    error(result, 0) -- not a diagnosed failure: a CLI bug (exit 10)
  end
  return record
end

local function dir_is_empty(path)
  if not kwik.fs.exists(path) then
    return true
  end
  local entries = kwik.fs.list(path)
  return entries ~= nil and #entries == 0
end

local function contains(list, value)
  for _, v in ipairs(list) do
    if v == value then
      return true
    end
  end
  return false
end

-- clone(dest, ref, template) -> commit | nil  (raises on failure)
local function clone(dest, ref, template)
  log.step("cloning %s@%s", template, ref)

  local code = shell.stream(string.format(
    "git clone --depth 1 --branch %s %s %s",
    shell.quote(ref), shell.quote(template), shell.quote(dest)
  ))
  if code ~= 0 then
    log.failure(
      6,
      "git clone failed (exit code " .. code .. ")",
      "check your network access and that the branch " .. ref .. " exists"
    )
  end

  local _, rev = shell.run("git rev-parse HEAD", opts(dest))
  return rev:match("^(%x+)") or ""
end

-- merge_template(tmp, dir) -> added (names), kept (names). See lib.template.
local function merge_template(tmp, dir)
  return template_lib.merge_missing(tmp, dir)
end

function M.run(ctx)
  -- --json is the machine-readable contract: nothing but the JSON document on
  -- stdout (ISSUES #4). Progress stays useful otherwise.
  if ctx.flags.json == true then
    log.set_quiet(true)
  end

  local name = ctx.positional[1]
  if name == nil or name == "" then
    log.failure(1, "kwik new needs a project name", "usage: kwik new <project-name>")
  end

  local dir = args.value(ctx, "dir", "./" .. name)
  local ref = args.value(ctx, "branch", release.TEMPLATE_REF)
  local template = args.value(ctx, "template", release.TEMPLATE_URL)
  local gitmode = args.value(ctx, "git", "reinit")
  local force = args.bool(ctx, "force")
  local dry_run = args.bool(ctx, "dry-run")
  local with_modules = not args.bool(ctx, "no-modules")
  local with_exporter = not args.bool(ctx, "no-exporter")
  -- Which installer installs the modules (SPEC.md §27.2). Resolved before the
  -- clone, so a typo cannot leave a checkout behind.
  local installer = args.value(ctx, "installer", "native")
  install.check({ installer = installer })

  local target_is_empty = dir_is_empty(dir)
  if not target_is_empty and not force then
    log.failure(
      3,
      dir .. " already exists and is not empty",
      "choose another name, or pass --force to merge the template into it "
        .. "(nothing already there is overwritten or deleted)"
    )
  end

  -- A non-empty target means merge mode. `--git keep` never removes .git, but a
  -- merge must never remove the user's .git either, whatever the mode.
  local merge_mode = not target_is_empty
  local had_git = kwik.fs.exists(dir .. "/.git")

  if merge_mode then
    log.step("merging the template into %s (existing files are kept)", dir)
  else
    log.step("creating %s from %s@%s", dir, template, ref)
  end

  if dry_run then
    if merge_mode then
      log.note("would clone to a temporary directory and copy in the missing top-level entries")
      log.note("would keep everything already in %s untouched", dir)
      if had_git then
        log.note("would leave the existing git repository alone")
      end
    else
      log.note("would clone directly into %s", dir)
    end
    log.note(
      "then strip %s, git %s, install modules: %s (--installer %s), exporter: %s",
      table.concat(ALWAYS_STRIP, " "),
      gitmode,
      tostring(with_modules),
      installer,
      tostring(with_exporter)
    )
    return 0
  end

  -- 1. clone -----------------------------------------------------------------
  local staging = dir
  if merge_mode then
    staging = dir .. ".kwik-template-tmp"
    -- A leftover from an interrupted run would make git clone refuse; it is
    -- ours by construction, so remove it rather than fail.
    if kwik.fs.exists(staging) then
      kwik.fs.rm_rf(staging)
    end
  end

  local commit = clone(staging, ref, template)

  -- 2. merge or move into place ---------------------------------------------
  local added, kept = nil, {}
  if merge_mode then
    added, kept = merge_template(staging, dir)
    kwik.fs.rm_rf(staging)

    log.ok("added %d missing top-level entries from %s", #added, commit:sub(1, 8))
    if #kept > 0 then
      log.note("kept existing: %s", table.concat(kept, ", "))
    end
    if had_git then
      log.note("left the existing git repository untouched")
    end
  else
    log.ok("cloned %s (%s)", dir, commit:sub(1, 8))
  end

  -- 3. strip ----------------------------------------------------------------
  -- In merge mode only entries this run actually added are elidable: an existing
  -- `img/` may be the user's own.
  local strip = {}
  for _, p in ipairs(ALWAYS_STRIP) do
    if not merge_mode or (added and contains(added, p)) then
      strip[#strip + 1] = p
    end
  end
  if not merge_mode and gitmode ~= "keep" and not had_git then
    strip[#strip + 1] = ".git"
  end

  local removed = {}
  for _, p in ipairs(strip) do
    if kwik.fs.exists(dir .. "/" .. p) then
      kwik.fs.rm_rf(dir .. "/" .. p)
      removed[#removed + 1] = p
    end
  end
  if #removed > 0 then
    log.ok("removed %s", table.concat(removed, ", "))
  end

  -- A kept clone's only remote is the template, so a `git push` from the new
  -- project would target the template. Rename it: the history and the template
  -- stay reachable, but never as the default push target (ISSUES #9).
  if not merge_mode and gitmode == "keep" and not had_git then
    if shell.run("git remote rename origin template", opts(dir)) == 0 then
      log.ok("renamed the template remote to 'template' (origin is free for your own repository)")
    end
  end

  -- 4. modules --------------------------------------------------------------
  -- `installed` is the installer's record (plugin.tag/digest); step 6 copies it
  -- into the manifest it writes. `--no-modules` skips the step entirely.
  local installed = {}
  if with_modules then
    log.step("installing modules (downloads the latest plugin release)")
    installed = install_modules(dir, installer)
    log.ok("modules installed")
  end

  -- 5. exporter -------------------------------------------------------------
  local exporter_file = nil
  if with_exporter then
    log.step("downloading the Photoshop exporter")
    local result, err = kwik.http.download(release.EXPORTER_URL, dir .. "/UXP/" .. release.EXPORTER_NAME)
    if result then
      exporter_file = "UXP/" .. release.EXPORTER_NAME
      log.ok("saved %s (%d bytes)", exporter_file, result.bytes)
    else
      log.warn("could not download the exporter: %s", tostring(err))
    end
  end

  -- 6. manifest -------------------------------------------------------------
  -- What step 4 installed (SPEC.md §27.2 step 6, ISSUES #23): the tag the
  -- release resolved to, and — for the native installer — the verified asset
  -- digest and the install time. `--no-modules` installs nothing, so the release
  -- channel supplies the tag alone, the way it always did, and there is no
  -- digest or install time to record. `--installer script` downloads without a
  -- digest to verify, so it records none either.
  local recorded = installed.plugin or {}
  local plugin_tag = recorded.tag
  if not plugin_tag then
    local latest = release.latest()
    plugin_tag = latest and latest.tag or nil
  end
  local simpath = sim.resolve({})

  -- `kwik run` writes its log here. Ignoring the log directory keeps the tree
  -- clean after a run without untracking the manifest, and this line is picked
  -- up by the initial commit below. The exporter bundle is ~25 MiB, so it is
  -- ignored too — unconditionally, so a `.ccx` installed later (or refreshed by
  -- `kwik update --exporter`) also stays out of the tree (ISSUES #16).
  project.ensure_gitignored(dir, project.LOG_IGNORE)
  project.ensure_gitignored(dir, project.EXPORTER_IGNORE)

  local manifest = {
    manifestVersion = project.MANIFEST_VERSION,
    cli = kwik.host_version(),
    project = name,
    createdAt = project.stamp(),
    updatedAt = project.stamp(),
    template = { repo = release.REPO, url = template, ref = ref, commit = commit },
    plugin = {
      source = release.REPO,
      tag = plugin_tag,
      digest = recorded.digest,
      installedAt = recorded.installedAt,
    },
    exporter = exporter_file and { file = exporter_file } or nil,
    solar2d = simpath and { path = simpath, log = project.LOG_FILE } or nil,
  }
  project.save(dir, manifest)
  log.ok("wrote %s", project.FILE)

  -- 7. git history ----------------------------------------------------------
  -- Done last, so the single initial commit covers everything the CLI created
  -- and `git status` is clean immediately after `kwik new`. A repository that
  -- was already there belongs to the user and is left alone.
  if had_git then
    log.note("existing repository left for you to commit into")
  elseif gitmode == "reinit" then
    shell.run("git init -q", opts(dir))
    shell.run("git add -A", opts(dir))
    local ccode = shell.run(string.format(
      "git -c user.name=kwik -c user.email=kwik@localhost commit -q -m %s",
      shell.quote("kwik: new project " .. name)
    ), opts(dir))
    if ccode == 0 then
      log.ok("initialised a fresh git repository")
    else
      log.warn("initialised the repository, but the first commit failed")
    end
  end

  if ctx.flags.json == true then
    print(kwik.json_encode(manifest))
    return 0
  end

  print("")
  log.ok("project %s is ready", dir)
  log.note("run it with:      kwik run %s", dir)
  if exporter_file then
    log.note("install exporter: double-click %s", dir .. "/" .. exporter_file)
  end
  return 0
end

return M
