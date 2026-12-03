local M = {}

local INBOX_DIR = ".review-inbox"
local DRAFT_DIR = "drafts/current"
local READY_DIR = "ready"
local SCHEMA_VERSION = 1
local REVIEW_NAMESPACE = vim.api.nvim_create_namespace("ReviewInboxDraft")
local DASHBOARD_NAMESPACE = vim.api.nvim_create_namespace("ReviewInboxDashboard")
local MAX_REVIEW_JSON_BYTES = 1024 * 1024
local gutter_targets = {}
local sync_status_watchers
local close_popup
local status_watchers = {}
local scheduled_status_refresh = {}
local popup = { buf = nil, win = nil, root = nil, items = nil }

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Review inbox" })
end

local function normalize(path)
  return vim.fs.normalize(path)
end

local function git_root(path)
  local result = vim.system({ "git", "-C", path, "rev-parse", "--show-toplevel" }, { text = true }):wait()
  if result.code ~= 0 then
    return nil, vim.trim(result.stderr or "")
  end

  local root = normalize(vim.trim(result.stdout))
  return vim.uv.fs_realpath(root) or root
end

local function safe_relative_path(path)
  if type(path) ~= "string" or path == "" or path:match("^/") then
    return false
  end

  local normalized = normalize(path)
  if normalized ~= path or normalized == "." or normalized == ".." then
    return false
  end

  for segment in path:gmatch("[^/]+") do
    if segment == "." or segment == ".." then
      return false
    end
  end
  return true
end

local function relative_path(root, path)
  local relative = vim.fs.relpath(root, path)
  if not relative or not safe_relative_path(relative) then
    return nil
  end

  return relative
end

local function codediff_target(bufnr)
  -- CodeDiff exposes no public Lua API for mapping a pane buffer to its worktree side.
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  if not lifecycle then
    return nil
  end

  local ok, tabpage = pcall(lifecycle.find_tabpage_by_buffer, bufnr)
  if not ok or not tabpage then
    return nil
  end

  local context_ok, context = pcall(lifecycle.get_git_context, tabpage)
  local buffers_ok, original_buf, modified_buf = pcall(lifecycle.get_buffers, tabpage)
  local paths_ok, original, modified = pcall(lifecycle.get_paths, tabpage)
  if not context_ok or not buffers_ok or not paths_ok or not context or not context.git_root then
    return nil, "Could not read the active CodeDiff session"
  end

  local side, path
  if bufnr == original_buf then
    side, path = "old", original and original.relative
  elseif bufnr == modified_buf then
    side, path = "new", modified and modified.relative
  else
    return nil, "The current buffer is not one of the CodeDiff file panes"
  end

  if not safe_relative_path(path) then
    return nil, "The current CodeDiff side has no safe worktree-relative file path"
  end

  local root, err = git_root(context.git_root)
  if not root then
    return nil, "Cannot resolve the CodeDiff worktree: " .. err
  end

  return { root = root, file = path, side = side }
end

local function resolve_target(bufnr)
  local target, codediff_err = codediff_target(bufnr)
  if target then
    return target
  end
  if codediff_err then
    return nil, codediff_err
  end

  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" or name:match("^%a[%w+.-]*://") then
    return nil, "The current buffer is not a worktree file or a CodeDiff file pane"
  end
  if vim.bo[bufnr].buftype ~= "" then
    return nil, "The current buffer is not a file"
  end

  local file = normalize(vim.fn.fnamemodify(name, ":p"))
  file = vim.uv.fs_realpath(file) or file
  local dir = vim.fn.isdirectory(file) == 1 and file or vim.fs.dirname(file)
  local root, err = git_root(dir)
  if not root then
    return nil, "Cannot find the current file's Git worktree: " .. err
  end

  local relative = relative_path(root, file)
  if not relative then
    return nil, "The current file is outside its Git worktree"
  end

  return { root = root, file = relative, side = "new" }
end

M.resolve_target = resolve_target

local function read_json(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    return nil
  end
  if stat.type ~= "file" then
    return nil, "Expected a regular file at " .. path
  end
  if stat.size > MAX_REVIEW_JSON_BYTES then
    return nil, "Review file exceeds the 1 MiB limit: " .. path
  end

  local lines = vim.fn.readfile(path, "b")
  local ok, value = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok or type(value) ~= "table" then
    return nil, "Invalid JSON in " .. path
  end

  return value
end

local function write_json_atomic(path, value)
  local encoded = vim.json.encode(value)
  local temp = string.format("%s.tmp.%d.%d", path, vim.fn.getpid(), vim.uv.hrtime())
  if vim.fn.writefile({ encoded }, temp, "b") ~= 0 then
    return nil, "Could not write " .. temp
  end

  vim.uv.fs_chmod(temp, 384) -- 0600
  if vim.fn.rename(temp, path) ~= 0 then
    vim.fn.delete(temp)
    return nil, "Could not atomically replace " .. path
  end

  return true
end

local function new_id(seed)
  return vim.fn.sha256(table.concat({ seed, tostring(vim.fn.getpid()), tostring(vim.uv.hrtime()) }, "\0")):sub(1, 32)
end

local function draft_paths(root)
  local inbox = root .. "/" .. INBOX_DIR
  return inbox, inbox .. "/" .. DRAFT_DIR, inbox .. "/" .. READY_DIR
end

local function ensure_directory(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    vim.fn.mkdir(path, "p", 448) -- 0700
    stat = vim.uv.fs_lstat(path)
  end
  if not stat or stat.type ~= "directory" then
    return nil, "Expected a real directory at " .. path
  end
  return true
end

local function ensure_draft(root)
  local inbox, draft_dir = draft_paths(root)
  local inbox_ok, inbox_err = ensure_directory(inbox)
  if not inbox_ok then
    return nil, inbox_err
  end
  local parent_ok, parent_err = ensure_directory(inbox .. "/drafts")
  if not parent_ok then
    return nil, parent_err
  end
  local draft_ok, draft_err = ensure_directory(draft_dir)
  if not draft_ok then
    return nil, draft_err
  end

  local manifest_path = draft_dir .. "/_batch.json"
  local manifest, err = read_json(manifest_path)
  if err then
    return nil, err
  end
  if manifest then
    if
      manifest.schemaVersion ~= SCHEMA_VERSION
      or manifest.worktreeRoot ~= root
      or type(manifest.batchId) ~= "string"
      or #manifest.batchId ~= 32
      or not manifest.batchId:match("^[a-f0-9]+$")
    then
      return nil, "The current review draft has an invalid or mismatched manifest"
    end
    return draft_dir, manifest
  end

  manifest = {
    schemaVersion = SCHEMA_VERSION,
    batchId = new_id(root),
    worktreeRoot = root,
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  }
  local ok, write_err = write_json_atomic(manifest_path, manifest)
  if not ok then
    return nil, write_err
  end

  return draft_dir, manifest
end

local function selected_excerpt(bufnr, first_line, last_line)
  local end_line = math.min(last_line, first_line + 3)
  local lines = vim.api.nvim_buf_get_lines(bufnr, first_line - 1, end_line, false)
  local excerpt = table.concat(lines, "\n")
  if #excerpt > 1200 then
    excerpt = excerpt:sub(1, 1200)
  end
  return excerpt
end

local function valid_comment(comment)
  return type(comment) == "table"
    and type(comment.id) == "string"
    and type(comment.body) == "string"
    and vim.trim(comment.body) ~= ""
    and #comment.body <= 16000
    and type(comment.startLine) == "number"
    and comment.startLine % 1 == 0
    and type(comment.endLine) == "number"
    and comment.endLine % 1 == 0
    and (
      -- CodeDiff uses 0/0 for file-level comments with no line anchor.
      (comment.startLine == 0 and comment.endLine == 0)
      or (comment.startLine >= 1 and comment.endLine >= comment.startLine)
    )
    and (comment.side == "old" or comment.side == "new")
end

local function read_batch_comments(root, batch_dir, batch_id, only_file, status)
  local manifest, manifest_err = read_json(batch_dir .. "/_batch.json")
  if manifest_err then
    return nil, manifest_err
  end
  if
    not manifest
    or manifest.schemaVersion ~= SCHEMA_VERSION
    or manifest.batchId ~= batch_id
    or manifest.worktreeRoot ~= root
  then
    return nil, "Review batch manifest does not match this worktree"
  end

  local names = only_file and { vim.fn.sha256(only_file) .. ".json" } or vim.fn.readdir(batch_dir)
  local comments = {}
  for _, name in ipairs(names) do
    if #name == 69 and name:match("^[0-9a-f]+%.json$") then
      local document, document_err = read_json(batch_dir .. "/" .. name)
      if document_err then
        return nil, document_err
      end
      if document then
        if
          document.schemaVersion ~= SCHEMA_VERSION
          or not safe_relative_path(document.sourceFile)
          or vim.fn.sha256(document.sourceFile) ~= name:sub(1, 64)
          or type(document.comments) ~= "table"
        then
          return nil, "Invalid review-comment document: " .. name
        end

        for _, comment in ipairs(document.comments) do
          if not valid_comment(comment) then
            return nil, "Invalid review comment in " .. document.sourceFile
          end
          comments[#comments + 1] = {
            sourceFile = document.sourceFile,
            comment = comment,
            status = status,
            batchDir = batch_dir,
          }
        end
      end
    end
  end
  return comments
end

local function read_batch_status(root, batch_dir, batch_id)
  local status, err = read_json(batch_dir .. "/_status.json")
  if err then
    return nil, err
  end
  if not status then
    return "queued"
  end
  if
    status.schemaVersion ~= SCHEMA_VERSION
    or status.batchId ~= batch_id
    or status.worktreeRoot ~= root
    or type(status.updatedAt) ~= "string"
    or not status.updatedAt:match("^%d%d%d%d%-%d%d%-%d%dT")
    or (
      status.status ~= "queued"
      and status.status ~= "sent-to-agent"
      and status.status ~= "done"
    )
  then
    return nil, "Invalid review batch status: " .. batch_id
  end
  return status.status
end

local function read_active_comments(root, only_file)
  local inbox, draft_dir, ready_dir = draft_paths(root)
  local comments, warnings = {}, {}
  local inbox_stat = vim.uv.fs_lstat(inbox)
  if not inbox_stat then
    return comments, warnings
  end
  if inbox_stat.type ~= "directory" then
    return nil, { "Expected a real directory at " .. inbox }
  end

  local drafts_dir = inbox .. "/drafts"
  local drafts_stat = vim.uv.fs_lstat(drafts_dir)
  if drafts_stat and drafts_stat.type ~= "directory" then
    return nil, { "Expected a real directory at " .. drafts_dir }
  end
  local draft_stat = vim.uv.fs_lstat(draft_dir)
  if draft_stat and draft_stat.type ~= "directory" then
    return nil, { "Expected a real directory at " .. draft_dir }
  end
  if draft_stat then
    local manifest, manifest_err = read_json(draft_dir .. "/_batch.json")
    if manifest_err then
      warnings[#warnings + 1] = manifest_err
    elseif manifest then
      if
        manifest.schemaVersion ~= SCHEMA_VERSION
        or manifest.worktreeRoot ~= root
        or type(manifest.batchId) ~= "string"
        or #manifest.batchId ~= 32
        or not manifest.batchId:match("^[a-f0-9]+$")
      then
        warnings[#warnings + 1] = "The current review draft has an invalid or mismatched manifest"
      else
        local draft_comments, comments_err = read_batch_comments(root, draft_dir, manifest.batchId, only_file, "draft")
        if comments_err then
          warnings[#warnings + 1] = comments_err
        else
          vim.list_extend(comments, draft_comments)
        end
      end
    end
  end

  local ready_stat = vim.uv.fs_lstat(ready_dir)
  if ready_stat and ready_stat.type ~= "directory" then
    warnings[#warnings + 1] = "Expected a real directory at " .. ready_dir
  elseif ready_stat then
    for _, batch_id in ipairs(vim.fn.readdir(ready_dir)) do
      if #batch_id == 32 and batch_id:match("^[a-f0-9]+$") then
        local batch_dir = ready_dir .. "/" .. batch_id
        local batch_stat = vim.uv.fs_lstat(batch_dir)
        if batch_stat and batch_stat.type == "directory" then
          local status, status_err = read_batch_status(root, batch_dir, batch_id)
          if status_err then
            warnings[#warnings + 1] = status_err
          elseif status ~= "done" then
            local batch_comments, batch_err = read_batch_comments(root, batch_dir, batch_id, only_file, status)
            if batch_err then
              warnings[#warnings + 1] = batch_err
            else
              vim.list_extend(comments, batch_comments)
            end
          end
        end
      end
    end
  end

  table.sort(comments, function(a, b)
    if a.sourceFile ~= b.sourceFile then
      return a.sourceFile < b.sourceFile
    end
    if a.comment.startLine ~= b.comment.startLine then
      return a.comment.startLine < b.comment.startLine
    end
    if a.status ~= b.status then
      return a.status < b.status
    end
    return tostring(a.comment.createdAt or "") < tostring(b.comment.createdAt or "")
  end)
  return comments, warnings
end

local function remove_gutter_mousemap(bufnr)
  if vim.b[bufnr].review_inbox_mousemap then
    pcall(vim.keymap.del, "n", "<LeftMouse>", { buffer = bufnr })
    vim.b[bufnr].review_inbox_mousemap = nil
  end
  gutter_targets[bufnr] = nil
end

local function forward_left_mouse()
  local key = vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true)
  vim.api.nvim_feedkeys(key, "n", false)
end

local function refresh_buffer(bufnr, target)
  if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, REVIEW_NAMESPACE, 0, -1)
  gutter_targets[bufnr] = nil
  target = target or resolve_target(bufnr)
  if not target then
    remove_gutter_mousemap(bufnr)
    return
  end

  local comments = read_active_comments(target.root, target.file)
  if not comments then
    remove_gutter_mousemap(bufnr)
    return
  end

  local by_line = {}
  for _, item in ipairs(comments) do
    if item.sourceFile == target.file then
      local line = item.comment.startLine
      if line >= 1 and not by_line[line] and line <= vim.api.nvim_buf_line_count(bufnr) then
        by_line[line] = { sourceFile = item.sourceFile, commentId = item.comment.id }
        vim.api.nvim_buf_set_extmark(bufnr, REVIEW_NAMESPACE, line - 1, 0, {
          sign_text = "›",
          sign_hl_group = "Comment",
          priority = 8,
        })
      end
    end
  end

  if next(by_line) then
    gutter_targets[bufnr] = { root = target.root, by_line = by_line }
    if not vim.b[bufnr].review_inbox_mousemap then
      local ok = pcall(vim.keymap.set, "n", "<LeftMouse>", function()
        local mouse = vim.fn.getmousepos()
        local click_target = gutter_targets[bufnr]
        local comment = click_target and click_target.by_line[mouse.line]
        local on_marker = mouse.screenrow > 0
          and mouse.screencol > 0
          and vim.fn.screenstring(mouse.screenrow, mouse.screencol) == "›"
        if
          comment
          and on_marker
          and mouse.winid ~= 0
          and vim.api.nvim_win_is_valid(mouse.winid)
          and vim.api.nvim_win_get_buf(mouse.winid) == bufnr
        then
          vim.api.nvim_set_current_win(mouse.winid)
          vim.api.nvim_win_set_cursor(mouse.winid, { mouse.line, math.max(0, mouse.column - 1) })
          M.show(click_target.root, comment)
          return
        end
        forward_left_mouse()
      end, {
        buffer = bufnr,
        desc = "Open review comments from gutter",
        unique = true,
      })
      if ok then
        vim.b[bufnr].review_inbox_mousemap = true
      end
    end
  else
    remove_gutter_mousemap(bufnr)
  end
end

local function refresh_buffers(root, only_file)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buftype == "" then
      local target = resolve_target(bufnr)
      if target and target.root == root and (not only_file or target.file == only_file) then
        refresh_buffer(bufnr, target)
      end
    end
  end
  if sync_status_watchers then
    sync_status_watchers(root)
  end
end

local function refresh_buffers_for_startup()
  local roots = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buftype == "" then
      local target = resolve_target(bufnr)
      if target then
        refresh_buffer(bufnr, target)
        roots[target.root] = true
      end
    end
  end
  if sync_status_watchers then
    for root in pairs(roots) do
      sync_status_watchers(root)
    end
  end
end

local function close_fs_event(watcher)
  if not watcher then
    return
  end
  pcall(function()
    watcher:stop()
    watcher:close()
  end)
end

local function schedule_status_refresh(root)
  if scheduled_status_refresh[root] then
    return
  end
  scheduled_status_refresh[root] = true
  vim.defer_fn(function()
    scheduled_status_refresh[root] = nil
    refresh_buffers(root)

    if popup.win and vim.api.nvim_win_is_valid(popup.win) and popup.root == root then
      local row = vim.api.nvim_win_get_cursor(popup.win)[1]
      local selected = popup.items and popup.items[row]
      local focus = selected and { sourceFile = selected.sourceFile, commentId = selected.comment.id } or nil
      local comments, warnings = read_active_comments(root)
      if not comments or #comments == 0 then
        close_popup()
      else
        M.show(root, focus)
        if warnings and #warnings > 0 then
          notify(warnings[1], vim.log.levels.WARN)
        end
      end
    end
  end, 75)
end

local function start_status_watch(path, root)
  local watcher = vim.uv.new_fs_event()
  local ok, started, err = pcall(function()
    return watcher:start(path, {}, function(event_err)
      if event_err then
        vim.schedule(function()
          notify("Review inbox status watcher failed: " .. tostring(event_err), vim.log.levels.WARN)
        end)
      else
        schedule_status_refresh(root)
      end
    end)
  end)
  if not ok or not started then
    close_fs_event(watcher)
    return nil, err or started
  end
  return watcher
end

sync_status_watchers = function(root)
  local inbox, _, ready_dir = draft_paths(root)
  local inbox_stat = vim.uv.fs_lstat(inbox)
  local bucket = status_watchers[root]
  if not inbox_stat or inbox_stat.type ~= "directory" then
    if bucket then
      close_fs_event(bucket.inbox)
      close_fs_event(bucket.ready)
      for _, watcher in pairs(bucket.batches) do
        close_fs_event(watcher)
      end
      status_watchers[root] = nil
    end
    return
  end

  bucket = bucket or { batches = {} }
  status_watchers[root] = bucket
  if not bucket.inbox then
    bucket.inbox = start_status_watch(inbox, root)
  end

  local ready_stat = vim.uv.fs_lstat(ready_dir)
  if not ready_stat or ready_stat.type ~= "directory" then
    close_fs_event(bucket.ready)
    bucket.ready = nil
    for _, watcher in pairs(bucket.batches) do
      close_fs_event(watcher)
    end
    bucket.batches = {}
    return
  end
  if not bucket.ready then
    bucket.ready = start_status_watch(ready_dir, root)
  end

  local active = {}
  for _, batch_id in ipairs(vim.fn.readdir(ready_dir)) do
    if #batch_id == 32 and batch_id:match("^[a-f0-9]+$") then
      local batch_dir = ready_dir .. "/" .. batch_id
      local batch_stat = vim.uv.fs_lstat(batch_dir)
      if batch_stat and batch_stat.type == "directory" then
        local status = read_batch_status(root, batch_dir, batch_id)
        if status ~= "done" then
          active[batch_id] = true
          if not bucket.batches[batch_id] then
            bucket.batches[batch_id] = start_status_watch(batch_dir, root)
          end
        elseif bucket.batches[batch_id] then
          close_fs_event(bucket.batches[batch_id])
          bucket.batches[batch_id] = nil
        end
      end
    end
  end
  for batch_id, watcher in pairs(bucket.batches) do
    if not active[batch_id] then
      close_fs_event(watcher)
      bucket.batches[batch_id] = nil
    end
  end
end

local function close_all_status_watchers()
  for root, bucket in pairs(status_watchers) do
    close_fs_event(bucket.inbox)
    close_fs_event(bucket.ready)
    for _, watcher in pairs(bucket.batches) do
      close_fs_event(watcher)
    end
    status_watchers[root] = nil
  end
end

local function add_comment(bufnr, first_line, last_line, body)
  if #body > 16000 then
    notify("Review comments must be 16,000 bytes or fewer", vim.log.levels.ERROR)
    return
  end

  local target, err = resolve_target(bufnr)
  if not target then
    notify(err, vim.log.levels.ERROR)
    return
  end

  first_line, last_line = math.min(first_line, last_line), math.max(first_line, last_line)
  local draft_dir, manifest = ensure_draft(target.root)
  if not draft_dir then
    notify(manifest, vim.log.levels.ERROR)
    return
  end

  local comments_path = draft_dir .. "/" .. vim.fn.sha256(target.file) .. ".json"
  local document, read_err = read_json(comments_path)
  if read_err then
    notify(read_err, vim.log.levels.ERROR)
    return
  end
  if not document then
    document = { schemaVersion = SCHEMA_VERSION, sourceFile = target.file, comments = {} }
  elseif
    document.schemaVersion ~= SCHEMA_VERSION
    or document.sourceFile ~= target.file
    or type(document.comments) ~= "table"
  then
    notify("The existing review file does not match " .. target.file, vim.log.levels.ERROR)
    return
  end

  document.comments[#document.comments + 1] = {
    id = new_id(manifest.batchId .. target.file .. body),
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    startLine = first_line,
    endLine = last_line,
    side = target.side,
    body = body,
    excerpt = selected_excerpt(bufnr, first_line, last_line),
  }

  local ok, write_err = write_json_atomic(comments_path, document)
  if not ok then
    notify(write_err, vim.log.levels.ERROR)
    return
  end
  refresh_buffer(bufnr, target)
  if sync_status_watchers then
    sync_status_watchers(target.root)
  end

  local range = first_line == last_line and tostring(first_line) or (first_line .. "-" .. last_line)
  notify(string.format("Drafted comment for %s:%s (%s side)", target.file, range, target.side))
end

local function submit_batch(bufnr, root)
  if not root then
    local target, err = resolve_target(bufnr)
    if not target then
      notify(err, vim.log.levels.ERROR)
      return
    end
    root = target.root
  end

  local inbox_dir, draft_dir, ready_dir = draft_paths(root)
  local inbox_stat = vim.uv.fs_lstat(inbox_dir)
  if not inbox_stat then
    notify("There are no draft review comments to submit")
    return
  end
  if inbox_stat.type ~= "directory" then
    notify("Expected a real directory at " .. inbox_dir, vim.log.levels.ERROR)
    return
  end
  local draft_stat = vim.uv.fs_lstat(draft_dir)
  if not draft_stat then
    notify("There are no draft review comments to submit")
    return
  end
  if draft_stat.type ~= "directory" then
    notify("Expected a real directory at " .. draft_dir, vim.log.levels.ERROR)
    return
  end

  local manifest_path = draft_dir .. "/_batch.json"
  local manifest, read_err = read_json(manifest_path)
  if read_err then
    notify(read_err, vim.log.levels.ERROR)
    return
  end
  if not manifest then
    notify("There are no draft review comments to submit")
    return
  end
  if
    manifest.schemaVersion ~= SCHEMA_VERSION
    or manifest.worktreeRoot ~= root
    or type(manifest.batchId) ~= "string"
    or #manifest.batchId ~= 32
  then
    notify("The current review draft belongs to a different worktree", vim.log.levels.ERROR)
    return
  end

  local files = {}
  for _, name in ipairs(vim.fn.readdir(draft_dir)) do
    if #name == 69 and name:match("^[0-9a-f]+%.json$") then
      files[#files + 1] = draft_dir .. "/" .. name
    end
  end
  local file_count = #files
  if file_count == 0 then
    notify("There are no draft review comments to submit")
    return
  end

  if not manifest.batchId:match("^[a-f0-9]+$") then
    notify("The current review draft has an invalid batch ID", vim.log.levels.ERROR)
    return
  end
  local ready_ok, ready_err = ensure_directory(ready_dir)
  if not ready_ok then
    notify(ready_err, vim.log.levels.ERROR)
    return
  end

  local ready_path = ready_dir .. "/" .. manifest.batchId
  if vim.uv.fs_lstat(ready_path) then
    notify("A review batch with this ID already exists", vim.log.levels.ERROR)
    return
  end
  if vim.fn.rename(draft_dir, ready_path) ~= 0 then
    notify("Could not atomically publish the review batch", vim.log.levels.ERROR)
    return
  end
  refresh_buffers(root)

  notify(string.format("Submitted a review batch covering %d source file(s)", file_count))
end

function M.comment(first_line, last_line, body)
  local bufnr = vim.api.nvim_get_current_buf()
  first_line = first_line or vim.api.nvim_win_get_cursor(0)[1]
  last_line = last_line or first_line
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if
    type(first_line) ~= "number"
    or first_line % 1 ~= 0
    or first_line < 1
    or first_line > line_count
    or type(last_line) ~= "number"
    or last_line % 1 ~= 0
    or last_line < 1
    or last_line > line_count
  then
    notify("Review comments must be anchored to valid 1-based buffer lines", vim.log.levels.ERROR)
    return
  end
  first_line, last_line = math.min(first_line, last_line), math.max(first_line, last_line)

  if body and vim.trim(body) ~= "" then
    add_comment(bufnr, first_line, last_line, vim.trim(body))
    return
  end

  local target, err = resolve_target(bufnr)
  if not target then
    notify(err, vim.log.levels.ERROR)
    return
  end

  local range = first_line == last_line and tostring(first_line) or (first_line .. "-" .. last_line)
  vim.ui.input({
    prompt = string.format("Review comment for %s:%s: ", target.file, range),
  }, function(input)
    if input and vim.trim(input) ~= "" then
      add_comment(bufnr, first_line, last_line, vim.trim(input))
    end
  end)
end

function M.submit()
  submit_batch(vim.api.nvim_get_current_buf())
end

close_popup = function()
  if popup.win and vim.api.nvim_win_is_valid(popup.win) then
    vim.api.nvim_win_close(popup.win, true)
  end
  popup.buf, popup.win, popup.root, popup.items = nil, nil, nil, nil
end

local function status_glyph(status)
  if status == "draft" then
    return "●", "ReviewInboxStatusDraft"
  end
  if status == "sent-to-agent" then
    return "→", "ReviewInboxStatusSent"
  end
  return "…", "ReviewInboxStatusQueued"
end

local function comment_range(comment)
  if comment.startLine == 0 then
    return "file"
  end
  if comment.startLine == comment.endLine then
    return tostring(comment.startLine)
  end
  return comment.startLine .. "-" .. comment.endLine
end

local function wrap_text(text, width)
  local out = {}
  for _, paragraph in ipairs(vim.split(text, "\n", { plain = true })) do
    local current = ""
    for word in paragraph:gmatch("%S+") do
      local candidate = current == "" and word or (current .. " " .. word)
      if vim.api.nvim_strwidth(candidate) <= width then
        current = candidate
      else
        if current ~= "" then
          out[#out + 1] = current
          current = ""
        end
        while vim.api.nvim_strwidth(word) > width do
          local chunk = word:sub(1, width)
          out[#out + 1] = chunk
          word = word:sub(#chunk + 1)
        end
        current = word
      end
    end
    out[#out + 1] = current
  end
  if #out == 0 then
    out[1] = ""
  end
  return out
end

local BODY_INDENT = "      "
local EXCERPT_INDENT = "      │ "

-- Builds a grouped dashboard: one section per source file, one block per comment
-- (status header, wrapped body, and — when expanded — the commented excerpt).
local function build_dashboard(comments, width, expanded)
  local lines, highlights, row_items, focus_rows = {}, {}, {}, {}
  local content_width = math.max(20, width - 1)

  local function add(text, hl, item)
    lines[#lines + 1] = text
    if hl then
      highlights[#highlights + 1] = { #lines - 1, hl }
    end
    if item then
      row_items[#lines] = item
    end
    return #lines
  end

  local current_file
  for _, item in ipairs(comments) do
    if item.sourceFile ~= current_file then
      if current_file then
        add("")
      end
      current_file = item.sourceFile
      local count = 0
      for _, other in ipairs(comments) do
        if other.sourceFile == current_file then
          count = count + 1
        end
      end
      add(
        string.format("%s  ·  %d comment%s", current_file, count, count == 1 and "" or "s"),
        "ReviewInboxFile"
      )
    end

    local glyph, glyph_hl = status_glyph(item.status)
    local status_text = item.status == "sent-to-agent" and "sent" or item.status
    local header = add(
      string.format("  %s %s  %s  %s", glyph, comment_range(item.comment), item.comment.side, status_text),
      glyph_hl,
      item
    )
    focus_rows[item.sourceFile .. "\0" .. item.comment.id] = header

    for _, line in ipairs(wrap_text(item.comment.body, content_width - #BODY_INDENT)) do
      add(BODY_INDENT .. line, nil, item)
    end

    if expanded and type(item.comment.excerpt) == "string" and vim.trim(item.comment.excerpt) ~= "" then
      local excerpt = vim.split(item.comment.excerpt, "\n", { plain = true })
      for index, line in ipairs(excerpt) do
        if index > 6 then
          break
        end
        add(EXCERPT_INDENT .. line, "ReviewInboxExcerpt", item)
      end
    end

    add("")
  end

  if lines[#lines] == "" then
    lines[#lines] = nil
  end

  return lines, highlights, row_items, focus_rows
end

-- Removes a single draft comment from its batch, dropping the batch once it is empty.
local function delete_draft_comment(root, item)
  if item.status ~= "draft" then
    notify("Only draft comments can be deleted", vim.log.levels.WARN)
    return false
  end

  local path = item.batchDir .. "/" .. vim.fn.sha256(item.sourceFile) .. ".json"
  local document, err = read_json(path)
  if err then
    notify(err, vim.log.levels.ERROR)
    return false
  end
  if not document or document.sourceFile ~= item.sourceFile or type(document.comments) ~= "table" then
    notify("Could not read the draft for " .. item.sourceFile, vim.log.levels.ERROR)
    return false
  end

  local kept, removed = {}, false
  for _, comment in ipairs(document.comments) do
    if comment.id == item.comment.id then
      removed = true
    else
      kept[#kept + 1] = comment
    end
  end
  if not removed then
    notify("That comment is no longer in the draft", vim.log.levels.WARN)
    return false
  end

  if #kept > 0 then
    document.comments = kept
    local ok, write_err = write_json_atomic(path, document)
    if not ok then
      notify(write_err, vim.log.levels.ERROR)
      return false
    end
  else
    vim.fn.delete(path)
    local remaining = false
    for _, name in ipairs(vim.fn.readdir(item.batchDir)) do
      if #name == 69 and name:match("^[0-9a-f]+%.json$") then
        remaining = true
        break
      end
    end
    if not remaining then
      vim.fn.delete(item.batchDir .. "/_batch.json")
      vim.fn.delete(item.batchDir, "d")
    end
  end

  refresh_buffers(root)
  return true
end

function M.show(root, focus, expanded)
  refresh_buffers(root)
  local comments, warnings = read_active_comments(root)
  if not comments then
    notify(table.concat(warnings or { "Could not read review inbox" }, "\n"), vim.log.levels.ERROR)
    return
  end
  if warnings and #warnings > 0 then
    notify(warnings[1], vim.log.levels.WARN)
  end

  close_popup()

  if #comments == 0 then
    notify("No active review comments in this worktree")
    return
  end

  local width = expanded
      and math.max(40, math.min(160, vim.o.columns - 6))
    or math.max(36, math.min(88, vim.o.columns - 4))
  local lines, highlights, row_items, focus_rows = build_dashboard(comments, width, expanded)

  local max_height = math.max(3, vim.o.lines - 6)
  local height = math.min(#lines, expanded and max_height or math.min(20, max_height))
  local row, col
  if expanded then
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
    col = math.max(0, math.floor((vim.o.columns - width) / 2))
  else
    row = math.min(2, math.max(0, vim.o.lines - height - 2))
    col = math.max(0, vim.o.columns - width - 2)
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "review-inbox"

  for _, entry in ipairs(highlights) do
    vim.api.nvim_buf_add_highlight(buf, DASHBOARD_NAMESPACE, entry[2], entry[1], 0, -1)
  end

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = "rounded",
    title = string.format(" Review inbox · %d active%s ", #comments, expanded and " · expanded" or ""),
    title_pos = "center",
    footer = expanded
        and " Enter: open · E: collapse · d: delete · S: submit · q: close "
      or " Enter: open · E: expand · d: delete · q: close ",
    footer_pos = "center",
  })
  popup.buf, popup.win, popup.root, popup.items = buf, win, root, comments
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = true
  vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:FloatBorder,CursorLine:Visual"

  local function current_item()
    return row_items[vim.api.nvim_win_get_cursor(win)[1]]
  end

  local function current_focus()
    local item = current_item()
    if not item then
      return nil
    end
    return { sourceFile = item.sourceFile, commentId = item.comment.id }
  end

  local focus_row = 1
  if focus then
    focus_row = focus_rows[focus.sourceFile .. "\0" .. focus.commentId] or 1
  end
  vim.api.nvim_win_set_cursor(win, { math.min(focus_row, #lines), 0 })

  local function jump_to_comment()
    local item = current_item()
    if not item then
      return
    end
    close_popup()
    local source_path = root .. "/" .. item.sourceFile
    local source_buf = vim.fn.bufnr(source_path)
    if source_buf > 0 then
      vim.api.nvim_set_current_buf(source_buf)
    else
      vim.cmd("hide edit " .. vim.fn.fnameescape(source_path))
    end
    local bufnr = vim.api.nvim_get_current_buf()
    local line = math.max(1, math.min(item.comment.startLine, vim.api.nvim_buf_line_count(bufnr)))
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    vim.cmd("normal! zv")
    vim.cmd("normal! zz")
  end

  local function delete_current()
    local item = current_item()
    if not item then
      return
    end
    if item.status ~= "draft" then
      notify("Only draft comments can be deleted", vim.log.levels.WARN)
      return
    end
    local prompt = string.format("Delete comment on %s:%s?", item.sourceFile, comment_range(item.comment))
    if vim.fn.confirm(prompt, "&Yes\n&No", 2) ~= 1 then
      return
    end
    if delete_draft_comment(root, item) then
      M.show(root, nil, expanded)
    end
  end

  local function submit_current_batch()
    close_popup()
    submit_batch(nil, root)
  end

  local function toggle_expanded()
    M.show(root, current_focus(), not expanded)
  end

  vim.keymap.set("n", "q", close_popup, { buffer = buf, desc = "Close review inbox" })
  vim.keymap.set("n", "<Esc>", close_popup, { buffer = buf, desc = "Close review inbox" })
  vim.keymap.set("n", "<C-c>", close_popup, { buffer = buf, desc = "Close review inbox" })
  vim.keymap.set("n", "<CR>", jump_to_comment, { buffer = buf, desc = "Open review comment source" })
  vim.keymap.set("n", "d", delete_current, { buffer = buf, desc = "Delete draft review comment" })
  vim.keymap.set("n", "S", submit_current_batch, { buffer = buf, desc = "Submit review batch" })
  vim.keymap.set("n", "E", toggle_expanded, { buffer = buf, desc = "Toggle expanded review inbox" })
end

function M.toggle()
  if popup.win and vim.api.nvim_win_is_valid(popup.win) then
    close_popup()
    return
  end

  local target, err = resolve_target(vim.api.nvim_get_current_buf())
  if not target then
    notify(err, vim.log.levels.ERROR)
    return
  end
  M.show(target.root)
end

function M.setup()
  vim.api.nvim_set_hl(0, "ReviewInboxFile", { link = "Directory", default = true })
  vim.api.nvim_set_hl(0, "ReviewInboxExcerpt", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "ReviewInboxStatusDraft", { link = "DiagnosticWarn", default = true })
  vim.api.nvim_set_hl(0, "ReviewInboxStatusQueued", { link = "DiagnosticInfo", default = true })
  vim.api.nvim_set_hl(0, "ReviewInboxStatusSent", { link = "DiagnosticOk", default = true })

  vim.api.nvim_create_user_command("ReviewInbox", M.toggle, {
    force = true,
    desc = "Show active review comments for the current worktree",
  })
  vim.api.nvim_create_user_command("ReviewComment", function(opts)
    local first_line = opts.range > 0 and opts.line1 or nil
    local last_line = opts.range > 0 and opts.line2 or first_line
    M.comment(first_line, last_line, opts.args)
  end, {
    nargs = "?",
    range = true,
    force = true,
    desc = "Add a comment to the current review draft",
  })
  vim.api.nvim_create_user_command("ReviewSubmit", M.submit, {
    force = true,
    desc = "Atomically submit the current review batch to the agent",
  })

  vim.keymap.set("n", "<leader>rc", "<cmd>ReviewComment<cr>", { desc = "Draft review comment" })
  vim.keymap.set("x", "<leader>rc", function()
    local first = vim.api.nvim_buf_get_mark(0, "<")[1]
    local last = vim.api.nvim_buf_get_mark(0, ">")[1]
    M.comment(first, last)
  end, { desc = "Draft review comment for selection" })
  vim.keymap.set("n", "<leader>rs", "<cmd>ReviewSubmit<cr>", { desc = "Submit review batch" })
  vim.keymap.set("n", "<leader>rv", "<cmd>ReviewInbox<cr>", { desc = "Review inbox" })
  vim.keymap.set("n", "<leader>rV", function()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
      M.show(popup.root, nil, true)
      return
    end
    local target, err = resolve_target(vim.api.nvim_get_current_buf())
    if not target then
      notify(err, vim.log.levels.ERROR)
      return
    end
    M.show(target.root, nil, true)
  end, { desc = "Review inbox (expanded)" })

  close_all_status_watchers()
  local group = vim.api.nvim_create_augroup("ReviewInboxDraftSigns", { clear = true })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(args)
      local target = resolve_target(args.buf)
      refresh_buffer(args.buf, target)
      if target and sync_status_watchers then
        sync_status_watchers(target.root)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      gutter_targets[args.buf] = nil
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = close_all_status_watchers,
  })
  vim.schedule(function()
    refresh_buffers_for_startup()
  end)
end

return M
