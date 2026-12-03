-- Commit picker for codediff.nvim.
--
-- <leader>gc  pick a commit (or ALL) from the current branch and diff it
-- <leader>gC  same, but only commits touching the current file
--
-- The base revision is detected (main, master, origin/main, ...). Choosing a
-- commit opens `:CodeDiff <parent> <commit>`; choosing ALL opens the branch
-- diff (`:CodeDiff main...`) or the working tree when the branch has no
-- commits on top of its base. The preview pane lists the changed files of the
-- highlighted entry as a tree with per-file line stats.

local M = {}

local ns = vim.api.nvim_create_namespace("codediff_commits_preview")

local LOG_FORMAT = "--format=%h%x09%ar%x09%an%x09%s"
local FALLBACK_LIMIT = 200
local BASE_CANDIDATES = { "main", "master", "origin/main", "origin/master" }

local STATUS_HL = {
  A = "CodeDiffStatusAdded",
  D = "CodeDiffStatusDeleted",
  M = "CodeDiffStatusModified",
  R = "CodeDiffStatusRenamed",
  U = "CodeDiffStatusUntracked",
}

local function git(root, args)
  local cmd = { "git", "-C", root }
  vim.list_extend(cmd, args)
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then return nil end
  return out
end

local function rev_exists(root, rev)
  vim.fn.systemlist({ "git", "-C", root, "rev-parse", "--verify", "--quiet", rev .. "^{commit}" })
  return vim.v.shell_error == 0
end

local function empty_tree(root)
  local out = git(root, { "hash-object", "-t", "tree", "/dev/null" })
  return out and out[1] or "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
end

local function parent_of(root, sha)
  if rev_exists(root, sha .. "~1") then return sha .. "~1" end
  return empty_tree(root)
end

local function git_toplevel(dir)
  if not dir or vim.fn.isdirectory(dir) ~= 1 then return nil end

  local out = git(dir, { "rev-parse", "--show-toplevel" })
  if out and out[1] and out[1] ~= "" then return out[1] end
  return nil
end

-- Searches the current buffer's directory first, then the working directory, so
-- that pickers opened from a virtual buffer (a CodeDiff pane, a scratch buffer,
-- a deleted file) still resolve the repository. Returns the candidates it tried
-- when nothing matches, for the error message.
local function repo_root()
  local name = vim.api.nvim_buf_get_name(0)
  local candidates, seen = {}, {}

  local function add(dir)
    if not dir or dir == "" or seen[dir] then return end
    seen[dir] = true
    candidates[#candidates + 1] = dir
  end

  if name ~= "" then add(vim.fs.dirname(name)) end
  add(vim.fn.getcwd())

  for _, dir in ipairs(candidates) do
    if vim.fn.isdirectory(dir) == 1 then
      local root = vim.fs.root(dir, ".git")
      if root then return root end
    end
  end

  for _, dir in ipairs(candidates) do
    local root = git_toplevel(dir)
    if root then return root end
  end

  return nil, candidates
end

local function default_base(root)
  for _, rev in ipairs(BASE_CANDIDATES) do
    if rev_exists(root, rev) then return rev end
  end

  local upstream = git(root, { "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}" })
  if upstream and upstream[1] and upstream[1] ~= "" then return upstream[1] end

  local head = git(root, { "symbolic-ref", "--short", "refs/remotes/origin/HEAD" })
  if head and head[1] and head[1] ~= "" then return head[1] end
  return nil
end

local function current_relpath(root)
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then return nil end

  local rel = vim.fs.relpath(root, vim.fs.normalize(name))
  if not rel or rel:sub(1, 2) == ".." then return nil end
  return rel
end

local function git_log(root, range, path, limit)
  local args = { "log", "--no-color", LOG_FORMAT }
  if range then args[#args + 1] = range end
  if limit then
    args[#args + 1] = "-n"
    args[#args + 1] = tostring(limit)
  end
  args[#args + 1] = "--"
  if path then args[#args + 1] = path end
  return git(root, args) or {}
end

local function with_path(args, path)
  if not path then return args end

  local scoped = vim.deepcopy(args)
  scoped[#scoped + 1] = "--"
  scoped[#scoped + 1] = path
  return scoped
end

-- Diff spec -> git arguments. A commit is shown with `git show`, a range or
-- the working tree with `git diff`, and both accept the same --numstat /
-- --name-status flags.
local function spec_args(spec, flag, path)
  local args
  if spec.kind == "show" then
    args = { "show", flag, "--format=", spec.rev }
  else
    args = { "diff", flag, spec.range }
  end
  return with_path(args, path)
end

local function parse_numstat(out)
  local files = {}
  for _, line in ipairs(out or {}) do
    local ins, del, path = line:match("^(%S+)\t(%S+)\t(.*)$")
    if path then
      local binary = ins == "-"
      files[#files + 1] = {
        path = path,
        insertions = binary and 0 or tonumber(ins),
        deletions = binary and 0 or tonumber(del),
        binary = binary,
      }
    end
  end
  return files
end

-- Authoritative A/M/D/R per path: numstat alone cannot distinguish an addition
-- from a modification that only inserts lines.
local function parse_name_status(out)
  local statuses = {}
  for _, line in ipairs(out or {}) do
    local status, rest = line:match("^(%a)%d*\t(.*)$")
    if status then
      -- Renames and copies carry `old<TAB>new`; the new path is the one numstat lists.
      statuses[rest:match("^.*\t(.*)$") or rest] = status
    end
  end
  return statuses
end

local function untracked_files(root, path)
  local args = { "ls-files", "--others", "--exclude-standard" }
  if path then
    args[#args + 1] = "--"
    args[#args + 1] = path
  end

  local files = {}
  for _, file_path in ipairs(git(root, args) or {}) do
    files[#files + 1] = { path = file_path, insertions = 0, deletions = 0, untracked = true }
  end
  return files
end

local function status_of(file)
  if file.untracked then return "U" end
  if file.status then return file.status end
  if file.binary then return "M" end
  if file.insertions > 0 and file.deletions == 0 then return "A" end
  if file.insertions == 0 and file.deletions > 0 then return "D" end
  return "M"
end

local function file_icon(path)
  local ok, icons = pcall(require, "mini.icons")
  if not ok then return "", nil end
  local icon, hl = icons.get("file", path)
  return icon or "", hl
end

local function build_tree(files)
  local tree = { dirs = {}, files = {} }
  for _, file in ipairs(files) do
    local parts = vim.split(file.path, "/", { plain = true })
    local node = tree
    for i = 1, #parts - 1 do
      node.dirs[parts[i]] = node.dirs[parts[i]] or { dirs = {}, files = {} }
      node = node.dirs[parts[i]]
    end
    node.files[#node.files + 1] = { name = parts[#parts], file = file }
  end
  return tree
end

-- Fold chains of single-child directories into one row, so a path like
-- dist/src/main shows as `dist/src/main` instead of three nested rows.
local function compact(node, name)
  while #node.files == 0 and vim.tbl_count(node.dirs) == 1 do
    local child_name, child = next(node.dirs)
    name = name .. "/" .. child_name
    node = child
  end
  return name, node
end

local function collect_rows(node, depth, rows)
  local dirs = vim.tbl_keys(node.dirs)
  table.sort(dirs)
  for _, name in ipairs(dirs) do
    local label, child = compact(node.dirs[name], name)
    rows[#rows + 1] = { kind = "dir", depth = depth, name = label }
    collect_rows(child, depth + 1, rows)
  end

  table.sort(node.files, function(a, b) return a.name < b.name end)
  for _, entry in ipairs(node.files) do
    rows[#rows + 1] = { kind = "file", depth = depth, name = entry.name, file = entry.file }
  end
end

local function row_text(segments)
  local text, spans, col = "", {}, 0
  for _, seg in ipairs(segments) do
    text = text .. seg.text
    if seg.hl and seg.text ~= "" then
      spans[#spans + 1] = { start = col, stop = col + #seg.text, hl = seg.hl }
    end
    col = col + #seg.text
  end
  return text, spans
end

local function stat_segments(file)
  if file.untracked then return {} end
  if file.binary then return { { text = "bin", hl = "CodeDiffExplorerStatBinary" } } end

  local segments = {}
  if file.insertions > 0 then
    segments[#segments + 1] = { text = "+" .. file.insertions, hl = "CodeDiffExplorerStatInsertions" }
  end
  if file.insertions > 0 and file.deletions > 0 then segments[#segments + 1] = { text = " " } end
  if file.deletions > 0 then
    segments[#segments + 1] = { text = "-" .. file.deletions, hl = "CodeDiffExplorerStatDeletions" }
  end
  return segments
end

local function totals_line(files)
  local insertions, deletions, binary, untracked = 0, 0, 0, 0
  for _, file in ipairs(files) do
    insertions = insertions + file.insertions
    deletions = deletions + file.deletions
    if file.binary then binary = binary + 1 end
    if file.untracked then untracked = untracked + 1 end
  end

  local segments = {
    { text = string.format("%d file%s", #files, #files == 1 and "" or "s"), hl = "CodeDiffExplorerStatFiles" },
  }
  if insertions > 0 then
    segments[#segments + 1] = { text = "  +" .. insertions, hl = "CodeDiffExplorerStatInsertions" }
  end
  if deletions > 0 then
    segments[#segments + 1] = { text = "  -" .. deletions, hl = "CodeDiffExplorerStatDeletions" }
  end
  if binary > 0 then
    segments[#segments + 1] = { text = "  " .. binary .. " binary", hl = "CodeDiffExplorerStatBinary" }
  end
  if untracked > 0 then
    segments[#segments + 1] = { text = "  " .. untracked .. " untracked", hl = "CodeDiffStatusUntracked" }
  end
  return segments
end

-- Returns the preview buffer lines plus highlight spans for one picker entry.
local function preview_lines(root, item)
  local numstat = git(root, vim.list_extend({ "--no-pager" }, spec_args(item.spec, "--numstat", item.path)))
  local files = parse_numstat(numstat)

  local statuses = parse_name_status(git(root, vim.list_extend({ "--no-pager" }, spec_args(item.spec, "--name-status", item.path))))
  for _, file in ipairs(files) do
    file.status = statuses[file.path]
  end

  if item.include_untracked then vim.list_extend(files, untracked_files(root, item.path)) end
  local lines, spans = {}, {}

  local function push(segments)
    local text, row_spans = row_text(segments)
    local row = #lines
    lines[#lines + 1] = text
    for _, span in ipairs(row_spans) do
      span.row = row
      spans[#spans + 1] = span
    end
  end

  push({ { text = item.title, hl = "CodeDiffHistoryTitle" } })
  if item.subtitle then push({ { text = item.subtitle, hl = "Comment" } }) end
  if #files == 0 then
    push({})
    push({ { text = "No changed files", hl = "Comment" } })
    return lines, spans
  end

  push(totals_line(files))
  push({})

  local rows = {}
  collect_rows(build_tree(files), 0, rows)

  local prefixes, widths, max_width = {}, {}, 0
  for i, row in ipairs(rows) do
    if row.kind == "dir" then
      prefixes[i] = { { text = string.rep("  ", row.depth) .. "▾ " .. row.name .. "/", hl = "Directory" } }
    else
      local status = status_of(row.file)
      local icon, icon_hl = file_icon(row.file.path)
      prefixes[i] = {
        { text = string.rep("  ", row.depth) },
        { text = status, hl = STATUS_HL[status] },
        { text = "  " },
        { text = icon .. " ", hl = icon_hl },
        { text = row.name },
      }
      local text = row_text(prefixes[i])
      widths[i] = vim.fn.strdisplaywidth(text)
      max_width = math.max(max_width, widths[i])
    end
  end

  for i, row in ipairs(rows) do
    if row.kind == "dir" then
      push(prefixes[i])
    else
      local segments = vim.deepcopy(prefixes[i])
      local stats = stat_segments(row.file)
      if #stats > 0 then
        segments[#segments + 1] = { text = string.rep(" ", max_width - widths[i] + 2) }
        vim.list_extend(segments, stats)
      end
      push(segments)
    end
  end

  return lines, spans
end

local function preview(root, buf_id, item)
  local lines, spans = preview_lines(root, item)

  vim.bo[buf_id].modifiable = true
  vim.api.nvim_buf_set_lines(buf_id, 0, -1, false, lines)
  vim.bo[buf_id].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf_id, ns, 0, -1)
  for _, span in ipairs(spans) do
    pcall(vim.api.nvim_buf_set_extmark, buf_id, ns, span.row, span.start, {
      end_col = span.stop,
      hl_group = span.hl,
    })
  end
end

function M.pick(opts)
  opts = opts or {}

  local root, searched = repo_root()
  if not root then
    vim.notify(
      "CodeDiff commits: no git repository at " .. table.concat(searched, " or "),
      vim.log.levels.WARN
    )
    return
  end

  local path = opts.path and current_relpath(root) or nil
  if opts.path and not path then
    vim.notify("CodeDiff commits: current buffer is not a file in this repository", vim.log.levels.WARN)
    return
  end

  local base = default_base(root)
  local range = base and (base .. "..HEAD")
  local commits = range and git_log(root, range, path) or {}
  if #commits == 0 then
    range = nil
    commits = git_log(root, nil, path, FALLBACK_LIMIT)
  end

  local count = #commits
  local count_label = string.format("%d commit%s", count, count == 1 and "" or "s")

  -- `:CodeDiff base...` diffs merge-base(base, HEAD) against the working tree,
  -- so the preview resolves the same merge-base instead of using `git diff A...`
  -- (which stops at HEAD and would hide uncommitted edits).
  local merge_base = range and (git(root, { "merge-base", base, "HEAD" }) or {})[1] or nil

  local items = {}
  if merge_base then
    items[#items + 1] = {
      text = string.format("ALL  %s...  (%s)", base, count_label),
      title = string.format("ALL  %s...", base),
      subtitle = string.format("%s · merge-base vs working tree", count_label),
      cmd = base .. "...",
      spec = { kind = "diff", range = merge_base },
      path = path,
      include_untracked = true,
    }
  end

  items[#items + 1] = {
    text = "UNCOMMITTED  working tree vs HEAD",
    title = "UNCOMMITTED  working tree vs HEAD",
    subtitle = "staged + unstaged + untracked",
    cmd = "",
    spec = { kind = "diff", range = "HEAD" },
    path = path,
    include_untracked = true,
  }

  for _, line in ipairs(commits) do
    local sha, when, author, subject = line:match("^(%S+)\t([^\t]*)\t([^\t]*)\t(.*)$")
    if sha then
      items[#items + 1] = {
        text = string.format("%s  %-14s  %s", sha, when, subject),
        title = string.format("%s  %s", sha, subject),
        subtitle = string.format("%s · %s", author, when),
        cmd = string.format("%s %s", parent_of(root, sha), sha),
        spec = { kind = "show", rev = sha },
        path = path,
      }
    end
  end

  local repo_arg = ""
  if vim.fs.normalize(vim.fn.getcwd()) ~= vim.fs.normalize(root) then
    repo_arg = "--repo " .. vim.fn.fnameescape(root) .. " "
  end
  local path_arg = path and (" -- " .. vim.fn.fnameescape(path)) or ""

  require("mini.pick").start({
    source = {
      name = "CodeDiff commits",
      items = items,
      preview = function(buf_id, item) preview(root, buf_id, item) end,
      choose = function(item)
        local cmd = vim.trim("CodeDiff " .. repo_arg .. item.cmd) .. path_arg
        vim.schedule(function() vim.cmd(cmd) end)
      end,
    },
  })
end

return M
