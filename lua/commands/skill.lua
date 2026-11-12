-- commands/skill — hand an agent the skill file, offline first.
--
-- Two copies exist on purpose: the one bundled in this binary (matches the binary's
-- version, works with no network) and the one the service serves at GET /v1/skill
-- (matches the deployed API). `update` compares them and never overwrites a file the
-- user edited without --force.
--
-- The cloud half of the document is generated from the same tool catalogue the API
-- serves at /v1/tools.json, so it cannot describe a tool that does not exist.

local args = require("lib.args")
local cloud = require("lib.cloud")
local log = require("lib.log")

local M = {}

local USAGE = [[
usage: kwik skill <command>

  print                          write the bundled skill to stdout
  install [--for claude|codex|pi|cursor] [--dir PATH]
                                 write it where that agent looks for skills
  update [--force] [--json]      compare with GET /v1/skill, then write
]]

-- Where each agent looks. A path here is a default, not a rule: --dir overrides.
local TARGETS = {
  claude = "/.claude/skills/kwik5",
  codex = "/.codex/skills/kwik5",
  pi = "/.pi/agent/skills/kwik5",
  cursor = "/.cursor/rules/kwik5",
}

M.NAME = "SKILL.md"
M.TOOLS = "tools.json"

-- Test seams: HOME and the HTTP client are not reachable from a spec otherwise.
M.home = nil
M.request = nil

local function home()
  -- A function, not a value: a spec replaces it, and the real one has to read the
  -- environment at call time.
  if type(M.home) == "function" then return M.home() end
  if M.home then return M.home end
  return kwik.env("HOME") or "/tmp"
end

local function bundled(name)
  local text, err = kwik.resource.read("skill/" .. name)
  if not text then
    log.failure(10, "the bundled skill is missing: " .. name, tostring(err))
  end
  return text
end

local function fetch(path, key)
  if M.request then return M.request(path) end
  -- raw: the skill is Markdown, and cloud.request decodes JSON by default
  return cloud.request(path, { method = "GET", key = key, raw = true })
end

local function target_dir(ctx)
  local explicit = args.value(ctx, "dir")
  if explicit then return explicit end
  local for_agent = args.value(ctx, "for") or "claude"
  local suffix = TARGETS[for_agent]
  if not suffix then
    log.failure(1, "unknown agent " .. tostring(for_agent),
      "use --for claude|codex|pi|cursor, or --dir PATH")
  end
  return home() .. suffix
end

local function write_skill(dir, body)
  kwik.fs.mkdir(dir)
  local path = dir .. "/" .. M.NAME
  kwik.fs.write(path, body)
  return path
end

function M.run(ctx)
  local sub = ctx.positional[1]

  if sub == nil or sub == "print" then
    io.write(bundled(M.NAME))
    return 0
  end

  if sub == "install" then
    local dir = target_dir(ctx)
    local path = write_skill(dir, bundled(M.NAME))
    -- The catalogue travels with the document: an agent that wants to diff or price
    -- a call should not have to parse Markdown.
    kwik.fs.write(dir .. "/" .. M.TOOLS, bundled(M.TOOLS))
    if args.bool(ctx, "json") then
      print(kwik.json_encode({ installed = path, dir = dir, source = "bundled" }))
      return 0
    end
    log.ok("installed %s", path)
    log.note("source: bundled with this binary")
    log.note("tools: %s/%s", dir, M.TOOLS)
    return 0
  end

  if sub == "update" then
    local cfg = cloud.load()
    if not cfg or type(cfg.key) ~= "string" or cfg.key == "" then
      -- The skill is public on the service; a key is nice, not required. Fall back
      -- to an unauthenticated read rather than refusing outright.
      cfg = { key = "" }
    end
    local res = fetch("/v1/skill", cfg.key)
    if res.offline then
      log.failure(4, "cannot reach " .. cloud.endpoint(), "the bundled copy still works: kwik skill install")
    end
    if not res.ok then
      log.failure(5, string.format("GET /v1/skill returned %d", res.status))
    end

    local remote = res.text or res.body or ""
    local local_copy = bundled(M.NAME)
    local same = remote == local_copy
    local dir = target_dir(ctx)
    local installed_path = dir .. "/" .. M.NAME
    local installed = kwik.fs.exists(installed_path) and kwik.fs.read(installed_path) or nil

    if args.bool(ctx, "json") then
      print(kwik.json_encode({
        same_as_bundled = same,
        installed = installed ~= nil,
        differs_from_installed = installed ~= nil and installed ~= remote,
        forced = args.bool(ctx, "force"),
      }))
    else
      log.note("bundled vs service: %s", same and "identical" or "different")
      if installed then
        log.note("installed vs service: %s", installed == remote and "identical" or "different")
      end
    end

    if same then return 0 end
    if installed ~= nil and installed ~= remote and not args.bool(ctx, "force") then
      log.failure(3, "the installed skill has local edits; refusing to overwrite",
        "review it, then: kwik skill update --force")
    end
    local path = write_skill(dir, remote)
    if args.bool(ctx, "json") then return 0 end
    log.ok("updated %s", path)
    return 0
  end

  io.stderr:write("kwik: unknown skill subcommand " .. tostring(sub) .. "\n")
  io.stderr:write(USAGE)
  return 1
end

return M
