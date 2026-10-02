-- commands/install — install the plugin modules and the Simulator skins
-- (SPEC.md §27.2, the native port of the template's `update_kwik.sh`/`.bat`).
--
-- `kwik install` is the low-level verb: `kwik new` step 4 and `kwik update` do
-- the same work in their own context. It resolves the release, verifies the
-- plugin asset's sha256, swaps `Solar2D/lua_modules/kwiksher` only once the new
-- tree is complete, copies the release's other `lua_modules`, installs the four
-- Simulator skins, and records the tag and digest in the manifest.
--
-- Installing writes into the project *and* into the machine-global Skins
-- directory, so the command asks for approval first and the default answer is
-- no (D-E as revised). `--yes` accepts without a prompt, `--dry-run` never
-- prompts and writes nothing, and a stdin that cannot answer proceeds while
-- saying that it assumed yes.
--
-- Exit codes are SPEC.md §13's: 1 usage, 4 network or checksum, 5 no usable
-- release asset, 8 an install step failed, 9 not a kwik project.

local args = require("lib.args")
local install = require("lib.install")
local log = require("lib.log")

local M = {}

local USAGE = table.concat({
  "usage: kwik install [path] [--tag <tag>] [--plugin <file.tgz>] [--no-modules]",
  "[--no-skins] [--yes] [--force] [--dry-run] [--json] [--installer native|script]",
}, "\n       ")

-- The short digest form the plan uses; the full one goes to the manifest and the
-- JSON document.
local function short(digest)
  return tostring(digest):sub(1, 12)
end

-- options(ctx) -> opts, or a diagnosed usage failure (exit 1)
--
-- The flags are read here; the rule about which installer can honour which of
-- them lives in `lib.install.check`, which `kwik update` resolves its own flags
-- through too, so the two commands cannot drift (SPEC.md §27.2).
local function options(ctx)
  local opts = {
    tag = args.value(ctx, "tag"),
    plugin = args.value(ctx, "plugin"),
    installer = args.value(ctx, "installer", "native"),
    modules = not args.bool(ctx, "no-modules"),
    skins = not args.bool(ctx, "no-skins"),
    force = args.bool(ctx, "force"),
    dry_run = args.bool(ctx, "dry-run"),
  }
  install.check(opts)
  return opts
end

-- plan_lines(plan) — what `--dry-run` reports, since no step ran
local function plan_lines(plan)
  log.step("planning an install into %s", plan.project)
  if plan.installer == "script" then
    log.note("would run: %s", plan.command)
  else
    log.note("release: %s", plan.tag or ("local tarball " .. tostring(plan.pluginTarball)))
    if plan.digest then
      log.note("digest:  %s", short(plan.digest))
    end
    log.note("plugin:  %s", plan.plugin)
    if plan.modules then
      log.note("modules: %s", install.modules_dir(plan.project))
    end
    if plan.skins then
      log.note("skins:   %s", plan.skinsDir)
    end
  end
  if plan.upToDate then
    log.note("%s is already installed; --force would reinstall it", tostring(plan.tag))
  end
  log.note("dry run: nothing was written")
end

function M.run(ctx)
  -- `--json` is the machine-readable contract: nothing but the JSON document on
  -- stdout (ISSUES #4). Progress and the prompt stay on stderr.
  if ctx.flags.json == true then
    log.set_quiet(true)
  end

  if args.bool(ctx, "help") or args.bool(ctx, "h") then
    print(USAGE)
    return 0
  end

  local opts = options(ctx)
  local report, plan = install.install(ctx.positional[1] or ".", {
    tag = opts.tag,
    plugin = opts.plugin,
    installer = opts.installer,
    modules = opts.modules,
    skins = opts.skins,
    force = opts.force,
    dry_run = opts.dry_run,
    approve = function(resolved)
      return install.ask(ctx, resolved)
    end,
  })

  if ctx.flags.json == true then
    print(kwik.json_encode(report))
    return 0
  end

  -- The steps are logged as they happen (`lib.install`); a dry run logs the plan
  -- instead, because no step ran.
  if opts.dry_run then
    plan_lines(plan)
  end
  return 0
end

return M
