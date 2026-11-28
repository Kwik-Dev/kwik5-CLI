--- cloud_price_spec.lua
-- `M.CREDITS_PER_UNIT` — the offline price table — must equal the decision log.
--
-- The table exists so a command can quote a price *before* it can reach the server: a
-- `cloud render --dry-run`, and the wizard's render screen. It is a second
-- implementation of "what does a thing cost", so it drifts silently when it drifts at
-- all: nothing crashes, the quote is simply wrong.
--
-- That is not hypothetical. `video_clip` sat at **20** credits per second while
-- decisions.md D13 says **5** — four times too high — and no command read it at the
-- time, so nothing failed and no user noticed. The first feature that priced a clip
-- offline would have shipped the 4× error. These specs pin every entry to the decision
-- that owns it, so the next drift fails a test instead of a customer.
--
-- The server is still authoritative at run time (`cloud credits` prints its own list);
-- this is the offline copy, and it has to agree with the document either way.

local cloud = require("lib.cloud")

local M = {}

function M.test_video_clip_is_five_credits_per_second()
  -- D13: "video clip, per second of output | 5 credits | $0.50".
  lunatest.assert_equal(5, cloud.price("video_clip", 1))
  lunatest.assert_equal(20, cloud.price("video_clip", 4), "a four-second clip is 20 credits, not 80")
end

function M.test_every_entry_matches_the_decision_that_owns_it()
  -- D13's table, plus D15 (music_bed) and D17 (upscale). A tool missing from this
  -- table is not priced offline at all, which is a quieter failure than a wrong number:
  -- the quote is `nil` and the caller decides whether that is acceptable.
  lunatest.assert_equal(2, cloud.price("cast_render", 1), "D13: image render")
  lunatest.assert_equal(1, cloud.price("tts_speak", 1), "D13: narration, per minute")
  lunatest.assert_equal(40, cloud.price("cast_train", 1), "D13: Cast LoRA training")
  lunatest.assert_equal(1, cloud.price("music_bed", 1), "D15: music bed, per minute")
  lunatest.assert_equal(1, cloud.price("upscale", 1), "D17: upscale, per image")
end

function M.test_an_unpriced_tool_is_nil_and_units_default_to_one()
  lunatest.assert_equal(nil, cloud.price("not_a_tool", 1))
  lunatest.assert_equal(2, cloud.price("cast_render", nil), "units default to 1")
  lunatest.assert_equal(10, cloud.price("cast_render", 5))
end

return M
