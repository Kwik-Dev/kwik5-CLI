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

-- ---------------------------------------------------------------------------
-- the verb catalog (PROTOCOL.md §5)
-- ---------------------------------------------------------------------------
--
-- `required` args are refused by the panel's own contract if missing; `advisory`
-- ones are accepted but ignored by the current handler, so the CLI documents
-- them without pretending they work. `data` is what a result may carry.
local VERBS = {
  ping = {
    data = { "pong", "photoshop", "documents" },
    panel = "—",
    summary = "Cheap liveness check through the panel.",
  },
  ["project.status"] = {
    data = { "root", "book", "psds", "active_document", "connected" },
    panel = "—",
    summary = "What the panel currently has open.",
  },
  ["project.open"] = {
    required = { "root" },
    data = { "root", "book", "psds", "history" },
    panel = "Select Folder",
    summary = "Bind the panel to a project root.",
  },
  ["project.new"] = {
    required = { "dest" },
    data = { "root", "book" },
    panel = "Settings ▸ Create",
    summary = "Create a project (orientation, book, sample .psd).",
  },
  ["project.show"] = {
    data = { "path" },
    panel = "Show Folder",
    summary = "Reveal a folder: what = root | book.",
  },
  ["book.new"] = {
    required = { "name" },
    data = { "book" },
    panel = "New Book",
    summary = "Add a book.",
  },
  ["book.select"] = {
    required = { "path" },
    data = { "book" },
    panel = "Select Book",
    summary = "Select a book by path.",
  },
  ["psd.scan"] = {
    required = { "folder" },
    data = { "psds" },
    panel = "Select PSD",
    summary = "List the .psd files in a folder.",
  },
  ["history.list"] = {
    data = { "entries", "count" },
    panel = "History tab",
    summary = "The panel's recent psd folders.",
  },
  ["history.clear"] = {
    data = { "entries", "count" },
    panel = "—",
    summary = "Forget the panel's recent psd folders.",
  },
  ["export.selections"] = {
    advisory = { "textRange" },
    data = { "pages", "images", "thumbnails", "files" },
    panel = "Publish ▸ popup",
    summary = "Publish selections: images / code / thumbnails.",
  },
  ["export.code"] = {
    advisory = { "psds" },
    data = { "files" },
    panel = "Export Code",
    summary = "Render the Lua for the active document.",
  },
  ["export.images"] = {
    advisory = { "psds" },
    data = { "images", "files" },
    panel = "Export Images",
    summary = "Export PNGs for the active document.",
  },
  ["export.scenesIndex"] = {
    data = { "index", "main" },
    panel = "(implied by Publish)",
    summary = "Rewrite the book's index.lua and main.lua.",
  },
  ["validate.layers"] = {
    data = { "checked", "renamed", "moved", "opacity_fixed" },
    panel = "Validate Name & Opacity",
    summary = "Rename/move/fix layers and report what changed.",
  },
  ["groups.list"] = {
    data = { "groups" },
    panel = "Layer Groups ▸ Refresh",
    summary = "List the layer groups.",
  },
  ["groups.unmerge"] = {
    required = { "groups" },
    data = { "groups" },
    panel = "Layer Groups ▸ Unmerge",
    summary = "Unmerge the selected groups.",
  },
  ["groups.cancel"] = {
    required = { "groups" },
    data = { "groups", "removed" },
    panel = "Layer Groups ▸ Cancel",
    summary = "Cancel a pending unmerge.",
  },
  ["safeArea.create"] = {
    data = { "name", "bounds" },
    panel = "Tools ▸ Create Safe Area",
    summary = "Create the safe-area layer (1920x1280, orientation-aware).",
  },
  ["simulator.load"] = {
    required = { "path" },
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

-- catalog(root) -> the list kwik.exporter.serve_start hands to the HTTP layer,
-- so `GET /exporter/verbs` and the server's required-arg check come from this
-- one table rather than a second copy.
function M.catalog()
  local out = {}
  for _, name in ipairs(M.names()) do
    local s = VERBS[name]
    out[#out + 1] = {
      verb = name,
      required = s.required or {},
      advisory = s.advisory or {},
      data = s.data or {},
      panel_action = s.panel or "—",
      summary = s.summary or "",
    }
  end
  return out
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

-- send(root, verb, args, wait) -> result
--
-- Blocks until the panel answers, the wait expires, or the mailbox cannot be
-- written. Never raises for a plugin-side failure: a failed verb is a result
-- with ok=false, and the command decides what that means for the exit code.
function M.send(root, verb, args, wait)
  if not M.spec(verb) then
    return nil, "unknown verb " .. tostring(verb)
  end
  local seconds = tonumber(wait) or M.DEFAULT_WAIT
  if seconds <= 0 then
    seconds = M.DEFAULT_WAIT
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

-- sweep(root) -> {commands, results}
function M.sweep(root)
  return kwik.exporter.sweep(root)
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

-- failed(result) — true when the result should not exit 0.
function M.failed(result)
  return result == nil or result.ok ~= true
end

-- code_for(result) -> the exit code for a finished command.
--
-- done -> 0, a plugin failure -> 3 (the panel rejected it), a timeout -> 12
-- (nothing was there to answer). A missing result is the caller's bug, not the
-- panel's, so it is 10.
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
