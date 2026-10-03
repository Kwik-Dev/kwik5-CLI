--- font_spec.lua
-- `kwik font` — the pinned catalog and where `fetch` would put it (SPEC.md
-- §27.3). Everything here is offline: `list` never touches the network, and
-- every `fetch` is `--dry-run`, so no spec downloads a font. The download path
-- (checksum, skip, `--force`) is `test/go/font_test.go`'s.

local S = require("font_support")
local M = {}

S.suite(M)

-- ---------------------------------------------------------------------------
-- list
-- ---------------------------------------------------------------------------

function M.test_list_is_the_catalog_and_needs_no_project()
  -- `--project` points at nothing on purpose: `list` is project-free
  local out, code = S.capture({ "font", "list", "--json", "--project", "/nonexistent/no/such" })
  lunatest.assert_equal(0, code)

  local payload = kwik.json_decode(out)
  lunatest.assert_equal(7, #payload.fonts)

  local first = payload.fonts[1]
  lunatest.assert_equal("Roboto-Regular", first.name)
  lunatest.assert_equal("Roboto-Regular.ttf", first.file)
  lunatest.assert_equal(64, #first.sha256)
  lunatest.assert_true(first.sha256:match("^%x+$") ~= nil, "sha256 should be hex")
  lunatest.assert_true(first.url:match("^https://") ~= nil, "a pinned https source")

  -- the catalogue keeps the script's exact file names, and `--font` takes the
  -- stem, so the two must agree for every entry
  for _, entry in ipairs(payload.fonts) do
    lunatest.assert_equal(entry.name, entry.file:gsub("%.ttf$", ""))
  end
end

function M.test_list_keeps_the_scripts_file_names()
  -- the names the template's `fetch_google_fonts.sh` wrote, and that project code
  -- references (docs/UTILITIES.md §1.3): all seven, spelled exactly as before
  local out, code = S.capture({ "font", "list", "--json" })
  lunatest.assert_equal(0, code)

  local files = {}
  for _, entry in ipairs(kwik.json_decode(out).fonts) do
    files[#files + 1] = entry.file
  end
  lunatest.assert_equal(
    "Roboto-Regular.ttf,Roboto-Bold.ttf,Roboto-Italic.ttf,Roboto-Medium.ttf,"
      .. "NotoSansJP-Regular.ttf,NotoSansJP-Bold.ttf,NotoSansJP-Medium.ttf",
    table.concat(files, ","))
end

-- ---------------------------------------------------------------------------
-- fetch: the target rule
-- ---------------------------------------------------------------------------

function M.test_fetch_defaults_to_the_books_assets_fonts()
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--project", S.root,
  })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal(S.root .. "/Solar2D/App/MyBook/assets/fonts", plan.target)
  lunatest.assert_equal("MyBook", plan.book)
  lunatest.assert_equal("env.book", plan.source)
  lunatest.assert_equal(true, plan.dryRun)
  lunatest.assert_equal(false, plan.changed)
  lunatest.assert_equal(7, #plan.fonts)
  for _, row in ipairs(plan.fonts) do
    lunatest.assert_equal("planned", row.status)
  end
end

function M.test_fetch_honours_the_book_flag()
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--project", S.root, "--book", "Other",
  })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal(S.root .. "/Solar2D/App/Other/assets/fonts", plan.target)
  lunatest.assert_equal("Other", plan.book)
  lunatest.assert_equal("--book", plan.source)
end

function M.test_fetch_target_overrides_the_book_and_needs_no_project()
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--target", "/tmp/kwik-font-target",
  })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal("/tmp/kwik-font-target", plan.target)
  lunatest.assert_equal("--target", plan.source)
  lunatest.assert_equal(nil, plan.book)
end

function M.test_fetch_without_a_book_falls_back_to_the_script_directory()
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--project", S.TWO,
  })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal(S.TWO .. "/Solar2D/fonts", plan.target)
  lunatest.assert_equal("fallback", plan.source)
  lunatest.assert_equal(nil, plan.book)
end

-- ---------------------------------------------------------------------------
-- fetch: selection, usage and the dry run
-- ---------------------------------------------------------------------------

function M.test_font_flag_selects_the_named_files()
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--project", S.root,
    "--font", "Roboto-Bold", "--font", "NotoSansJP-Regular",
  })
  lunatest.assert_equal(0, code)

  local plan = kwik.json_decode(out)
  lunatest.assert_equal(2, #plan.fonts)
  lunatest.assert_equal("Roboto-Bold", plan.fonts[1].name)
  lunatest.assert_equal("NotoSansJP-Regular", plan.fonts[2].name)
end

function M.test_an_unknown_font_is_exit_1()
  local _, code = S.capture({ "font", "fetch", "--project", S.root, "--font", "Comic-Sans" })
  lunatest.assert_equal(1, code)
end

function M.test_an_unknown_verb_is_exit_1()
  local _, code = S.capture({ "font", "download", "--project", S.root })
  lunatest.assert_equal(1, code)
end

function M.test_dry_run_writes_nothing()
  local target = S.root .. "/Solar2D/App/MyBook/assets/fonts"
  local out, code = S.capture({
    "font", "fetch", "--dry-run", "--json", "--project", S.root,
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(target, kwik.json_decode(out).target)

  lunatest.assert_true(not kwik.fs.is_dir(target), "dry run should not create the target")
  lunatest.assert_true(not kwik.fs.is_file(target .. "/Roboto-Regular.ttf"),
    "dry run should not write a font")
end

return M
