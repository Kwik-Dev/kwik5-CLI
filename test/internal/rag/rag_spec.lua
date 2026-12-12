--- rag_spec.lua
-- `kwik rag` — reading the local Guaardvark knowledge base.
--
-- What must hold: the query reaches the right route with the right body, an
-- absent backend is a diagnosis and not a stack trace, and "no results" is not
-- an error. Guaardvark is optional, so nothing here needs it running.

local S = require("rag_support")

local M = {}

S.suite(M)

function M.test_search_posts_the_query_to_the_retrieve_route()
  S.reset()
  S.respond(200, {
    data = {
      detailed_nodes = {
        {
          node_id = "n1",
          rank = 1,
          score = 0.79,
          content_preview = "Kwik supports the following Photoshop blend modes.",
          metadata = { source_filename = "blend_mode.md", chunk_position = 2 },
        },
      },
      metrics = { top_score = 0.79, retrieval_time = 0.5 },
    },
  })

  local _, code = S.run({ "search", "blend mode", "--limit", "3" })

  lunatest.assert_equal(0, code)
  lunatest.assert_equal(1, #S.calls)
  lunatest.assert_equal("POST", S.calls[1].method)
  lunatest.assert_true(
    S.calls[1].url:find("/api/rag-debug/retrieve", 1, true) ~= nil,
    "search must use the chunk route, not the synthesizing one"
  )

  -- The seam sits above lib/http's JSON encoding, so the stub sees the table
  -- the command built. That is the wire body, one encode earlier.
  local body = S.calls[1].body
  lunatest.assert_equal("blend mode", body.query)
  lunatest.assert_equal(3, body.top_k)
end

function M.test_search_joins_positional_words_into_one_query()
  S.reset()
  S.respond(200, { data = { detailed_nodes = {}, metrics = {} } })

  S.run({ "search", "caption", "property" })

  lunatest.assert_equal("caption property", S.calls[1].body.query)
end

function M.test_search_json_carries_source_and_score()
  S.reset()
  S.respond(200, {
    data = {
      detailed_nodes = {
        {
          node_id = "n1",
          score = 0.79,
          content_preview = "text",
          metadata = { source_filename = "blend_mode.md", chunk_position = 2 },
        },
      },
      metrics = { top_score = 0.79 },
    },
  })

  local out, code = S.run({ "search", "blend", "--json" })

  lunatest.assert_equal(0, code)
  local doc = kwik.json_decode(out)
  lunatest.assert_equal(1, doc.count)
  lunatest.assert_equal("blend_mode.md", doc.results[1].source)
  lunatest.assert_equal(0.79, doc.results[1].score)
end

function M.test_no_results_is_success_not_failure()
  S.reset()
  S.respond(200, { data = { detailed_nodes = {}, metrics = {} } })

  local _, code = S.run({ "search", "nonexistent thing" })

  lunatest.assert_equal(0, code)
end

function M.test_ask_uses_the_answer_route()
  S.reset()
  S.respond(200, {
    response = "Multiply and Screen.",
    sources = {
      { doc_id = "d1", score = 0.85, text = "…", metadata = { source_filename = "blend_mode.md" } },
    },
  })

  local out, code = S.run({ "ask", "which blend modes", "--json" })

  lunatest.assert_equal(0, code)
  lunatest.assert_true(S.calls[1].url:find("/api/docs/query", 1, true) ~= nil)
  local doc = kwik.json_decode(out)
  lunatest.assert_equal("Multiply and Screen.", doc.answer)
  lunatest.assert_equal("blend_mode.md", doc.sources[1].source)

  lunatest.assert_equal("which blend modes", S.calls[1].body.question)
end

function M.test_an_offline_backend_exits_4_with_a_next_step()
  S.reset()
  S.offline("connection refused")

  local _, code = S.run({ "status", "--url", "http://localhost:5999" })

  lunatest.assert_equal(4, code)
end

function M.test_a_missing_route_exits_5()
  S.reset()
  S.respond(404, { error = "Not Found" })

  local _, code = S.run({ "status", "--url", "http://localhost:5999" })

  lunatest.assert_equal(5, code)
end

function M.test_status_reports_the_vector_count()
  S.reset()
  S.respond(200, { status = "ok", version = "3.10.0", uptime_seconds = 10 })
  S.respond(200, {
    data = {
      health_score = 1.0,
      health_issues = {},
      index_stats = {
        cached_indexes = {
          global = {
            vector_store = { rows = 2852, chunks = 2852, documents = 356, embed_dim = 768 },
          },
        },
      },
    },
  })

  local out, code = S.run({ "status", "--json" })

  lunatest.assert_equal(0, code)
  local doc = kwik.json_decode(out)
  lunatest.assert_equal(2852, doc.vectors)
  lunatest.assert_equal(356, doc.documents)
  lunatest.assert_equal(768, doc.embed_dim)
end

function M.test_an_empty_index_is_reported_as_a_failure()
  S.reset()
  S.respond(200, { status = "ok", version = "3.10.0" })
  S.respond(200, {
    data = {
      health_score = 1.0,
      index_stats = {
        cached_indexes = { global = { vector_store = { rows = 1, documents = 1, embed_dim = 768 } } },
      },
    },
  })

  local _, code = S.run({ "status" })

  -- health_score said 1.0; the row count is the honest number.
  lunatest.assert_equal(5, code)
end

function M.test_usage_errors_exit_1()
  S.reset()
  for _, argv in ipairs({ {}, { "bogus" }, { "search" }, { "ask" } }) do
    local _, code = S.run(argv)
    lunatest.assert_equal(1, code)
  end
end

function M.test_endpoint_override_beats_the_platform_default()
  S.reset()
  S.respond(200, { status = "ok", version = "3.10.0" })
  S.respond(200, { data = { index_stats = { cached_indexes = {} } } })

  S.run({ "status", "--url", "http://example:1234/" })

  lunatest.assert_equal("http://example:1234/api/health", S.calls[1].url)
end

return M
