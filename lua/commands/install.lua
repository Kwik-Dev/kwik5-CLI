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

local INSTALLERS = { native = true, script = true }

-- The short digest form the prompt and the plan use; the full one goes to the
-- manifest and the JSON document.
local function short(digest)
  return tostring(digest):sub(1, 12)
end

-- options(ctx) -> opts, or a diagnosed usage failure (exit 1)
--
-- The flags that only one installer can honour are refused rather than ignored:
-- the template's script always takes /releases/latest, always writes the skins
-- and knows nothing about a local tarball, so asking it for the opposite would
-- silently do something else.
local function options(ctx)
  local installer = args.value(ctx, "installer", "native")
  if not INSTALLERS[installer] then
    log.failure(1, "unknown installer " .. tostring(installer), USAGE)
  end

  local tag = args.value(ctx, "tag")
  if tag and not tag:match("^[%w][%w%.%-_]*$") then
    log.failure(1, string.format("%q is not a usable tag", tag), "tags look like 20260518-1743")
  end
  if tag and args.value(ctx, "plugin") then
    log.failure(1, "--tag and --plugin name two different sources", USAGE)
  end

  if installer == "script" then
    local conflicts = {
      { tag, "--tag" },
      { args.value(ctx, "plugin"), "--plugin" },
      { args.bool(ctx, "no-modules") and true, "--no-modules" },
      { args.bool(ctx, "no-skins") and true, "--no-skins" },
    }
    for _, conflict in ipairs(conflicts) do
      if conflict[1] then
        log.failure(1, "the script installer cannot honour " .. conflict[2],
          "use --installer native, which pins, verifies and can skip either half")
      end
    end
  end

  return {
    tag = tag,
    plugin = args.value(ctx, "plugin"),
    installer = installer,
    modules = not args.bool(ctx, "no-modules"),
    skins = not args.bool(ctx, "no-skins"),
    force = args.bool(ctx, "force"),
    dry_run = args.bool(ctx, "dry-run"),
  }
end

-- ask(ctx, plan) -> bool
--
-- Step 0 of SPEC.md §27.2. The prompt names the release (or the local tarball),
-- the digest, the plugin target and the skins directory. It goes to stderr so
-- `--json` keeps stdout to the document alone (ISSUES #4), and it is only ever
-- reached when there is work to do: `lib.install` skips it for `--dry-run` and
-- for an install the manifest already records.
local function ask(ctx, plan)
  if args.bool(ctx, "yes") then
    log.note("--yes: installing without a prompt")
    return true
  end

  local what
  if plan.tag then
    what = "release " .. plan.tag
  elseif plan.pluginTarball then
    what = tostring(plan.pluginTarball)
  elseif plan.command then
    what = "the template installer (" .. tostring(plan.command) .. ")"
  else
    what = "the template installer"
  end
  local lines = {
    "about to install " .. what,
    "  digest  " .. (plan.digest and short(plan.digest) or "(none)"),
    "  plugin  " .. plan.plugin,
  }
  if plan.modules then
    lines[#lines + 1] = "  modules " .. install.modules_dir(plan.project)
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
      return ask(ctx, resolved)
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
