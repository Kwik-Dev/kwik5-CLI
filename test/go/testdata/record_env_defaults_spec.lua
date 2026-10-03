--- record_env_defaults_spec.lua
-- Go-test scaffolding (SPEC.md §25.11): with no `--record-fps`/`--record-hold`,
-- the runner exports the documented defaults (fps 15, hold 2 s).
--
-- Run only by `test/go/record_test.go`.
local M = {}

function M.test_record_defaults_reach_the_environment()
  lunatest.assert_equal("1", kwik.env("KWIK_E2E_RECORD"))
  lunatest.assert_equal("15", kwik.env("KWIK_E2E_RECORD_FPS"))
  lunatest.assert_equal("2", kwik.env("KWIK_E2E_RECORD_HOLD"))
end

return M
