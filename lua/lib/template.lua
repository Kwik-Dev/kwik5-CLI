-- lib.template — merging a template checkout into an existing directory.
--
-- Backs `kwik new --force`, which must be safe to point at a directory that
-- already has work in it: only top-level entries that are missing are copied,
-- and an entry that already exists is left completely alone (SPEC.md §6).

local M = {}

-- merge_missing(src, dst) -> added (names), kept (names)
--
-- Deliberately top-level only: an existing `img/` in the target is not merged
-- into, not overwritten and not deleted, because the target's `img/` may be the
-- user's own and has nothing to do with the template's.
--
-- `.git` is never copied: the template's history is not the user's, and a
-- checkout's `.git` appearing in their directory would turn `git init` into a
-- commit onto the template's history.
function M.merge_missing(src, dst)
  local added, kept = {}, {}

  for _, entry in ipairs(kwik.fs.list(src)) do
    if entry ~= ".git" then
      if kwik.fs.exists(dst .. "/" .. entry) then
        kept[#kept + 1] = entry
      else
        kwik.fs.copy_tree(src .. "/" .. entry, dst .. "/" .. entry)
        added[#added + 1] = entry
      end
    end
  end

  return added, kept
end

return M
