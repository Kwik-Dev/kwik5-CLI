--- install_support.lua
-- INTERNAL: the fixture behind the `kwik install` argv specs (SPEC.md §27.2).
--
-- A throwaway project plus a local plugin tarball, and a runner that drives
-- `cli.main` with `print` captured. Everything here is offline and `--dry-run`:
-- the download, the digest and the tree swap — which need a release API — are
-- `test/go/install_test.go`'s. `capture` also points `lib.install.skins_dir` at
-- a scratch directory, so no spec can write into the user's own
-- `~/Library/Application Support/Corona/Simulator/Skins`.
--
-- `kwik test` puts this directory on `package.path`, so `require` finds it.

local cli = require("cli")

local M = {}

-- the project the specs install into (nothing does, but the plan resolves)
M.root = nil
-- a directory that is not a project at all: exit 9
M.NOPROJ = nil
-- a local plugin tarball. `--dry-run` never reads it, so its bytes do not matter.
M.PLUGIN = nil
-- where the four skins would go; only the patched `skins_dir` knows about it
M.SKINS = nil

function M.prepare()
  local tmp = kwik.env("TMPDIR") or "/tmp"
  M.root = tmp .. "/kwik-lunatest-install"
  M.NOPROJ = tmp .. "/kwik-lunatest-install-noproj"
  M.PLUGIN = tmp .. "/kwik-lunatest-install-plugin.tgz"
  M.SKINS = tmp .. "/kwik-lunatest-install-skins"
  for _, dir in ipairs({ M.root, M.NOPROJ, M.SKINS }) do
    kwik.fs.rm_rf(dir)
  end

  kwik.fs.write(M.root .. "/.kwik/project.json", '{"manifestVersion":1,"project":"install"}\n')
  kwik.fs.write(M.root .. "/Solar2D/main.lua", "return {}\n")
  kwik.fs.mkdir(M.NOPROJ)
  kwik.fs.write(M.PLUGIN, "not really a tarball\n")

  _G.KWIK_TEST_CLEANUP = M.cleanup
end

function M.cleanup()
  if kwik.env("KWIK_E2E_KEEP") ~= "1" then
    for _, dir in ipairs({ M.root, M.NOPROJ, M.SKINS }) do
      if dir then
        kwik.fs.rm_rf(dir)
      end
    end
    if M.PLUGIN then
      kwik.fs.rm_rf(M.PLUGIN)
    end
  end
  M.root, M.NOPROJ, M.PLUGIN, M.SKINS = nil, nil, nil, nil
end

function M.suite(suite)
  suite.suite_setup = M.prepare
end

-- capture(argv) -> exit code, stdout. The JSON document goes through `print`,
-- which is a global lookup, so it can be swapped for the duration of the call.
function M.capture(argv)
  local install = require("lib.install")
  local real_skins = install.skins_dir
  install.skins_dir = function()
    return M.SKINS
  end

  local out, real_print = {}, print
  print = function(line) out[#out + 1] = tostring(line) end
  local ok, code = pcall(cli.main, argv)
  print = real_print
  install.skins_dir = real_skins
  if not ok then
    error(code, 0)
  end
  return code, table.concat(out, "\n")
end

-- tree(root) -> a sorted "path sha256" listing of everything under root, so a
-- spec can prove a dry run changed nothing at all.
function M.tree(root)
  local out = {}
  local function walk(dir)
    for _, name in ipairs(kwik.fs.list(dir) or {}) do
      local path = dir .. "/" .. name
      if kwik.fs.is_dir(path) then
        out[#out + 1] = path .. "/"
        walk(path)
      else
        local digest = kwik.fs.sha256(path)
        out[#out + 1] = path .. " " .. tostring(digest and digest.sha256 or "?")
      end
    end
  end
  walk(root)
  table.sort(out)
  return table.concat(out, "\n")
end

return M
