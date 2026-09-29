-- commands/new — create a project from the template.
--
-- Pipeline (SPEC.md §6):
--   clone --depth 1  ->  strip  ->  git reinit  ->  install modules via the
--   template's update_kwik script  ->  fetch the Photoshop exporter  ->  write
--   the manifest.

local args = require("lib.args")
local log = require("lib.log")
local project = require("lib.project")
local release = require("lib.release")
local shell = require("lib.shell")
local sim = require("lib.sim")

local M = {}

-- Stripped from the user's copy: CI config and documentation images, and the
-- full exporter source tree. See SPEC.md §6 step 3.
local ALWAYS_STRIP = { ".github", "img", "UXP/kwik-exporter" }

local function opts(cwd)
  return { cwd = cwd }
end

local function dir_is_empty(path)
  if not kwik.fs.exists(path) then
    return true
  end
  local entries = kwik.fs.list(path)
  return entries ~= nil and #entries == 0
end

function M.run(ctx)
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

  if not dir_is_empty(dir) and not force then
    log.failure(
      3,
      dir .. " already exists and is not empty",
      "choose another name, or pass --force to install into it"
    )
  end

  log.step("creating %s from %s@%s", dir, template, ref)

  if dry_run then
    log.note(
      "would clone, strip %s, git %s, install modules: %s, exporter: %s",
      table.concat(ALWAYS_STRIP, " "),
      gitmode,
      tostring(with_modules),
      tostring(with_exporter)
    )
    return 0
  end

  -- 1. clone -----------------------------------------------------------------
  local code = shell.stream(string.format(
    "git clone --depth 1 --branch %s %s %s",
    shell.quote(ref), shell.quote(template), shell.quote(dir)
  ))
  if code ~= 0 then
    log.failure(
      6,
      "git clone failed (exit code " .. code .. ")",
      "check your network access and that the branch " .. ref .. " exists"
    )
  end

  local commit = ""
  local _, rev = shell.run("git rev-parse HEAD", opts(dir))
  commit = rev:match("^(%x+)") or ""
  log.ok("cloned %s (%s)", dir, commit:sub(1, 8))

  -- 2. strip ----------------------------------------------------------------
  local strip = {}
  for _, p in ipairs(ALWAYS_STRIP) do
    strip[#strip + 1] = p
  end
  if gitmode ~= "keep" then
    strip[#strip + 1] = ".git"
  end
  for _, p in ipairs(strip) do
    if kwik.fs.exists(dir .. "/" .. p) then
      kwik.fs.rm_rf(dir .. "/" .. p)
    end
  end
  log.ok("removed %s", table.concat(strip, ", "))

  -- 3. modules --------------------------------------------------------------
  if with_modules then
    log.step("installing modules (downloads the latest plugin release)")
    code = shell.stream(release.installer_command(), opts(dir))
    if code ~= 0 then
      local reason, advice = release.diagnose_install_failure(dir)
      log.failure(
        8,
        "module installation failed (update_kwik exit code " .. code .. ")" .. (reason and (": " .. reason) or ""),
        advice or ("the checkout was kept at " .. dir .. "; fix the cause, then run: kwik update " .. dir)
      )
    end
    if not kwik.fs.is_file(dir .. "/Solar2D/lua_modules/kwiksher/kwik.lua") then
      log.failure(
        8,
        "update_kwik finished but Solar2D/lua_modules/kwiksher/kwik.lua is missing",
        "run it manually to see what happened: cd " .. dir .. " && sh update_kwik.sh"
      )
    end
    log.ok("modules installed")
  end

  -- 4. exporter -------------------------------------------------------------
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

  -- 5. manifest -------------------------------------------------------------
  local latest = release.latest()
  local simpath = sim.resolve({})

  -- `kwik run` writes its log here. Ignoring the log directory keeps the tree
  -- clean after a run without untracking the manifest, and this line is picked
  -- up by the initial commit below.
  project.ensure_gitignored(dir, project.LOG_DIR .. "/")

  local manifest = {
    manifestVersion = project.MANIFEST_VERSION,
    cli = kwik.host_version(),
    project = name,
    createdAt = project.stamp(),
    updatedAt = project.stamp(),
    template = { repo = release.REPO, url = template, ref = ref, commit = commit },
    plugin = { source = release.REPO, tag = latest and latest.tag or nil },
    exporter = exporter_file and { file = exporter_file } or nil,
    solar2d = simpath and { path = simpath, log = project.LOG_FILE } or nil,
  }
  project.save(dir, manifest)
  log.ok("wrote %s", project.FILE)

  -- 6. git history -----------------------------------------------------------
  -- Done last, so the single initial commit covers everything the CLI created
  -- and `git status` is clean immediately after `kwik new`.
  if gitmode == "reinit" then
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
