-- lib.panelconfig — the panel's `kwik.json`: which folders it should open.
--
-- The exporter panel keeps its last opened folders in a file in its own UXP data
-- folder (`plugin-data:/kwik.json`), not in the project: the project cannot hold
-- it, because the file has to say *which* project. The panel reads it at startup,
-- so writing it before Photoshop is ever opened is what lets a user launch
-- Photoshop, open the panel, and land in a working project with no folder picker.
--
-- This module owns only the file and the search for its folder. The schema and
-- its rules belong to kwik5-exporter's `src/exporter/protocol.ts` (`parseConfig`):
--
--   { "version": 1, "updatedAt": …, "root": …, "psdFolder": …, "book": …,
--     "bookFolder": … }
--
-- `root` is strictly required; the panel derives the rest from it when they are
-- absent. Paths must be absolute — a relative one would be resolved against
-- Photoshop's working directory.
--
-- Finding the folder. UXP stores a plugin's data at
--
--   <PluginsStorage>/<HOST>/<app version>/<channel>/<plugin id>/PluginData
--
--   macOS    ~/Library/Application Support/Adobe/UXP/PluginsStorage
--   Windows  %APPDATA%\Adobe\UXP\PluginsStorage
--
-- HOST is `PHSP` (`PHSPBETA` for the beta), <channel> is `External` (Creative
-- Cloud / marketplace), `Developer` (UDT) or `Internal` (Adobe's own panels), and
-- <app version> is created per Photoshop version. That is why this module searches
-- rather than computing one path: several versions and channels can be present,
-- and the user may open any of them. Every directory found gets the file, so
-- whichever Photoshop they start, the panel sees it.

local M = {}

M.PLUGIN_ID = "com.kwiksher.kwik5.exporter"
M.FILE = "kwik.json"
M.VERSION = 1

-- Ordered by likelihood, not by preference: a developer build (UDT) first, then a
-- marketplace install, then Adobe's own. All of them are written.
M.CHANNELS = { "Developer", "External", "Internal" }

-- Photoshop's UXP host codes. `PHSPBETA` is the pre-release channel and keeps its
-- own storage tree, so it is a separate search root, not a separate flag.
M.HOSTS = { "PHSP", "PHSPBETA" }

M.SCHEMA = {
  version = "number, written by this CLI (kwik.json v1)",
  updatedAt = "ISO-8601 UTC, stamped on write",
  root = "absolute path of the project root — the only required field",
  psdFolder = "absolute path of the folder holding the .psd pages",
  book = "book name under Solar2D/App",
  bookFolder = "absolute path of the book folder",
}

-- windows_appdata() -> the UXP PluginsStorage directory as a WSL path, or nil
--
-- Neither half of this is available inside the distro: %APPDATA% is a Windows
-- variable (WSL does not set it, and `lib/shell` quotes POSIX-style), and the
-- Windows profile name is not necessarily the Linux one. cmd.exe over interop is
-- asked, and wslpath converts the answer; the $USER guess is the fallback for a
-- host whose interop is disabled.
local function windows_appdata()
  local shell = require("lib.shell")

  local cmd = kwik.windows_exe("cmd.exe")
  if cmd then
    local code, out = shell.run(shell.quote(cmd) .. " /c echo %APPDATA%")
    if code == 0 then
      local win = tostring(out or ""):gsub("\r", ""):gsub("%s+$", "")
      if win ~= "" and win:find(":", 1, true) then
        local ccode, posix = shell.run("wslpath -u " .. shell.quote(win))
        posix = tostring(posix or ""):gsub("%s+$", "")
        if ccode == 0 and posix ~= "" then
          return posix .. "/Adobe/UXP/PluginsStorage"
        end
      end
    end
  end

  local user = kwik.env("USER")
  if user and user ~= "" then
    -- The profile name usually matches, and /mnt/c is the default mount point.
    return "/mnt/c/Users/" .. user .. "/AppData/Roaming/Adobe/UXP/PluginsStorage"
  end
  return nil
end

-- storage_root() -> the UXP PluginsStorage directory for this OS, or nil
function M.storage_root()
  local platform = kwik.platform()
  local os_name = platform.os
  if os_name == "darwin" then
    local home = kwik.env("HOME")
    if not home or home == "" then
      return nil
    end
    return home .. "/Library/Application Support/Adobe/UXP/PluginsStorage"
  end
  if os_name == "windows" then
    local appdata = kwik.env("APPDATA")
    if not appdata or appdata == "" then
      return nil
    end
    return (appdata:gsub("\\+$", "")) .. "\\Adobe\\UXP\\PluginsStorage"
  end
  if platform.wsl then
    return windows_appdata()
  end
  -- Linux has no Photoshop; a test or a wrapper can still point at a tree.
  return nil
end

-- join(a, b) -> path with a single separator, keeping whichever style `a` uses
--
-- Both Go's os package and UXP take either separator, so this is about readable
-- output and stable string comparison, not correctness on one platform.
local function join(a, b)
  local sep = a:find("\\", 1, true) and "\\" or "/"
  local left = a:gsub("[/\\]+$", "")
  local right = b:gsub("^[/\\]+", "")
  return left .. sep .. right
end

M.join = join

-- storage_dirs(opts) -> the PluginsStorage roots to search
--
-- `opts.storage` is the `--storage` override: a test, a relocated Adobe folder, or
-- a Wine/Porting Kit layout, none of which this module can guess.
function M.storage_dirs(opts)
  opts = opts or {}
  local override = opts.storage or kwik.env("KWIK_UXP_PLUGINS_STORAGE")
  if override and override ~= "" then
    -- Replaces, does not extend: an override that still searched the real tree
    -- would write into the user's Photoshop storage while the caller believed it
    -- was aimed somewhere else (and the specs would touch it).
    return { override }
  end
  local derived = M.storage_root()
  if derived then
    return { derived }
  end
  return {}
end

-- is_dir(path) -> bool
--
-- kwik.fs.is_dir returns one value on success and (nil, err) on failure, so the
-- second return exists only to be ignored: a missing folder is a normal answer
-- here, not an error to report.
local function is_dir(path)
  if not path or path == "" then
    return false
  end
  return kwik.fs.is_dir(path) == true
end

local function list(path)
  return kwik.fs.list(path) or {}
end

-- candidates(opts) -> { { path = <PluginData>, host, version, channel,
--                       exists = bool, plugin_seen = bool } }, in search order
--
-- `exists` is the PluginData folder itself; `plugin_seen` means the plugin's own
-- folder was already created by Photoshop, which is the signal that this channel
-- and version have actually run the panel once.
function M.candidates(opts)
  opts = opts or {}
  if opts.data_dir and opts.data_dir ~= "" then
    -- The only candidate. `--data-dir` names the PluginData folder outright, so
    -- there is nothing to search; it is also how the specs and an unusual install
    -- pin the target without the search finding a different Photoshop first.
    return { { path = opts.data_dir, channel = "explicit", exists = is_dir(opts.data_dir) } }
  end

  local found = {}
  for _, base in ipairs(M.storage_dirs(opts)) do
    if is_dir(base) then
      for _, host in ipairs(list(base)) do
        local host_dir = join(base, host)
        local is_host = false
        for _, known in ipairs(M.HOSTS) do
          if host == known then
            is_host = true
            break
          end
        end
        if is_host and is_dir(host_dir) then
          for _, version in ipairs(list(host_dir)) do
            local version_dir = join(host_dir, version)
            if is_dir(version_dir) then
              -- Channels are searched in a fixed order and only those on disk,
              -- so the output does not depend on directory iteration order.
              for _, channel in ipairs(M.CHANNELS) do
                local channel_dir = join(version_dir, channel)
                if is_dir(channel_dir) then
                  local plugin_dir = join(channel_dir, M.PLUGIN_ID)
                  local data_dir = join(plugin_dir, "PluginData")
                  if is_dir(data_dir) then
                    found[#found + 1] = {
                      path = data_dir, host = host, version = version,
                      channel = channel, exists = true, plugin_seen = true,
                    }
                  elseif is_dir(plugin_dir) then
                    found[#found + 1] = {
                      path = data_dir, host = host, version = version,
                      channel = channel, exists = false, plugin_seen = true,
                    }
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  return found
end

-- discover(opts) -> dirs to write, how they were chosen
--
-- `opts.data_dir` (`--data-dir`) wins outright: an explicit folder is used as-is
-- and created if missing, which is also how the specs stay off the real Photoshop
-- tree. Otherwise every folder that already exists is written.
--
-- When none exists, the newest Photoshop version already present is used, under
-- every channel — one of them is the channel this user installs plugins through,
-- the file is ~200 bytes, and writing both beats asking a question the CLI cannot
-- answer. A storage tree with no version at all means Photoshop has never run a
-- UXP plugin here, and guessing a version number would just hide that.
function M.discover(opts)
  opts = opts or {}
  if opts.data_dir and opts.data_dir ~= "" then
    return {
      { path = opts.data_dir, channel = "explicit", exists = is_dir(opts.data_dir), created = not is_dir(opts.data_dir) },
    }, "explicit --data-dir"
  end

  local existing = {}
  for _, candidate in ipairs(M.candidates(opts)) do
    if candidate.exists then
      existing[#existing + 1] = candidate
    end
  end
  if #existing > 0 then
    return existing, "existing plugin data folders"
  end

  -- No PluginData anywhere: fall back to the newest version that has *any* UXP
  -- plugin storage, and create this plugin's folder inside every channel.
  local newest, host_code = nil, M.HOSTS[1]
  for _, base in ipairs(M.storage_dirs(opts)) do
    for _, host in ipairs(M.HOSTS) do
      local host_dir = join(base, host)
      if is_dir(host_dir) then
        for _, version in ipairs(list(host_dir)) do
          if is_dir(join(host_dir, version)) and (newest == nil or tonumber(version) or 0) > (tonumber(newest) or 0) then
            newest, host_code = version, host
          end
        end
      end
    end
  end
  if not newest then
    return {}, "no UXP plugin storage found"
  end

  local made = {}
  for _, base in ipairs(M.storage_dirs(opts)) do
    local host_dir = join(base, host_code)
    if is_dir(join(host_dir, newest)) then
      for _, channel in ipairs({ "Developer", "External" }) do
        made[#made + 1] = {
          path = join(join(join(join(host_dir, newest), channel), M.PLUGIN_ID), "PluginData"),
          channel = channel,
          exists = false,
          created = true,
        }
      end
    end
  end
  return made, string.format("created for %s %s", host_code, newest)
end

-- json_string(value) -> a JSON string literal
--
-- Hand-written rather than `%q` (Lua escapes, not JSON: it emits \ddd for
-- control bytes) and rather than `kwik.json_encode` (which would sort or mangle
-- key order, and cannot be nested inside a hand-built document).
local function json_string(value)
  local text = tostring(value)
  text = text:gsub("\\", "\\\\")
  text = text:gsub('"', '\\"')
  text = text:gsub("\n", "\\n")
  text = text:gsub("\r", "\\r")
  text = text:gsub("\t", "\\t")
  return '"' .. text .. '"'
end

M.json_string = json_string

-- encode(config) -> the file's text
--
-- Keys keep this order and empty fields are dropped, so the file stays readable
-- and diffable. The panel parses JSON and does not care about order, but a human
-- debugging "why is it opening the wrong book" does.
local function encoded_value(value)
  if type(value) == "number" then
    return tostring(math.floor(value))
  end
  if type(value) == "boolean" then
    return value and "true" or "false"
  end
  return json_string(value)
end

-- encode(config, extra) -> the file's text
--
-- `extra` is the previous file's table: its keys that this CLI does not own are
-- carried through untouched, because the panel preserves what it does not know
-- about and the CLI has no business dropping another writer's fields just because
-- it re-wrote the ones it does understand. Sorted, so the output is stable.
function M.encode(config, extra)
  local order = { "version", "updatedAt", "root", "psdFolder", "book", "bookFolder" }
  local parts = {}
  for _, key in ipairs(order) do
    local value = config[key]
    if value ~= nil and value ~= "" then
      parts[#parts + 1] = "  " .. json_string(key) .. ": " .. encoded_value(value)
    end
  end

  local foreign = {}
  for key, value in pairs(extra or {}) do
    if config[key] == nil and value ~= nil then
      foreign[#foreign + 1] = key
    end
  end
  table.sort(foreign)
  for _, key in ipairs(foreign) do
    parts[#parts + 1] = "  " .. json_string(key) .. ": " .. encoded_value(extra[key])
  end

  return "{\n" .. table.concat(parts, ",\n") .. "\n}\n"
end

-- decode(text) -> table | nil, err
function M.decode(text)
  if not text then
    return nil, "no data"
  end
  local ok, value = pcall(kwik.json_decode, text)
  if not ok or type(value) ~= "table" then
    return nil, "kwik.json is not a JSON object"
  end
  return value
end

-- read(opts) -> { config, path } | nil, err
--
-- The first file actually on disk wins. Reading is deliberately tolerant: the
-- caller wants to know what the panel would see, and "no file" is a state, not a
-- failure.
function M.read(opts)
  for _, candidate in ipairs(M.candidates(opts)) do
    local path = join(candidate.path, M.FILE)
    local data = kwik.fs.read(path)
    if data then
      local config, err = M.decode(data)
      if not config then
        return nil, string.format("%s: %s", path, tostring(err))
      end
      return { config = config, path = path }
    end
  end
  return nil, nil
end

-- write(config, opts) -> { {path, channel, created} }, how
--
-- Every discovered folder gets the file. `created` reports folders this call had
-- to make, so the command can say so instead of pretending they were already
-- there (a Photoshop install that has never loaded the plugin will not read a
-- file until it does).
function M.write(config, opts, extra)
  local targets, how = M.discover(opts)
  if #targets == 0 then
    return nil, how
  end

  local body = M.encode(config, extra)
  local written = {}
  for _, target in ipairs(targets) do
    local path = join(target.path, M.FILE)
    kwik.fs.write(path, body)
    written[#written + 1] = {
      path = path,
      channel = target.channel,
      created = target.created == true,
    }
  end
  return written, how
end

-- clear(opts) -> { removed = {path…}, missing = {path…} }
--
-- Only files this module would have written: the folder belongs to Photoshop and
-- may hold the plugin's own storage, so it is never removed.
function M.clear(opts)
  local removed, missing = {}, {}
  local targets = M.discover(opts)
  for _, target in ipairs(targets) do
    local path = join(target.path, M.FILE)
    if kwik.fs.exists(path) then
      kwik.fs.rm_rf(path)
      removed[#removed + 1] = path
    else
      missing[#missing + 1] = path
    end
  end
  return { removed = removed, missing = missing }
end

-- abs(root) -> root as an absolute path, best effort
--
-- The panel refuses a relative path, because UXP would resolve it against
-- Photoshop's working directory. `kwik.exec("pwd")` is the only reliable way to
-- learn the cwd from Lua, and a failure here is not worth failing the command.
function M.abs(root)
  if not root or root == "" then
    return root
  end
  if root:sub(1, 1) == "/" or root:match("^%a:[/\\]") then
    return (root:gsub("[/\\]+$", ""))
  end
  -- The CLI runs commands through sh -c / cmd /c, so `pwd` / `cd` prints the cwd
  -- on each platform. A failure here is not worth failing the command over: the
  -- path is still usable for the message, and the panel will refuse it visibly.
  local out = kwik.exec(kwik.platform().os == "windows" and "cd" or "pwd")
  local cwd = type(out) == "table" and out.stdout or nil
  if type(cwd) ~= "string" or cwd == "" then
    return root
  end
  cwd = cwd:gsub("%s+$", "")
  if kwik.platform().os == "windows" then
    cwd = cwd:gsub("\\+$", "")
  end
  return join(cwd, root)
end

-- from_project(root, manifest, opts) -> config, notes
--
-- `root` only, plus whatever the project itself can answer. The panel derives the
-- two folders from the root when they are absent — but that derivation needs a
-- `book` in `.kwik/project.json` or exactly one folder under Solar2D/App, and a
-- real project can have two (the live one and a leftover). So the book is resolved
-- here, in the same order the other commands use: `--book`, then the manifest,
-- then `env.book` in main.lua, then the only book on disk.
function M.from_project(root, manifest, opts)
  opts = opts or {}
  local scaffold = require("lib.scaffold")
  local notes = {}

  local book = opts.book
  if not book and manifest and manifest.book and manifest.book ~= "" then
    book = manifest.book
  end
  if not book then
    book = scaffold.env_value(root, "book")
  end
  if not book then
    local app_dir = join(join(root, "Solar2D"), "App")
    local books = {}
    for _, name in ipairs(list(app_dir)) do
      if name ~= "bookstore.lua" and name ~= "uiHandler.lua" and is_dir(join(app_dir, name)) then
        books[#books + 1] = name
      end
    end
    if #books == 1 then
      book = books[1]
    elseif #books > 1 then
      notes[#notes + 1] = string.format(
        "%d books (%s) — pass --book to name the one to open", #books, table.concat(books, ", "))
    end
  end

  local psd_folder = opts.psd
  if not psd_folder and book then
    local candidate = join(join(root, "Photoshop"), book)
    if is_dir(candidate) then
      psd_folder = candidate
    end
  end

  local book_folder = nil
  if book then
    local candidate = join(join(join(root, "Solar2D"), "App"), book)
    if is_dir(candidate) then
      book_folder = candidate
    end
  end

  if book and not psd_folder then
    notes[#notes + 1] = string.format("no Photoshop/%s folder — the panel will derive it", book)
  end

  return {
    version = M.VERSION,
    updatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    root = M.abs(root),
    psdFolder = psd_folder and M.abs(psd_folder) or "",
    book = book or "",
    bookFolder = book_folder and M.abs(book_folder) or "",
  }, notes
end

return M
