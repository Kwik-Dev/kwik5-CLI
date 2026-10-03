-- lib.fonts — the pinned Google-font catalog (`kwik font`, SPEC.md §27.3).
--
-- The template's `Scripts/fetch_google_fonts.sh` fetched seven static files
-- from two `google/fonts` paths that no longer resolve (the base URLs are 404
-- because the family was republished as a variable font); the names it wrote are
-- what the project's Solar2D code references, so this catalog keeps them
-- verbatim (`Roboto-Regular.ttf`, `NotoSansJP-{Regular,Medium,Bold}.ttf`;
-- `--font` selects the stem, e.g. `Roboto-Regular`).
--
-- Every entry therefore pins a source that still serves the **static** files —
-- both verified by download on 2026-10-01 — and carries their sha256:
--
--   * Roboto: `google/fonts` at commit `ff11ed91`, path `apache/roboto/static/`
--     (Roboto v3.005, the last static release before the repo went
--     variable-only). A commit-pinned raw URL cannot change under us.
--   * Noto Sans JP: `fonts.gstatic.com` at version `v56`, the `files` URL the
--     Google Fonts Developer API lists for the family (the TTF form, i.e. the
--     whole Japanese font, not the CSS API's 35 KB subsets). The URL names the
--     font version, so a later release cannot silently replace its bytes.
--
-- The catalog is data: a source that rots is one `url` + `sha256` pair to
-- re-pin. `kwik font fetch` verifies the digest through `kwik.http.download`
-- (SPEC.md D-L: a mismatch is exit 4, never a silent file) and skips a target
-- that already matches, which is why the digest is of a file on disk here too.

local M = {}

-- The env var that replaces each entry's scheme+host, so a test can serve the
-- same paths from a stub. **Test-only**: nothing in the CLI's usage, help or
-- README mentions it, and an unset variable leaves the pinned URLs alone.
M.BASE_ENV = "KWIK_TEST_FONT_BASE"

-- The catalog, in the order the script fetched it (Roboto, then Noto Sans JP).
-- The name is the file stem — the value `--font` takes.
local CATALOG = {
  {
    name = "Roboto-Regular",
    file = "Roboto-Regular.ttf",
    url = "https://raw.githubusercontent.com/google/fonts/ff11ed915971ee26c88f442f37308142d4217979"
      .. "/apache/roboto/static/Roboto-Regular.ttf",
    sha256 = "f9ced9ac76e56da8cca1048b21e0c7da83740296a949e1997ae5db04d7b18cec",
  },
  {
    name = "Roboto-Bold",
    file = "Roboto-Bold.ttf",
    url = "https://raw.githubusercontent.com/google/fonts/ff11ed915971ee26c88f442f37308142d4217979"
      .. "/apache/roboto/static/Roboto-Bold.ttf",
    sha256 = "ba82c0823fde58727ac97c2c6ceec967969a1082f1417aef7d4ffa5e5caef834",
  },
  {
    name = "Roboto-Italic",
    file = "Roboto-Italic.ttf",
    url = "https://raw.githubusercontent.com/google/fonts/ff11ed915971ee26c88f442f37308142d4217979"
      .. "/apache/roboto/static/Roboto-Italic.ttf",
    sha256 = "0a571abea19be301a8bd851f8f70aad448e813f006b01d0c5583e419c9640b85",
  },
  {
    name = "Roboto-Medium",
    file = "Roboto-Medium.ttf",
    url = "https://raw.githubusercontent.com/google/fonts/ff11ed915971ee26c88f442f37308142d4217979"
      .. "/apache/roboto/static/Roboto-Medium.ttf",
    sha256 = "edccc7f374e3ac6b30b1a4a3ddd1d8d1e53bdfea153d449c4df375be7225bd3d",
  },
  {
    name = "NotoSansJP-Regular",
    file = "NotoSansJP-Regular.ttf",
    url = "https://fonts.gstatic.com/s/notosansjp/v56/"
      .. "-F6jfjtqLzI2JPCgQBnw7HFyzSD-AsregP8VFBEj75vY0rw-oME.ttf",
    sha256 = "d930d5d52d15231c283089760f84584272ad5e37e14607ba0d19c798e7a9caec",
  },
  {
    name = "NotoSansJP-Bold",
    file = "NotoSansJP-Bold.ttf",
    url = "https://fonts.gstatic.com/s/notosansjp/v56/"
      .. "-F6jfjtqLzI2JPCgQBnw7HFyzSD-AsregP8VFPYk75vY0rw-oME.ttf",
    sha256 = "c5b7b9d6a6eb682b0d4e6bbb38509575fd2759a28f147daa74714d1359a7909e",
  },
  {
    name = "NotoSansJP-Medium",
    file = "NotoSansJP-Medium.ttf",
    url = "https://fonts.gstatic.com/s/notosansjp/v56/"
      .. "-F6jfjtqLzI2JPCgQBnw7HFyzSD-AsregP8VFCMj75vY0rw-oME.ttf",
    sha256 = "7b8bbb543db880657eca298118e701a09fadeaac3e417a5012040ec98336d9c2",
  },
}

-- base() -> the test override, without its trailing slash, or nil
local function base()
  local value = kwik.env(M.BASE_ENV)
  if value == nil or value == "" then
    return nil
  end
  return (value:gsub("/+$", ""))
end

-- catalog() -> { {name, file, url, sha256}, … }
--
-- A fresh list each call, so no caller can edit the pinned data. With
-- M.BASE_ENV set (tests only) every url keeps its path but takes the override's
-- scheme+host, which is how the fetch specs point at a stub server.
function M.catalog()
  local override = base()
  local out = {}
  for i, entry in ipairs(CATALOG) do
    local url = entry.url
    if override then
      url = override .. (url:gsub("^https?://[^/]+", ""))
    end
    out[i] = { name = entry.name, file = entry.file, url = url, sha256 = entry.sha256 }
  end
  return out
end

-- find(catalog, name) -> entry | nil
function M.find(catalog, name)
  for _, entry in ipairs(catalog) do
    if entry.name == name then
      return entry
    end
  end
  return nil
end

-- names(catalog) -> { "Roboto-Bold", … } in catalog order, for the usage hint
-- that an unknown `--font` prints.
function M.names(catalog)
  local out = {}
  for i, entry in ipairs(catalog) do
    out[i] = entry.name
  end
  return out
end

return M
