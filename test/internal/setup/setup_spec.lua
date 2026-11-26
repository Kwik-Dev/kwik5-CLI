--- setup_spec.lua
-- `kwik setup` — ask first, and never escalate privileges (SPEC.md §30).
--
-- The command is project-free and its assertions are host-independent: a spec
-- must never be able to install anything, so every case here answers
-- non-interactively (print/skip) or is a usage error. The pinned block wording
-- and the executable-vs-print decision live in `test/go/toolchain_test.go`,
-- where the probes are injected; this suite covers the command surface.

local cli = require("cli")
local M = {}

-- capture(argv) -> exit code, stdout: `kwik setup` prints its document through
-- print, so patching print is enough to read it back.
local function capture(argv)
  local out, real_print = {}, print
  print = function(line) out[#out + 1] = line end
  local code = cli.main(argv)
  print = real_print
  return code, table.concat(out, "\n")
end

function M.test_an_unknown_tools_value_is_a_usage_error()
  lunatest.assert_equal(1, (capture({ "setup", "--tools=whatever" })))
end

-- `--print-install` and `--tools=install` ask for different things, so together
-- they are a usage error rather than a silent choice.
function M.test_print_install_and_tools_install_disagree()
  lunatest.assert_equal(1, (capture({ "setup", "--print-install", "--tools=install" })))
end

-- print mode runs nothing and reports one record per tool that is not ok, each
-- carrying the block `kwik doctor` will then agree with.
function M.test_print_mode_runs_nothing_and_returns_the_document()
  local code, out = capture({ "setup", "--tools=print", "--json" })
  lunatest.assert_equal(0, code)

  local doc = kwik.json_decode(out)
  lunatest.assert_equal("print", doc.mode)
  lunatest.assert_true(doc.venv ~= nil, "the document must name the venv")
  lunatest.assert_true(doc.venv:find("/.kwik/venv", 1, true) ~= nil, doc.venv)

  for _, tool in ipairs(doc.tools or {}) do
    lunatest.assert_equal("printed", tool.action)
    lunatest.assert_true(tool.block:find("then `kwik doctor` will see it:", 1, true) ~= nil,
      tool.id .. ": " .. tostring(tool.block))
  end
end

-- skip is a first-class answer: nothing runs, and every unresolved tool says so.
function M.test_skip_installs_nothing()
  local code, out = capture({ "setup", "--tools=skip", "--json" })
  lunatest.assert_equal(0, code)

  local doc = kwik.json_decode(out)
  lunatest.assert_equal("skip", doc.mode)
  lunatest.assert_equal(0, doc.installed)
  lunatest.assert_equal(0, doc.failed)
  for _, tool in ipairs(doc.tools or {}) do
    lunatest.assert_equal("skipped", tool.action)
  end
end

return M
