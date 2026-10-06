-- lib.exporter — the CLI side of the Kwik Exporter protocol (SPEC.md §28).
--
-- The contract is PROTOCOL.md in the kwik5-exporter repo. Two layers, one verb
-- catalog: this module owns the catalog, the mailbox conversation (through the
-- kwik.exporter.* host primitives) and the status document. Commands own the
-- messages and exit codes.
--
-- The panel cannot host a socket, so the CLI writes a command file and the panel
-- answers with a result file. Nothing here needs Photoshop to be running, let
-- alone reachable: the panel simply is not polling, which `status` reports.

local M = {}

M.PROTOCOL = 1

-- How long a blocking command waits by default. A real export can take minutes,
-- so this is generous: it is a safety net, not a budget.
M.DEFAULT_WAIT = 120

-- How long a fire-and-forget command waits for a panel that is not open yet
-- (`--wait 0`). Mirrors the host's exporterFireAndForgetTTL.
M.FIRE_AND_FORGET_TTL = 600

-- ---------------------------------------------------------------------------
-- the verb catalog (PROTOCOL.md §5)
-- ---------------------------------------------------------------------------
--
-- `args` is the authoritative description: `type` documents what the panel
-- expects, `required` is enforced before a command is written, and `advisory`
-- marks arguments the current handler accepts but ignores. `data` is what a
-- result may carry. This table is handed to the HTTP layer verbatim, so
-- `GET /exporter/verbs` and the CLI describe the same thing.
local VERBS = {
  ping = {
    args = {},
    data = { "pong", "photoshop", "documents" },
    panel = "—",
    summary = "Cheap liveness check through the panel.",
  },
  ["project.status"] = {
    args = {},
    data = { "root", "book", "psds", "active_document", "connected" },
    panel = "—",
    summary = "What the panel currently has open.",
  },
  ["project.open"] = {
    args = { root = { type = "string", required = true } },
    data = { "root", "book", "psds", "history" },
    panel = "Select Folder",
    summary = "Bind the panel to a project root.",
  },
  ["project.new"] = {
    args = {
      dest = { type = "string", required = true },
      orientation = { type = "string" },
      book = { type = "string" },
      withSample = { type = "boolean" },
    },
    data = { "root", "book" },
    panel = "Settings ▸ Create",
    summary = "Create a project (orientation, book, sample .psd).",
  },
  ["project.show"] = {
    args = { what = { type = "string" } },
    data = { "path" },
    panel = "Show Folder",
    summary = "Reveal a folder: what = root | book.",
  },
  ["book.new"] = {
    args = { name = { type = "string", required = true } },
    data = { "book" },
    panel = "New Book",
    summary = "Add a book.",
  },
  ["book.select"] = {
    args = { path = { type = "string", required = true } },
    data = { "book" },
    panel = "Select Book",
    summary = "Select a book by path.",
  },
  ["psd.scan"] = {
    args = { folder = { type = "string", required = true } },
    data = { "psds" },
    panel = "Select PSD",
    summary = "List the .psd files in a folder.",
  },
  ["history.list"] = {
    args = {},
    data = { "entries", "count" },
    panel = "History tab",
    summary = "The panel's recent psd folders.",
  },
  ["history.clear"] = {
    args = {},
    data = { "entries", "count" },
    panel = "—",
    summary = "Forget the panel's recent psd folders.",
  },
  ["export.selections"] = {
    args = {
      selections = { type = "array" },
      all = { type = "boolean" },
      images = { type = "boolean" },
      code = { type = "boolean" },
      thumbnails = { type = "boolean" },
      textRange = { type = "string", advisory = true },
    },
    data = { "pages", "images", "thumbnails", "files" },
    panel = "Publish ▸ popup",
    summary = "Publish selections: images / code / thumbnails.",
  },
  ["export.code"] = {
    args = { psds = { type = "array", advisory = true }, skipScenes = { type = "boolean" } },
    data = { "files" },
    panel = "Export Code",
    summary = "Render the Lua for the active document.",
  },
  ["export.images"] = {
    args = { psds = { type = "array", advisory = true }, selectionOnly = { type = "boolean" } },
    data = { "images", "files" },
    panel = "Export Images",
    summary = "Export PNGs for the active document.",
  },
  ["export.scenesIndex"] = {
    args = { selections = { type = "array" }, active = { type = "boolean" } },
    data = { "index", "main" },
    panel = "(implied by Publish)",
    summary = "Rewrite the book's index.lua and main.lua.",
  },
  ["validate.layers"] = {
    args = {},
    data = { "checked", "renamed", "moved", "opacity_fixed" },
    panel = "Validate Name & Opacity",
    summary = "Rename/move/fix layers and report what changed.",
  },
  ["groups.list"] = {
    args = {},
    data = { "groups" },
    panel = "Layer Groups ▸ Refresh",
    summary = "List the layer groups.",
  },
  ["groups.unmerge"] = {
    args = { groups = { type = "array", required = true } },
    data = { "groups" },
    panel = "Layer Groups ▸ Unmerge",
    summary = "Unmerge the selected groups.",
  },
  ["groups.cancel"] = {
    args = { groups = { type = "array", required = true } },
    data = { "groups", "removed" },
    panel = "Layer Groups ▸ Cancel",
    summary = "Cancel a pending unmerge.",
  },
  ["safeArea.create"] = {
    args = {},
    data = { "name", "bounds" },
    panel = "Tools ▸ Create Safe Area",
    summary = "Create the safe-area layer (1920x1280, orientation-aware).",
  },
  ["simulator.load"] = {
    args = { path = { type = "string", required = true } },
    data = { "launched", "path" },
    panel = "Load Simulator",
    summary = "Launch the Solar2D Simulator on a project root.",
  },
}

-- names() -> sorted verb names, so output and --json are deterministic
function M.names()
  local out = {}
  for name in pairs(VERBS) do
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end

-- spec(verb) -> the catalog entry, or nil
function M.spec(verb)
  return VERBS[verb]
end

-- required(spec) -> the argument names that must be present, sorted
function M.required(spec)
  local out = {}
  for name, arg in pairs((spec or {}).args or {}) do
    if arg.required then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

-- catalog() -> the list kwik.exporter.serve_start hands to the HTTP layer, so
-- `GET /exporter/verbs` and the server's required-arg check come from this one
-- table rather than a second copy (PROTOCOL.md §3.3).
function M.catalog()
  local out = {}
  for _, name in ipairs(M.names()) do
    local s = VERBS[name]
    out[#out + 1] = {
      verb = name,
      args = s.args or {},
      data = s.data or {},
      panel_action = s.panel or "—",
      summary = s.summary or "",
    }
  end
  return out
end

-- missing_args(spec, args) -> the required names not supplied, sorted
--
-- Checked before a command is written, so a missing argument is a usage error
-- here rather than a plugin failure (or a silent wait) later.
function M.missing_args(spec, args)
  local missing = {}
  for _, name in ipairs(M.required(spec)) do
    if (args or {})[name] == nil then
      missing[#missing + 1] = name
    end
  end
  return missing
end

-- arg_type(spec, name) -> "string" | "array" | … | nil, for messages
function M.arg_type(spec, name)
  local arg = ((spec or {}).args or {})[name]
  return arg and arg.type
end

-- ---------------------------------------------------------------------------
-- the mailbox
-- ---------------------------------------------------------------------------

-- paths(root) -> {root, dir, outbox, inbox, heartbeat}
function M.paths(root)
  return kwik.exporter.paths(root)
end

-- heartbeat(root) -> table | nil, err
function M.heartbeat(root)
  return kwik.exporter.heartbeat(root)
end

-- connected(root) -> bool. A fresh heartbeat is the only definition of "the
-- extension is available": the panel does not exist until it is opened, and it
-- has no address to reach until it polls.
function M.connected(root)
  local hb = M.heartbeat(root)
  return hb ~= nil and hb.fresh == true
end

-- queue(root) -> {outbox, inbox, stale, ids}, tolerating a missing mailbox
function M.queue(root)
  local q = kwik.exporter.queue(root)
  return q or { outbox = 0, inbox = 0, stale = 0, ids = {} }
end

-- sweep(root) -> {commands, results}
--
-- Deleting is a separate act from counting (they are different host calls), so a
-- read-only `status` cannot destroy mail. `serve` calls this periodically and
-- every `send` calls it once, which is enough to keep a mailbox from growing
-- without bound (PROTOCOL.md §2.6).
function M.sweep(root)
  return kwik.exporter.sweep(root)
end

-- send(root, verb, args, wait) -> result
--
-- `wait > 0` blocks until the panel answers or the wait expires. `wait == 0`
-- writes the command and returns immediately (the panel may not even be open),
-- which is the `202 queued` case of PROTOCOL.md §3.4.
--
-- Never raises for a plugin-side failure: a failed verb is a result with
-- ok=false, and the command decides what that means for the exit code.
function M.send(root, verb, args, wait)
  local spec = M.spec(verb)
  if not spec then
    return nil, "unknown verb " .. tostring(verb)
  end

  local seconds = tonumber(wait)
  if seconds == nil then
    seconds = M.DEFAULT_WAIT
  end
  if seconds <= 0 then
    local id, err = kwik.exporter.enqueue(root, verb, args or {}, M.FIRE_AND_FORGET_TTL)
    if not id then
      return nil, err
    end
    return {
      protocol = M.PROTOCOL,
      id = id,
      verb = verb,
      ok = true,
      status = "queued",
      log = {},
      data = {},
      error = nil,
    }
  end

  local result, err = kwik.exporter.run(root, verb, args or {}, seconds)
  if not result then
    return nil, err
  end
  return result
end

-- take(root, id) -> result | nil. For a fire-and-forget command.
function M.take(root, id)
  return kwik.exporter.take_result(root, id)
end

-- ---------------------------------------------------------------------------
-- status
-- ---------------------------------------------------------------------------

-- status(root, photoshop_path) -> the document `kwik exporter status` prints.
--
-- It reports the three independent things that must all be true before a
-- command can run, rather than collapsing them into one boolean: Photoshop up,
-- the panel polling, and a mailbox with room in it.
function M.status(root, photoshop_path)
  local hb, herr = M.heartbeat(root)
  local queue = M.queue(root)
  local photoshop = require("lib.photoshop")

  return {
    protocol = M.PROTOCOL,
    transport = "file",
    project = { root = root },
    photoshop = {
      path = photoshop_path,
      running = photoshop.running(),
    },
    plugin = hb and {
      connected = hb.fresh == true,
      plugin = hb.plugin,
      photoshop = hb.photoshop,
      heartbeat_age_s = hb.age_s,
      active_document = hb.activeDocument,
    } or {
      connected = false,
      error = tostring(herr),
    },
    queue = {
      outbox = queue.outbox,
      inbox = queue.inbox,
      stale = queue.stale,
    },
  }
end

-- require_panel(root) — the pre-flight for a command that needs the panel.
--
-- Exit 12 with the one instruction that fixes it. The panel is present but not
-- polling far more often than it is broken, so the hint leads with the panel and
-- only mentions Photoshop second.
function M.require_panel(root)
  local log = require("lib.log")
  local hb = M.heartbeat(root)

  if hb and hb.protocol ~= nil and tonumber(hb.protocol) ~= M.PROTOCOL then
    log.failure(12, string.format(
      "the exporter panel speaks protocol %s, this CLI speaks %d",
      tostring(hb.protocol), M.PROTOCOL),
      "update the plugin to the version matching this CLI (kwik update --exporter)")
  end
  if hb and hb.fresh ~= true then
    log.failure(12, string.format(
      "the exporter panel is not polling (last heartbeat %ss ago)", tostring(hb.age_s)),
      "open Photoshop and the Kwik Exporter panel (Window ▸ Extensions ▸ Kwik Exporter)")
  end
  if not hb then
    log.failure(12, "no exporter panel has run in this project",
      "open Photoshop and the Kwik Exporter panel (Window ▸ Extensions ▸ Kwik Exporter)")
  end
end

-- ---------------------------------------------------------------------------
-- exit-code mapping (SPEC.md §13)
-- ---------------------------------------------------------------------------

-- code_for(result) -> the exit code for a finished command.
--
-- done or queued -> 0, a plugin failure -> 3 (the panel rejected it), a timeout
-- -> 12 (nothing was there to answer). A missing result is the caller's bug, not
-- the panel's, so it is 10.
function M.code_for(result)
  if result == nil then
    return 10
  end
  if result.ok == true then
    return 0
  end
  local status = tostring(result.status or "")
  if status == "timeout" then
    return 12
  end
  if status == "error" then
    return 3
  end
  return 10
end

-- message(result) -> one line describing the outcome, for the human path.
function M.message(result)
  if result == nil then
    return "the command produced no result"
  end
  local err = result.error
  if err and err.message and err.message ~= "" then
    return string.format("%s (%s)", tostring(err.message), tostring(err.code or "error"))
  end
  return tostring(result.verb or "command") .. " → " .. tostring(result.status or "?")
end

return M
