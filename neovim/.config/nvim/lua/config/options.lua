vim.g.mapleader = " "
vim.g.maplocalleader = "\\"

local o = vim.opt

o.number = true
o.relativenumber = true
o.cursorline = true
o.signcolumn = "yes"
o.termguicolors = true

o.expandtab = true
o.shiftwidth = 2
o.tabstop = 2
o.smartindent = true

o.ignorecase = true
o.smartcase = true

o.splitbelow = true
o.splitright = true

o.updatetime = 250
o.timeoutlen = 300

o.scrolloff = 8
o.wrap = false

-- Folding defaults; Tree-sitter supplies the fold levels per buffer.
o.foldenable = true
o.foldlevel = 99
o.foldlevelstart = 99
o.foldcolumn = "1"

o.undofile = true
o.clipboard = "unnamedplus"

-- colorscheme set in plugins/tokyonight.lua

o.scrollbind = true
