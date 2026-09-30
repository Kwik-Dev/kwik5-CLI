-- lib.binding — a class's `M.actions` against the page's commands (SPEC.md §19.9).
--
-- A class's `M.actions` names the page commands it relays (`button.onTap =
-- "actWitch"`). A name the page's scene does not list, or whose module or model
-- is missing, is a class the runtime cannot dispatch to — the silent bug that
-- cost the interaction-endpoint round. Both callers resolve a binding the same
-- way and differ only in severity:
--
--   * `M.check` is the strict form `layer add` uses. The page exists and already
--     has its commands, so a non-empty binding that does not resolve is exit 3.
--   * `M.check_copied` is the creation-time form `book new` / `page add` use when
--     they copy a class sibling as it is. There the page only records command
--     *names* (`--command`); the module and model are materialized later by
--     `kwik command add --from`. So a name the page does not list is still exit 3
--     (`unknown command`), but a listed name whose files are not there yet is a
--     warning — that is what `kwik command add` is for.
--
-- An empty binding (`onTap = ""`, the plugin's default) is a warning in both
-- forms, and only when the page actually has commands: a class on a command-less
-- page stays quiet. Both run in `--dry-run` too, because a dry run reports the
-- same findings.

local classes = require("lib.classes")
local log = require("lib.log")
local scene = require("lib.scene")

local M = {}

-- The finding text per status; `%s` is the command name, then the page.
M.DETAIL = {
  ["unknown command"] = "no command %s on %s",
  ["no module"] = "command %s has no module",
  ["no model"] = "command %s has no model",
}

-- lib.scaffold owns where a command lives (`commands/<page>/<name>.lua`,
-- `models/<page>/commands/<name>.json`) and calls back into this module for the
-- class-copy check, so the require is deferred rather than cyclic.
local function scaffold()
  return require("lib.scaffold")
end

-- sorted_keys(t) -> { key, … }
local function sorted_keys(t)
  local keys = {}
  for k in pairs(t or {}) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  return keys
end

M.sorted_keys = sorted_keys

-- name_set(names) -> set, names
local function name_set(names)
  local set = {}
  for _, n in ipairs(names or {}) do
    set[n] = true
  end
  return set, names or {}
end

-- commands(src) -> set, { name, … }
--
-- The page scene's `commands` list as a lookup set, plus the list itself for
-- the "page has: …" text.
function M.commands(src)
  return name_set(scene.parse_commands(src))
end

-- status(root, book, page, commands, value) -> status
--
-- `commands` is a name set (`M.commands`). Status is `ok`, `unknown command`,
-- `no module` or `no model`.
function M.status(root, book, page, commands, value)
  if not commands[value] then
    return "unknown command"
  end
  if not kwik.fs.is_file(scaffold().command_module_path(root, book, page, value)) then
    return "no module"
  end
  if not kwik.fs.is_file(scaffold().command_model_path(root, book, page, value)) then
    return "no model"
  end
  return "ok"
end

-- findings(root, book, page, commands, names, actions) -> { {key, value, status} }
--
-- One entry per action a caller has to look at: `unbound` for an empty value on
-- a page with commands, otherwise a binding the page cannot resolve. A binding
-- that resolves, a page without commands, and a value that is not a string
-- produce nothing — there is nothing to report.
local function findings(root, book, page, commands, names, actions)
  local out = {}
  for _, key in ipairs(sorted_keys(actions)) do
    local value = actions[key]
    if type(value) == "string" and value ~= "" then
      local status = M.status(root, book, page, commands, value)
      if status ~= "ok" then
        out[#out + 1] = { key = key, value = value, status = status }
      end
    elseif value == "" and #names > 0 then
      out[#out + 1] = { key = key, value = value, status = "unbound" }
    end
  end
  return out
end

-- binding_message(class, key, value, page, status) -> text
local function binding_message(class, key, value, page, status)
  return string.format("class %s binds %s = %q on page %s: %s",
    class, key, value, page, string.format(M.DETAIL[status], value, page))
end

-- unbound_message(class, key, names) -> text
local function unbound_message(class, key, names)
  return string.format("%s.%s is unbound; page has: %s",
    class, key, table.concat(names, ", "))
end

-- fix_hint(value, book, page) -> text. The CLI's convention is to name the exact
-- next command.
local function fix_hint(value, book, page)
  return "run: kwik command add " .. value .. " --book " .. book .. " --pages " .. page
end

-- warn(warnings, message) — report a finding that is not a failure, in both the
-- text path (log.warn) and the `--json` report.
local function warn(warnings, message)
  log.warn("%s", message)
  warnings[#warnings + 1] = message
end

-- check(root, book, page, src, opts) -> { warning, … }
--
-- Validate each class `layer add` is about to generate: its effective
-- `M.actions` (the plugin's defaults with `--action` merged) against the page's
-- commands. `opts` is the `layer add` options — `classes`, `actions`, and
-- `src_path` (a copied `--layer` brings its own class files, which are not
-- generated here). A non-empty binding that does not resolve is exit 3; an empty
-- one is a warning, and only when the page actually has commands. The warnings
-- are returned so the `--json` report carries them.
function M.check(root, book, page, src, opts)
  local warnings = {}
  if opts.src_path or #(opts.classes or {}) == 0 then
    return warnings
  end
  local commands, names = M.commands(src)
  for _, c in ipairs(opts.classes) do
    local actions = classes.actions(root, c, opts.actions) or {}
    for _, found in ipairs(findings(root, book, page, commands, names, actions)) do
      if found.status == "unbound" then
        warn(warnings, unbound_message(c, found.key, names))
      else
        log.failure(3, binding_message(c, found.key, found.value, page, found.status),
          fix_hint(found.value, book, page))
      end
    end
  end
  return warnings
end

-- check_copied(root, book, page, command_names, class_files) -> { warning, … }
--
-- Validate the class siblings `book new` / `page add` are about to copy.
-- `command_names` is the page's `--command` list, which is exactly what the
-- scene being written will carry; `class_files` is lib.scaffold's
-- `{ {name, src}, … }`. A copied class is not generated, so its own source is
-- the `M.actions` (`classes.parse_actions`) — these verbs have no `--action`.
--
-- Severity differs from `M.check` on purpose (see the header): an unknown command
-- is exit 3, and a listed command whose module or model is not there yet is a
-- warning, because `kwik command add` materializes those afterwards.
function M.check_copied(root, book, page, command_names, class_files)
  local warnings = {}
  if #(class_files or {}) == 0 then
    return warnings
  end
  local commands, names = name_set(command_names)
  for _, f in ipairs(class_files) do
    local actions = classes.parse_actions(kwik.fs.read(f.src)) or {}
    for _, found in ipairs(findings(root, book, page, commands, names, actions)) do
      if found.status == "unknown command" then
        log.failure(3, binding_message(f.name, found.key, found.value, page, found.status),
          fix_hint(found.value, book, page))
      elseif found.status == "unbound" then
        warn(warnings, unbound_message(f.name, found.key, names))
      else
        warn(warnings, binding_message(f.name, found.key, found.value, page, found.status)
          .. "; " .. fix_hint(found.value, book, page))
      end
    end
  end
  return warnings
end

return M
