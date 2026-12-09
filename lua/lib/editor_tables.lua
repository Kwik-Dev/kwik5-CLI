-- lib.editor_tables — the interaction endpoint's editor tables and the address
-- fields, in one place (SPEC_interaction_endpoint.md §9.0, docs/EDITOR.md §4.3,
-- §4.10).
--
-- The table list used to be spelled three times — the `select`/`right-click`
-- validation here, `commands/interact`'s payload validation, and the plugin's
-- own `resolveTarget` — and the copies drifted: the CLI accepted `actionTable`,
-- `commandbox` and `actionCommandPropsTable`, which the plugin answers with
-- `unknown table: <name>`, i.e. a generic exit 3 for a table it can never
-- resolve. This module is the CLI's one list, and it records which rows the
-- plugin serves *today*, so a table the endpoint cannot resolve is refused
-- before a request is sent (docs/EDITOR.md §4.10, "fail loudly, never no-op").
--
-- The plugin's whitelist is `kwik/server/controller/interactionManager.lua:36-44`
-- (`resolveTarget`, `:180`). `served = true` means that list holds the table
-- today; `issue` is the kwik5-plugin issue that has to grow it first, and
-- `by_design` is the spelling that reaches the same row instead, for a widget
-- §4.10 rule 1 refuses to drive at all.

local M = {}

-- The address fields, in the order every listing spells them: D4's
-- `{book, page, layer, class}`, plus `command`/`asset` (§4.6), plus D13's
-- `action` (§4.10). One list, so a new field cannot be added to the parser and
-- forgotten by the JSONL session or the argv layer.
M.ADDRESS_KEYS = { "book", "page", "layer", "class", "action", "command", "asset" }

local ADDRESS = {}
for _, key in ipairs(M.ADDRESS_KEYS) do
  ADDRESS[key] = true
end

-- is_address(key) -> bool
function M.is_address(key)
  return ADDRESS[key] == true
end

-- address_hint() -> the one spelling of the address in a usage hint
function M.address_hint()
  return "the address is { " .. table.concat(M.ADDRESS_KEYS, ", ") .. " }"
end

-- One entry per editor table the endpoint can be asked for.
--
-- The first seven are the endpoint's whitelist, and `EDITOR_TABLES`
-- (`kwik/server/controller/interactionManager.lua:36-44`) is the only authority
-- for what the endpoint serves. The rest are D13's: `--action` names
-- `actionTable`, `--command` names `actionCommandTable` — a name that comes from
-- §4.10 and `docs/EDITOR.md:350`, not from the plugin, whose action folder's
-- index is a list of view modules (`M.views`, `kwik/editor/action/index.lua:7`),
-- not of tables the endpoint resolves.
--
-- The gap between the two action tables and a working `select` is three things,
-- not one: the whitelist entry above; a harness accessor (`EDITOR_TABLES` hands
-- its siblings `harness.layerTable`, but the action command table hangs off
-- `UI.editor.rootGroup.actionTable` — `kwik/editor/action/actionCommandTable.lua:35-38`
-- — and not off `harness`); and a `matchRow` arm (`interactionManager.lua:114-127`
-- compares only `layer`, `page`, `book`, `name`, `asset.name` and `text`, with no
-- arm for a command).
--
-- `commandbox` and `actionCommandPropsTable` are the props/command widgets §4.10
-- rule 1 refuses to drive directly: each is a side effect of selecting a row, so
-- there is nothing for a plugin issue to unlock and what the CLI needs is the
-- spelling that selects that row (`by_design`), not a table entry.
-- `assetTable` *is* served, so `--asset` addressing needs no refusal here;
-- kwik5-plugin#46 is the asset-side tracking issue and gates nothing in this
-- list.
local TABLES = {
  { name = "layerTable", served = true },
  { name = "bookTable", served = true },
  { name = "pageTable", served = true },
  { name = "assetTable", served = true },
  { name = "variableTable", served = true },
  { name = "timerTable", served = true },
  { name = "groupTable", served = true },
  { name = "actionTable", served = false, issue = 45 },
  { name = "actionCommandTable", served = false, issue = 45 },
  { name = "commandbox", served = false,
    by_design = "--command <name> selects the layer's command row" },
  { name = "actionCommandPropsTable", served = false,
    by_design = "--command <name> selects the actionCommand row it renders" },
}

local BY_NAME = {}
for _, entry in ipairs(TABLES) do
  BY_NAME[entry.name] = entry
end

-- has(name) -> bool — a name the endpoint protocol can address at all
function M.has(name)
  return BY_NAME[name] ~= nil
end

-- issue(name) -> the kwik5-plugin issue number that has to land first, or nil
function M.issue(name)
  local entry = BY_NAME[name]
  return entry and entry.issue
end

-- by_design(name) -> the spelling that reaches the same row without driving the
-- widget, for a table §4.10 rule 1 refuses on principle, or nil
function M.by_design(name)
  local entry = BY_NAME[name]
  return entry and entry.by_design
end

local function joined(names)
  table.sort(names)
  return table.concat(names, ", ")
end

-- names() -> every table the protocol can be asked for, for a usage hint
function M.names()
  local out = {}
  for _, entry in ipairs(TABLES) do
    out[#out + 1] = entry.name
  end
  return joined(out)
end

-- served_names() -> the seven the endpoint resolves today
function M.served_names()
  local out = {}
  for _, entry in ipairs(TABLES) do
    if entry.served then
      out[#out + 1] = entry.name
    end
  end
  return joined(out)
end

return M
