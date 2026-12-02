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

  -- `printed` OR `covered`, and a covered tool names the install that covers it.
  --
  -- `covered` is the documented behaviour for a tool whose install command is already claimed — `ffprobe`
  -- ships with `ffmpeg`, the Python packages come with the venv (lua/commands/setup.lua:249). Asserting
  -- `printed` for every tool therefore only passed on a machine that already had ffmpeg, and failed on a
  -- bare runner for five days (kwik5-CLI#21). The contract is: one block per *distinct* command, and every
  -- covered tool points at a command another record also carries.
  local by_command = {}
  for _, tool in ipairs(doc.tools or {}) do
    lunatest.assert_true(tool.action == "printed" or tool.action == "covered",
      tool.id .. ": action " .. tostring(tool.action))
    lunatest.assert_true(tool.command ~= nil, tool.id .. " must name the command that resolves it")
    if tool.action == "printed" then
      by_command[tool.command] = (by_command[tool.command] or 0) + 1
      lunatest.assert_true(tool.block:find("then `kwik doctor` will see it:", 1, true) ~= nil,
        tool.id .. ": " .. tostring(tool.block))
    end
  end
  for _, tool in ipairs(doc.tools or {}) do
    if tool.action == "covered" then
      lunatest.assert_true((by_command[tool.command] or 0) > 0,
        tool.id .. " is covered by a command nothing else prints: " .. tostring(tool.command))
    end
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
