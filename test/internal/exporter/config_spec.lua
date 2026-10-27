--- config_spec.lua
-- `kwik exporter config` — kwik.json, the folders the panel opens with.
--
-- The point of the file is a chicken-and-egg problem: the panel is the only thing
-- that knows which project is open, and it cannot be talked to until it is already
-- open on *something*. kwik.json breaks the loop, so the tests care about two
-- things: the bytes on disk are the ones the panel parses (kwik5-exporter
-- src/exporter/protocol.ts, parseConfig), and the search never writes into a
-- Photoshop it was not pointed at.
--
-- Nothing here touches the real ~/Library/Application Support/Adobe: every case
-- passes --storage or --data-dir, both of which replace the search rather than
-- extending it.

local S = require("exporter_support")
local M = {}

S.suite(M)

local FILE = "kwik.json"

local function read_config(dir)
  local data = kwik.fs.read(dir .. "/" .. FILE)
  if not data then return nil end
  return kwik.json_decode(data)
end

-- ---------------------------------------------------------------------------
-- write
-- ---------------------------------------------------------------------------

function M.test_write_records_the_project_and_both_folders()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  local _, code = S.capture({ "exporter", "config", "write", "--project", root, "--data-dir", dir })
  lunatest.assert_equal(0, code)

  local config = read_config(dir)
  lunatest.assert_equal(root, config.root)
  lunatest.assert_equal(root .. "/Photoshop/biscuit", config.psdFolder)
  lunatest.assert_equal("biscuit", config.book)
  lunatest.assert_equal(root .. "/Solar2D/App/biscuit", config.bookFolder)
  -- The panel refuses a file without a version, and rewrites updatedAt itself.
  lunatest.assert_equal(1, config.version)
  lunatest.assert_true(config.updatedAt)
end

-- The book cannot come from "the only folder under Solar2D/App" here: this
-- fixture has two, which is the real-world shape that made the file necessary.
-- env.book in main.lua is the answer the panel's own derivation does not have.
function M.test_the_book_comes_from_env_book_when_two_books_exist()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  S.capture({ "exporter", "config", "write", "--project", root, "--data-dir", dir })
  lunatest.assert_equal("biscuit", read_config(dir).book)
end

function M.test_book_overrides_the_derivation()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  S.capture({ "exporter", "config", "write", "--project", root, "--book", "book", "--data-dir", dir })

  local config = read_config(dir)
  lunatest.assert_equal("book", config.book)
  lunatest.assert_equal(root .. "/Photoshop/book", config.psdFolder)
  lunatest.assert_equal(root .. "/Solar2D/App/book", config.bookFolder)
end

function M.test_psd_overrides_the_derived_photoshop_folder()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  S.capture({ "exporter", "config", "write", "--project", root, "--psd", root .. "/Photoshop/book",
    "--data-dir", dir })
  lunatest.assert_equal(root .. "/Photoshop/book", read_config(dir).psdFolder)
end

-- Absoluteness is a hard requirement on the panel side: a relative path is
-- refused there, because UXP would resolve it against Photoshop's working
-- directory. A project passed as "." is the usual way to hit this.
function M.test_a_relative_project_is_recorded_as_an_absolute_path()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  S.capture({ "exporter", "config", "write", "--project", root, "--data-dir", dir })
  local config = read_config(dir)
  lunatest.assert_true(config.root:sub(1, 1) == "/")
end

function M.test_write_refuses_somewhere_that_is_not_a_project()
  local bare = (os.tmpname()) .. "-not-a-project"
  kwik.fs.mkdir(bare)
  local dir = S.data_dir(S.storage(), "27", "Developer")

  local _, code = S.capture({ "exporter", "config", "write", "--project", bare, "--data-dir", dir })
  lunatest.assert_equal(9, code)
  lunatest.assert_nil(read_config(dir))
end

-- ---------------------------------------------------------------------------
-- the search
-- ---------------------------------------------------------------------------

-- A machine can carry more than one channel, and the user may open any of them:
-- every folder that exists gets the file.
function M.test_write_reaches_every_channel_that_exists()
  local root = S.book_project()
  local storage = S.storage()

  local _, code = S.capture({ "exporter", "config", "write", "--project", root, "--storage", storage })
  lunatest.assert_equal(0, code)

  for _, channel in ipairs({ "Developer", "External" }) do
    local config = read_config(S.data_dir_path(storage, "27", channel))
    lunatest.assert_true(config, "no kwik.json in " .. channel)
    lunatest.assert_equal(root, config.root)
  end
end

-- --storage replaces the search. If it extended it, this would fall through to
-- the real Photoshop tree and write there — the one thing a flag must not do.
function M.test_storage_replaces_the_search_instead_of_extending_it()
  local root = S.book_project()
  local empty = (os.tmpname()) .. "-uxp-empty"
  kwik.fs.mkdir(empty)

  local _, code = S.capture({ "exporter", "config", "write", "--project", root, "--storage", empty })
  lunatest.assert_equal(12, code)
end

function M.test_data_dir_is_created_when_missing()
  local root = S.book_project()
  local dir = S.data_dir_path(S.storage(), "28", "Developer")

  local _, code = S.capture({ "exporter", "config", "write", "--project", root, "--data-dir", dir })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(read_config(dir))
end

-- ---------------------------------------------------------------------------
-- show
-- ---------------------------------------------------------------------------

function M.test_show_reports_the_file_and_the_folders_searched()
  local root = S.book_project()
  local storage = S.storage()

  S.capture({ "exporter", "config", "write", "--project", root, "--storage", storage })
  local code, doc = S.run({ "config", "show", "--storage", storage }, root)

  lunatest.assert_equal(0, code)
  lunatest.assert_equal("com.kwiksher.kwik5.exporter", doc.plugin)
  lunatest.assert_equal(FILE, doc.file)
  lunatest.assert_equal(root, doc.config.root)
  lunatest.assert_equal(2, #doc.folders)
end

function M.test_show_reports_no_config_when_nothing_was_written_yet()
  local root = S.book_project()
  local storage = S.storage()

  local code, doc = S.run({ "config", "show", "--storage", storage }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_nil(doc.config)
  -- The folders are still listed: the caller needs to know where a file *would*
  -- go, which is the answer to "why is the panel not seeing my project?".
  lunatest.assert_equal(2, #doc.folders)
end

-- The two folders are optional — the panel derives them — so a project whose
-- layout does not predict them still produces a usable file.
function M.test_show_tolerates_a_file_with_only_a_root()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")
  kwik.fs.write(dir .. "/" .. FILE, '{"root":"/somewhere/else"}\n')

  local code, doc = S.run({ "config", "show", "--data-dir", dir }, root)
  lunatest.assert_equal(0, code)
  lunatest.assert_equal("/somewhere/else", doc.config.root)
end

-- ---------------------------------------------------------------------------
-- clear
-- ---------------------------------------------------------------------------

function M.test_clear_removes_the_file_and_leaves_the_folder_alone()
  local root = S.book_project()
  local storage = S.storage()
  local dir = S.data_dir_path(storage, "27", "Developer")

  S.capture({ "exporter", "config", "write", "--project", root, "--storage", storage })
  -- Something else in the folder: the plugin's own storage lives here too.
  kwik.fs.write(dir .. "/other.bin", "keep me")

  local _, code = S.capture({ "exporter", "config", "clear", "--storage", storage })
  lunatest.assert_equal(0, code)
  lunatest.assert_nil(read_config(dir))
  lunatest.assert_true(kwik.fs.exists(dir .. "/other.bin"))
end

function M.test_clear_is_not_an_error_when_there_is_nothing_to_clear()
  local root = S.book_project()
  local _, code = S.capture({ "exporter", "config", "clear", "--storage", S.storage() })
  lunatest.assert_equal(0, code)
end

-- ---------------------------------------------------------------------------
-- the file itself
-- ---------------------------------------------------------------------------

-- An explicit write wins where it can derive a value, but it must not narrow the
-- file: the panel records folders this CLI cannot predict (a psd folder the user
-- picked by hand, a book folder outside Solar2D/App), and re-running `config
-- write` for another reason should not throw them away.
function M.test_a_second_write_keeps_what_it_cannot_derive()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  -- What the panel would have written after a manual pick.
  kwik.fs.write(dir .. "/" .. FILE, kwik.json_encode({
    version = 1,
    root = root,
    psdFolder = "/elsewhere/Photoshop/custom",
    book = "book",
    bookFolder = "/elsewhere/App/custom",
    ["addedBy"] = "the panel",
  }))

  -- `ghost` has no folders on disk, so nothing is derived for them.
  S.capture({ "exporter", "config", "write", "--project", root, "--book", "ghost", "--data-dir", dir })
  local config = read_config(dir)

  lunatest.assert_equal("ghost", config.book)                      -- explicit wins
  lunatest.assert_equal("/elsewhere/Photoshop/custom", config.psdFolder)   -- not derivable: kept
  lunatest.assert_equal("/elsewhere/App/custom", config.bookFolder)        -- not derivable: kept
  lunatest.assert_equal("the panel", config.addedBy)               -- not ours: kept
end

function M.test_a_write_for_a_different_root_does_not_inherit_the_old_folders()
  local root = S.book_project()
  local dir = S.data_dir(S.storage(), "27", "Developer")

  kwik.fs.write(dir .. "/" .. FILE, kwik.json_encode({
    version = 1, root = "/elsewhere", psdFolder = "/elsewhere/Photoshop/x", book = "x",
  }))

  S.capture({ "exporter", "config", "write", "--project", root, "--data-dir", dir })
  local config = read_config(dir)

  lunatest.assert_equal(root, config.root)
  lunatest.assert_equal("biscuit", config.book)
end

function M.test_an_unknown_action_is_a_usage_error()
  local root = S.book_project()
  local _, code = S.capture({ "exporter", "config", "wat", "--project", root, "--data-dir",
    S.data_dir(S.storage(), "27", "Developer") })
  lunatest.assert_equal(1, code)
end

return M
