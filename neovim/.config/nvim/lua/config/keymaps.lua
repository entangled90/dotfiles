local map = vim.keymap.set

local function get_visual_selection()
  local start_pos = vim.fn.getpos("'<")
  local end_pos = vim.fn.getpos("'>")
  local lines = vim.api.nvim_buf_get_text(
    0,
    start_pos[2] - 1,
    start_pos[3] - 1,
    end_pos[2] - 1,
    end_pos[3],
    {}
  )

  return vim.trim(table.concat(lines, "\n"))
end

local function parse_unix_timestamp(value)
  local text = vim.trim(value or "")
  local raw = text:match("[-+]?%d+")

  if not raw then return nil, "No unix timestamp found" end

  local timestamp = tonumber(raw)
  if not timestamp then return nil, string.format("Invalid unix timestamp: %s", text) end

  local digits = raw:gsub("^[-+]", "")
  local scale = #digits > 10 and 1000 or 1

  return timestamp / scale, raw, scale == 1000
end

local function echo_unix_datetime(value)
  local seconds, raw, is_millis_or_err = parse_unix_timestamp(value)
  if not seconds then
    vim.api.nvim_echo({ { is_millis_or_err, "ErrorMsg" } }, false, {})
    return
  end

  local local_dt = os.date("%Y-%m-%d %H:%M:%S %Z", seconds)
  local utc_dt = os.date("!%Y-%m-%d %H:%M:%S UTC", seconds)
  local unit = is_millis_or_err and "ms" or "s"

  vim.api.nvim_echo({ { string.format("%s (%s) -> %s | %s", raw, unit, local_dt, utc_dt) } }, false, {})
end

vim.api.nvim_create_user_command("UnixDateTime", function(opts)
  local value = opts.args ~= "" and opts.args or vim.fn.getreg("0")
  if value == "" then value = vim.fn.getreg('"') end
  echo_unix_datetime(value)
end, {
  nargs = "?",
  desc = "Convert a unix timestamp to a datetime",
})

-- personal
map("i", "jj", "<Esc>")
map("n", ";;", "$a;<Esc>")

-- better up/down (respects wrapped lines)
map({ "n", "x" }, "j", "v:count == 0 ? 'gj' : 'j'", { expr = true, desc = "Down" })
map({ "n", "x" }, "k", "v:count == 0 ? 'gk' : 'k'", { expr = true, desc = "Up" })
map({ "n", "x" }, "<Down>", "v:count == 0 ? 'gj' : 'j'", { expr = true, desc = "Down" })
map({ "n", "x" }, "<Up>", "v:count == 0 ? 'gk' : 'k'", { expr = true, desc = "Up" })

-- windows
map("n", "<C-h>", "<C-w>h", { desc = "Go to Left Window", remap = true })
map("n", "<C-j>", "<C-w>j", { desc = "Go to Lower Window", remap = true })
map("n", "<C-k>", "<C-w>k", { desc = "Go to Upper Window", remap = true })
map("n", "<C-l>", "<C-w>l", { desc = "Go to Right Window", remap = true })
map("n", "<C-Up>", "<cmd>resize +2<cr>", { desc = "Increase Window Height" })
map("n", "<C-Down>", "<cmd>resize -2<cr>", { desc = "Decrease Window Height" })
map("n", "<C-Left>", "<cmd>vertical resize -2<cr>", { desc = "Decrease Window Width" })
map("n", "<C-Right>", "<cmd>vertical resize +2<cr>", { desc = "Increase Window Width" })
map("n", "<leader>-", "<C-W>s", { desc = "Split Window Below", remap = true })
map("n", "<leader>|", "<C-W>v", { desc = "Split Window Right", remap = true })
map("n", "<leader>wd", "<C-W>c", { desc = "Delete Window", remap = true })

-- move lines
map("n", "<A-j>", "<cmd>execute 'move .+' . v:count1<cr>==", { desc = "Move Down" })
map("n", "<A-k>", "<cmd>execute 'move .-' . (v:count1 + 1)<cr>==", { desc = "Move Up" })
map("i", "<A-j>", "<esc><cmd>m .+1<cr>==gi", { desc = "Move Down" })
map("i", "<A-k>", "<esc><cmd>m .-2<cr>==gi", { desc = "Move Up" })
map("v", "<A-j>", ":<C-u>execute \"'<,'>move '>+\" . v:count1<cr>gv=gv", { desc = "Move Down" })
map("v", "<A-k>", ":<C-u>execute \"'<,'>move '<-\" . (v:count1 + 1)<cr>gv=gv", { desc = "Move Up" })

-- buffers
map("n", "<S-h>", "<cmd>bprevious<cr>", { desc = "Prev Buffer" })
map("n", "<S-l>", "<cmd>bnext<cr>", { desc = "Next Buffer" })
map("n", "[b", "<cmd>bprevious<cr>", { desc = "Prev Buffer" })
map("n", "]b", "<cmd>bnext<cr>", { desc = "Next Buffer" })
map("n", "<leader>bb", "<cmd>e #<cr>", { desc = "Switch to Other Buffer" })
map("n", "<leader>`", "<cmd>e #<cr>", { desc = "Switch to Other Buffer" })
map("n", "<leader>bD", "<cmd>bd<cr>", { desc = "Delete Buffer and Window" })

-- search
map({ "i", "n", "s" }, "<esc>", "<cmd>noh<cr><esc>", { desc = "Escape and Clear hlsearch" })
map("n", "<leader>ur", "<cmd>nohlsearch<bar>diffupdate<bar>normal! <C-L><cr>", { desc = "Redraw / Clear hlsearch / Diff Update" })
map("n", "n", "'Nn'[v:searchforward].'zv'", { expr = true, desc = "Next Search Result" })
map({ "x", "o" }, "n", "'Nn'[v:searchforward]", { expr = true, desc = "Next Search Result" })
map("n", "N", "'nN'[v:searchforward].'zv'", { expr = true, desc = "Prev Search Result" })
map({ "x", "o" }, "N", "'nN'[v:searchforward]", { expr = true, desc = "Prev Search Result" })

-- undo break-points
map("i", ",", ",<c-g>u")
map("i", ".", ".<c-g>u")
map("i", ";", ";<c-g>u")

-- save / quit
map({ "i", "x", "n", "s" }, "<C-s>", "<cmd>w<cr><esc>", { desc = "Save File" })
map("n", "<leader>qq", "<cmd>qa<cr>", { desc = "Quit All" })

-- better indenting
map("x", "<", "<gv")
map("x", ">", ">gv")

-- files
map("n", "<leader>fn", "<cmd>enew<cr>", { desc = "New File" })

-- utilities
map("n", "<leader>ut", "<cmd>UnixDateTime<cr>", { desc = "Yank Timestamp -> Datetime" })
map("x", "<leader>ut", function()
  echo_unix_datetime(get_visual_selection())
end, { desc = "Selection Timestamp -> Datetime" })
local function spotless_apply()
  local file = vim.api.nvim_buf_get_name(0)
  local dir = vim.fs.dirname(file)
  local git_root = vim.fs.root(file, ".git")

  if not git_root then
    vim.notify("Not in a git repo", vim.log.levels.WARN)
    return
  end

  -- walk up for nearest pom.xml, bounded by git root's parent
  local pom = vim.fs.find("pom.xml", {
    upward = true,
    path = dir,
    stop = vim.fs.dirname(git_root),
  })[1]

  if not pom then
    vim.notify("No pom.xml found up to git root", vim.log.levels.WARN)
    return
  end

  local module = vim.fs.dirname(pom)
  -- module path relative to git root (for -pl)
  local rel = module:sub(#git_root + 2)
  local pl = rel == "" and "." or rel

  vim.cmd("write")
  vim.notify("Running spotless on " .. pl .. "…", vim.log.levels.INFO)

  vim.system(
    { "mvn", "spotless:apply", "-pl", pl },
    { cwd = git_root },
    vim.schedule_wrap(function(res)
      if res.code == 0 then
        vim.cmd("checktime")
        vim.notify("Spotless applied", vim.log.levels.INFO)
      else
        vim.notify("Spotless failed:\n" .. (res.stderr or res.stdout or ""), vim.log.levels.ERROR)
      end
    end)
  )
end

map("n", "<leader>cf", function()
  if vim.bo.filetype == "java" then
    spotless_apply()
  else
    require("conform").format({ async = true, lsp_fallback = true })
  end
end, { desc = "Format Buffer" })

-- lazy
map("n", "<leader>l", "<cmd>Lazy<cr>", { desc = "Lazy" })

-- diagnostics
local function diag_goto(next, severity)
  return function()
    vim.diagnostic.jump({
      count = (next and 1 or -1) * vim.v.count1,
      severity = severity and vim.diagnostic.severity[severity] or nil,
      float = true,
    })
  end
end
map("n", "<leader>cd", vim.diagnostic.open_float, { desc = "Line Diagnostics" })
map("n", "gl", vim.diagnostic.open_float, { desc = "Show Diagnostic" })
map("n", "]d", diag_goto(true), { desc = "Next Diagnostic" })
map("n", "[d", diag_goto(false), { desc = "Prev Diagnostic" })
map("n", "]e", diag_goto(true, "ERROR"), { desc = "Next Error" })
map("n", "[e", diag_goto(false, "ERROR"), { desc = "Prev Error" })
map("n", "]w", diag_goto(true, "WARN"), { desc = "Next Warning" })
map("n", "[w", diag_goto(false, "WARN"), { desc = "Prev Warning" })

-- quickfix / location list
map("n", "[q", vim.cmd.cprev, { desc = "Previous Quickfix" })
map("n", "]q", vim.cmd.cnext, { desc = "Next Quickfix" })
map("n", "<leader>xq", function()
  if vim.fn.getqflist({ winid = 0 }).winid ~= 0 then vim.cmd.cclose() else vim.cmd.copen() end
end, { desc = "Quickfix List" })
map("n", "<leader>xl", function()
  if vim.fn.getloclist(0, { winid = 0 }).winid ~= 0 then vim.cmd.lclose() else vim.cmd.lopen() end
end, { desc = "Location List" })

-- tabs
map("n", "<leader><tab>l", "<cmd>tablast<cr>", { desc = "Last Tab" })
map("n", "<leader><tab>o", "<cmd>tabonly<cr>", { desc = "Close Other Tabs" })
map("n", "<leader><tab>f", "<cmd>tabfirst<cr>", { desc = "First Tab" })
map("n", "<leader><tab><tab>", "<cmd>tabnew<cr>", { desc = "New Tab" })
map("n", "<leader><tab>]", "<cmd>tabnext<cr>", { desc = "Next Tab" })
map("n", "<leader><tab>d", "<cmd>tabclose<cr>", { desc = "Close Tab" })
map("n", "<leader><tab>[", "<cmd>tabprevious<cr>", { desc = "Previous Tab" })

-- terminal
map("t", "<Esc><Esc>", "<C-\\><C-n>", { desc = "Enter Normal Mode" })

-- git (diffview)
local function toggle_diffview()
  local view = require("diffview.lib").get_current_view()
  if view then
    vim.cmd("DiffviewClose")
  else
    vim.cmd("DiffviewOpen")
  end
end

local function show_modified_files()
  local handle = io.popen("git diff --name-only 2>/dev/null")
  if not handle then return end
  -- "*a" reads the entire output at once (all remaining content)
  local result = handle:read("*a")
  handle:close()

  local files = {}
  -- [^\n]+ matches one or more characters that are NOT newlines (i.e., each line)
  for file in result:gmatch("[^\n]+") do
    if file ~= "" then table.insert(files, file) end
  end

  if #files == 0 then
    vim.notify("No modified files", vim.log.levels.INFO)
    return
  end

  vim.ui.select(files, {
    prompt = "Modified Files:",
    format_item = function(item) return item end,
  }, function(choice)
    if choice then vim.cmd("edit " .. choice) end
  end)
end

map("n", "<leader>gD", toggle_diffview, { desc = "Toggle Diff View" })
map("n", "<leader>gd", "<cmd>DiffviewOpen<cr>", { desc = "Diff View" })
map("n", "<leader>gh", "<cmd>DiffviewFileHistory<cr>", { desc = "File History" })
map("n", "<leader>gf", "<cmd>DiffviewFocusFiles<cr>", { desc = "Focus Files" })
map("n", "<leader>gt", "<cmd>DiffviewToggleFiles<cr>", { desc = "Toggle Files" })
map("n", "<leader>gm", show_modified_files, { desc = "Modified Files" })

vim.api.nvim_create_autocmd("FileType", {
  pattern = "markdown",
  callback = function(args)
    vim.keymap.set("n", "<leader>t", function()
      local row = vim.api.nvim_win_get_cursor(0)[1]
      local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]

      local updated = line:gsub("%[([ xX])%]", function(state)
        return state == " " and "[x]" or "[ ]"
      end, 1)

      vim.api.nvim_buf_set_lines(0, row - 1, row, false, { updated })
    end, {
      buffer = args.buf,
      desc = "Toggle Markdown checkbox",
    })
  end,
})
