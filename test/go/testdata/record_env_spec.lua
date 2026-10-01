--- record_env_spec.lua
-- Go-test scaffolding (SPEC.md §25.11): `kwik test --record` must export its
-- flags to `test/e2e/e2e_support.lua` through the environment, because the e2e
-- spec is loaded in the same VM and never sees `ctx`.
--
-- Run only by `test/go/record_test.go` (it lives under `test/go/testdata`, not
-- in the default `test/specs` + `test/internal` scan).
local M = {}

function M.test_record_flags_reach_the_environment()
  lunatest.assert_equal("1", kwik.env("KWIK_E2E_RECORD"))
  lunatest.assert_equal("10", kwik.env("KWIK_E2E_RECORD_FPS"))
  lunatest.assert_equal("3", kwik.env("KWIK_E2E_RECORD_HOLD"))
end

return M
