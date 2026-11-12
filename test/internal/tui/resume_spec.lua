--- resume_spec.lua
-- The resume seam on its own (`lib.tui.save` / `lib.tui.load`).
--
-- Deliberately not about the wizard: wiring resume into `init` has failed three times,
-- so the mechanism gets pinned first, with no screens and no CLI in the way. When the
-- wiring lands it should be able to say "init calls this and reads index" and nothing
-- more.

local S = require("tui_support")
local tui = require("lib.tui")

local M = {}

S.suite(M)

local function path_for(name)
  return (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-resume-" .. name .. ".json"
end

function M.test_save_then_load_round_trips_the_durable_facts()
  local path = path_for("round")
  kwik.exec("rm -f '" .. path .. "'")

  local written = tui.save({ index = 3, book = "MyBook", pages = { "p1", "p2" } }, path)
  lunatest.assert_equal(path, written)
  lunatest.assert_true(kwik.fs.exists(path), "save must write the file")

  local loaded = tui.load(path)
  lunatest.assert_equal(3, loaded.index)
  lunatest.assert_equal("MyBook", loaded.book)
  lunatest.assert_equal("p2", loaded.pages[2])
end

function M.test_load_without_a_file_is_nil_not_an_error()
  local path = path_for("missing")
  kwik.exec("rm -f '" .. path .. "'")
  lunatest.assert_equal(nil, tui.load(path))
end

function M.test_load_of_a_corrupt_file_is_nil_not_a_crash()
  local path = path_for("corrupt")
  kwik.fs.write(path, "{ this is not json")
  lunatest.assert_equal(nil, tui.load(path))
end

function M.test_the_saved_file_holds_no_key()
  local path = path_for("nokey")
  tui.save({ index = 2, book = "B", pages = {} }, path)
  local text = kwik.fs.read(path):lower()
  -- "key" must not appear as a field name; the file is a position, not a credential.
  lunatest.assert_true(text:find('"key"', 1, true) == nil, text)
end

return M
