--- book_scene_spec.lua
-- `kwik book set` — the scene a render needs (the authoring step behind
-- docs/TUI-PLAN.md step 8).
--
-- Until this existed, every cloud render required hand-writing the scene JSON.
-- These specs pin the envelope `kwik cloud render --scene` consumes, and the three
-- things that must be refused rather than written: an unknown page, no tags, and an
-- action naming a tag that is not in the cast list.

local S = require("book_support")

local M = {}

S.suite(M)

local SCENE = ".kwik/scenes/MyBook/p1.json"

function M.test_set_writes_the_render_envelope()
  local out, code = S.run({
    "book", "set", "MyBook", "p1",
    "--tags", "ellie,meadow",
    "--action", "@ellie walks through @meadow.",
    "--json",
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(S.exists(SCENE), "the scene file was not written")

  local payload = kwik.json_decode(out)
  lunatest.assert_equal("MyBook", payload.book)
  lunatest.assert_equal("p1", payload.page)
  lunatest.assert_equal("flat", payload.kind)
  lunatest.assert_equal("ellie", payload.scene.tags[1])
  lunatest.assert_equal("meadow", payload.scene.tags[2])
  lunatest.assert_equal("@ellie walks through @meadow.", payload.scene.action)
  lunatest.assert_true(payload.path:find(SCENE, 1, true) ~= nil, payload.path)
end

function M.test_dry_run_prints_but_writes_nothing()
  local out, code = S.run({
    "book", "set", "MyBook", "p2", "--tags", "ellie", "--action", "@ellie waves.", "--dry-run",
  })
  lunatest.assert_equal(0, code)
  lunatest.assert_true(out:find("cast_render", 1, true) == nil, "the envelope is the render input, not a job")
  lunatest.assert_true(out:find("ellie", 1, true) ~= nil)
  lunatest.assert_equal(false, S.exists(".kwik/scenes/MyBook/p2.json"))
end

function M.test_an_unknown_page_is_refused()
  local _, code = S.run({ "book", "set", "MyBook", "p9", "--tags", "ellie", "--action", "@ellie waves." })
  lunatest.assert_equal(3, code, "a page that does not exist is a conflict, not a write")
  lunatest.assert_equal(false, S.exists(".kwik/scenes/MyBook/p9.json"))
end

function M.test_no_tags_is_refused()
  local _, code = S.run({ "book", "set", "MyBook", "p1", "--tags", "", "--action", "someone walks." })
  lunatest.assert_equal(1, code)
  lunatest.assert_equal(false, S.exists(SCENE))
end

function M.test_an_untagged_action_is_refused()
  -- @biscuit is not in --tags: the render would invent a character the cast
  -- registry has never heard of, and the image would look wrong rather than fail.
  local _, code = S.run({
    "book", "set", "MyBook", "p1", "--tags", "ellie", "--action", "@ellie chases @biscuit.",
  })
  lunatest.assert_equal(3, code)
  lunatest.assert_equal(false, S.exists(SCENE))
end

function M.test_tags_accept_a_leading_at_and_are_deduplicated()
  local out, code = S.run({
    "book", "set", "MyBook", "p2", "--tags", "@ellie, ellie ,meadow",
    "--action", "@ellie looks at @meadow.", "--json",
  })
  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(out)
  lunatest.assert_equal(2, #payload.scene.tags, "duplicates must collapse")
  lunatest.assert_equal("ellie", payload.scene.tags[1])
end

return M
