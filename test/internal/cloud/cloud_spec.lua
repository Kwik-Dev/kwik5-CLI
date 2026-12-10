--- cloud_spec.lua
-- `kwik cloud` — the client half of Kwik Cloud (docs/TUI-PLAN.md §3, T0).
--
-- What must hold: the key is stored private and never printed, a refusal is
-- readable, and a submit carries an Idempotency-Key (without one the ledger
-- refuses the job, which is how a retry avoids paying twice).

local S = require("cloud_support")
local cloud = require("lib.cloud")

local M = {}

S.suite(M)

function M.test_fingerprint_never_shows_the_key()
  local key = "polar_oat_0123456789abcdef"
  local shown = cloud.fingerprint(key)
  lunatest.assert_equal("key:…cdef", shown)
  lunatest.assert_true(shown:find(key, 1, true) == nil, "the fingerprint must not contain the key")
  lunatest.assert_equal("(none)", cloud.fingerprint(nil))
end

function M.test_saved_key_is_private()
  S.reset()
  local path = cloud.save({ key = "polar_oat_secret_secret_9999", endpoint = "http://x" })
  lunatest.assert_equal(cloud.config_path(), path)
  lunatest.assert_equal("600", S.file_mode(path))
  local loaded = cloud.load()
  lunatest.assert_equal("polar_oat_secret_secret_9999", loaded.key)
end

function M.test_requests_carry_auth_and_idempotency()
  S.reset()
  S.respond(201, { job_id = "job_1" })
  cloud.request("/v1/jobs", { method = "POST", key = "k1", body = { a = 1 }, idempotency_key = "idem-9" })
  lunatest.assert_equal("Bearer k1", S.calls[1].headers["authorization"])
  lunatest.assert_equal("idem-9", S.calls[1].headers["idempotency-key"])
end

function M.test_classify_the_four_outcomes()  lunatest.assert_equal("ok", cloud.classify({ status = 200, ok = true, body = {} }).kind)
  lunatest.assert_equal("unauthorized", cloud.classify({ status = 401, ok = false, body = {} }).kind)
  lunatest.assert_equal("offline", cloud.classify({ offline = true, error = "refused" }).kind)

  local refused = cloud.classify({
    status = 402,
    ok = false,
    body = { error = "insufficient_credits", estimated_cost = 2, credits_available = 0, top_up_url = "https://k/credits" },
  })
  lunatest.assert_equal("refused", refused.kind)
  lunatest.assert_true(refused.message:find("needs 2", 1, true) ~= nil)
  lunatest.assert_true(refused.hint:find("https://k/credits", 1, true) ~= nil)
end

-- Measured 2026-12-10: stage answered 503 `licence_check_unavailable` while Polar rate-limited
-- the shared Worker egress (3 unauthenticated validations/second). The client used to print
-- "the service returned 503", which reads like a bug in the key or the server; the retry window
-- is the one thing a user can act on.
function M.test_a_busy_licence_service_is_its_own_outcome()
  local busy = cloud.classify({
    status = 503,
    ok = false,
    body = {
      error = "licence_check_unavailable",
      message = "the licence service did not answer in time; retry shortly",
      upstream_status = 429,
      retry_after = 889,
    },
  })
  lunatest.assert_equal("unavailable", busy.kind)
  lunatest.assert_equal(889, busy.retry_after)
  lunatest.assert_true(busy.message:find("889s", 1, true) ~= nil, busy.message)
  lunatest.assert_true(busy.hint:find("retry shortly", 1, true) ~= nil)

  -- No number is still honest: say so instead of inventing a wait.
  local anon = cloud.classify({ status = 503, ok = false, body = {} })
  lunatest.assert_equal("unavailable", anon.kind)
  lunatest.assert_true(anon.message:find("retry shortly", 1, true) ~= nil, anon.message)
end

function M.test_status_without_a_key_exits_3()
  S.reset()
  kwik.fs.write(cloud.config_path(), "{}")
  local out, code = S.capture({ "cloud", "status" })
  lunatest.assert_equal(3, code)
  lunatest.assert_true(out == "" or out:find("signed", 1, true) ~= nil)
end

-- `--key-stdin` reads io.read, which a spec can stub. That is the whole reason
-- the flag exists: the interactive path stays interactive, the tested path does
-- not need a terminal.
local function with_stdin(line, fn)
  local real = io.read
  io.read = function() return line end
  local ok, a, b = pcall(fn)
  io.read = real
  if not ok then error(a, 0) end
  return a, b
end

function M.test_login_refused_stores_nothing()
  S.reset()
  S.respond(401, { error = "unauthorized" })
  local key = "polar_oat_rejected_key_1234"
  local _, code = with_stdin(key, function()
    return S.capture({ "cloud", "login", "--key-stdin" })
  end)
  lunatest.assert_equal(2, code, "a rejected key is a usage-level failure")
  lunatest.assert_equal(nil, cloud.load(), "a rejected key must not be stored")
end

function M.test_login_stores_the_key_without_printing_it()
  S.reset()
  S.respond(200, { credits_available = 42, credit_usd = 0.1, top_up_url = "https://k/credits", tools = {} })
  local key = "polar_oat_valid_key_abcd"
  local out, code = with_stdin(key, function()
    return S.capture({ "cloud", "login", "--key-stdin", "--json" })
  end)
  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(out)
  lunatest.assert_equal("key:…abcd", payload.fingerprint)
  lunatest.assert_true(out:find(key, 1, true) == nil, "the key must never be printed")
  lunatest.assert_equal("600", S.file_mode(cloud.config_path()))
  lunatest.assert_equal(key, cloud.load().key)
end

function M.test_login_validates_against_the_endpoint_it_is_about_to_store()
  S.reset()
  S.respond(200, { credits_available = 7, credit_usd = 0.1, top_up_url = "https://k/credits", tools = {} })
  local key = "polar_oat_sandbox_key_9999"
  local _, code = with_stdin(key, function()
    return S.capture({ "cloud", "login", "--key-stdin", "--endpoint", "https://sandbox.example.workers.dev/" })
  end)
  lunatest.assert_equal(0, code, "a login with --endpoint must not fall back to the stored endpoint")
  lunatest.assert_equal(
    "https://sandbox.example.workers.dev/v1/credits",
    S.calls[#S.calls].url,
    "the key is validated against the endpoint being stored, not against localhost"
  )
  lunatest.assert_equal("https://sandbox.example.workers.dev", cloud.load().endpoint,
    "the trailing slash is not stored")
end

function M.test_credits_prints_the_price_list()
  S.reset()
  kwik.fs.write(cloud.config_path(), kwik.json_encode({ key = "k1", endpoint = "http://x" }))
  S.respond(200, {
    credits_available = 104,
    credit_usd = 0.1,
    top_up_url = "https://k/credits",
    tools = {
      { tool = "cast_render", credits_per_unit = 2, unit = "image" },
      { tool = "video_clip", credits_per_unit = 5, unit = "second" },
    },
  })
  -- Asserted on the machine contract: `log.note` writes to stdout directly, so a
  -- spec can only capture `print`. Text formatting is cosmetic; the numbers are not.
  local out, code = S.capture({ "cloud", "credits", "--json" })
  lunatest.assert_equal(0, code)
  local payload = kwik.json_decode(out)
  lunatest.assert_equal(104, payload.credits_available)
  lunatest.assert_equal(0.1, payload.credit_usd)
  local video
  for _, tool in ipairs(payload.tools) do
    if tool.tool == "video_clip" then video = tool end
  end
  lunatest.assert_equal(5, video.credits, "video is 5 credits per second (D13)")
end

function M.test_render_dry_run_sends_nothing()
  S.reset()
  local scene = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-scene.json"
  kwik.fs.write(scene, kwik.json_encode({
    book = "biscuit", page = "p1", kind = "flat",
    scene = { tags = { "ellie" }, action = "@ellie walks." },
    cast = { ellie = { name = "Ellie", kind = "character", description = "a girl", subject_id = 15 } },
  }))
  local out, code = S.capture({ "cloud", "render", "--scene", scene, "--dry-run" })
  lunatest.assert_equal(0, code)
  lunatest.assert_equal(0, #S.calls, "a dry run must not touch the network")
  lunatest.assert_true(out:find("cast_render", 1, true) ~= nil)
end

function M.test_render_refusal_is_exit_5()
  S.reset()
  kwik.fs.write(cloud.config_path(), kwik.json_encode({ key = "k1", endpoint = "http://x" }))
  local scene = (kwik.env("TMPDIR") or "/tmp") .. "/kwik-lunatest-scene2.json"
  kwik.fs.write(scene, kwik.json_encode({ book = "b", page = "p1", scene = { tags = {}, action = "x" } }))
  S.respond(402, { error = "insufficient_credits", estimated_cost = 2, credits_available = 0, top_up_url = "https://k" })
  local _, code = S.capture({ "cloud", "render", "--scene", scene })
  lunatest.assert_equal(5, code)
end

return M
