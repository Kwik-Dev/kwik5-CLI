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
-- §4.10 rule 1 refuses to drive at all. Two entries carry more than that, because
-- they are addressed differently: `command_class` marks the action panel's two
-- editing surfaces, whose `--class` names a *command* class rather than a
-- component class (§4.11), and `index` marks the one of them whose rows repeat a
-- class and so need a position to name one.

local M = {}

-- The address fields, in the order every listing spells them: D4's
-- `{book, page, layer, class}`, plus `command`/`asset` (§4.6), plus D13's
-- `action` (§4.10). One list, so a new field cannot be added to the parser and
-- forgotten by the JSONL session or the argv layer.
M.ADDRESS_KEYS = { "book", "page", "layer", "class", "action", "command", "asset", "tab" }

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
-- `commandView`/`commandbox` are D14's (§4.11), and the gap has the same two
-- shapes with one addition: the endpoint holds no entry for either and no
-- accessor (`viewStore.commandView`/`viewStore.commandbox` hang off the panel,
-- not off `harness`), and an entry there is a *command* class — plus, in
-- `commandbox`, a position inside it — which is why the entry carries
-- `command_class`/`index` beside `issue`.
--
-- `actionCommandPropsTable` is the props widget §4.10 rule 1 refuses to drive
-- directly: it is a side effect of selecting an actionCommand row, so there is
-- nothing for a plugin issue to unlock and what the CLI needs is the spelling
-- that selects that row (`by_design`), not a table entry. `commandbox` used to be
-- recorded here for the same reason; §4.11 (D14) makes it a surface of its own,
-- gated by kwik5-plugin#47 the way `commandView` is, and it is the panel D14's
-- selections eventually fill rather than the thing that fills it.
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
  { name = "actionTable", served = true },
  { name = "actionCommandTable", served = true, index = true },
  { name = "commandView", served = true, command_class = true },
  { name = "commandbox", served = true, command_class = true, index = true },
  { name = "actionCommandPropsTable", served = false,
    by_design = "--command <name> selects the actionCommand row it renders" },
  -- D15 (docs/EDITOR.md §4.12): the three selector bars. A row here is a **tab**,
  -- not an item: selecting it is what opens the table beside it, and the assets
  -- bar's Audio/Video tabs are how `assetTable` gets rows at all (`SPEC §9.0`:
  -- "empty unless assets are read for the page"). Addressed with `--tab`.
  { name = "assetsSelector", served = true, tab = true },
  { name = "componentSelector", served = true, tab = true },
  { name = "pageSelector", served = true, tab = true },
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

-- command_class(name) -> bool — one of the action panel's two editing surfaces,
-- whose `--class` names a command class (`page.autoPlay`) rather than the
-- component class `layerTable`'s `--class` names (docs/EDITOR.md §4.11)
function M.command_class(name)
  local entry = BY_NAME[name]
  return entry ~= nil and entry.command_class == true
end

-- takes_index(name) -> bool — the one command table whose rows repeat a class, so
-- an entry inside it needs its 1-based position too (docs/EDITOR.md §4.11)
function M.takes_index(name)
  local entry = BY_NAME[name]
  return entry ~= nil and entry.index == true
end

-- is_tab(name) -> bool — a selector bar, whose rows are tabs rather than items
-- and whose address is `--tab` (docs/EDITOR.md §4.12)
function M.is_tab(name)
  local entry = BY_NAME[name]
  return entry ~= nil and entry.tab == true
end

-- tab_names() -> the selector bars, for the hint that says which --table reads --tab
function M.tab_names()
  local out = {}
  for _, entry in ipairs(TABLES) do
    if entry.tab then
      out[#out + 1] = entry.name
    end
  end
  return table.concat(out, ", ")
end

-- command_class_names() -> the command-class tables, for the hint that says which
-- --table reads `--new`/`--index`
function M.command_class_names()
  local out = {}
  for _, entry in ipairs(TABLES) do
    if entry.command_class then
      out[#out + 1] = entry.name
    end
  end
  return table.concat(out, ", ")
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
