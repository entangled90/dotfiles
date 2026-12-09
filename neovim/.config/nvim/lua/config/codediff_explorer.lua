-- Deterministic path collapsing for codediff.nvim's explorer tree.
--
-- The plugin flattens single-child directory chains (`zeebe/broker/src/`) while
-- it walks the raw directory table: it does `subtree[merged] = child` and
-- `subtree[key] = nil` inside a `pairs()` loop. Mutating a table during
-- traversal is undefined in Lua, so LuaJIT can skip keys or stop early and the
-- chain stays unfolded — the explorer then renders one row per level.
--
-- Rather than reimplement the tree builder, re-flatten the built nodes: merge a
-- directory node with its only child while that child is a directory, then
-- recompute `indent_state` (the plugin derives the row indent from it, so a
-- dropped level has to disappear there too).

local M = {}

local function is_dir(node)
  return node.data ~= nil and node.data.type == "directory"
end

local function merge_chains(node)
  for _, child in ipairs(node._children) do
    merge_chains(child)
  end

  -- Same rule as the plugin: only while the directory has no file children, so
  -- a folder that holds both files and one subfolder keeps its own row.
  while #node._children == 1 and is_dir(node._children[1]) do
    local child = node._children[1]
    node.text = node.text .. "/" .. child.text
    node.data.name = (node.data.name or "") .. "/" .. (child.data.name or "")
    node.data.dir_path = child.data.dir_path
    node.data.files = child.data.files
    node.data.file_count = child.data.file_count
    node.data.stats = child.data.stats
    node._children = child._children
    for _, grandchild in ipairs(node._children) do
      grandchild._parent_id = node._id
    end
  end
end

-- `indent_state` is one "is last child" flag per ancestor level, including the
-- node itself; the plugin builds it while creating nodes, so it is one entry too
-- long for every descendant of a merged level.
local function rebuild_indent(nodes, parent_state)
  for index, node in ipairs(nodes) do
    local state = vim.deepcopy(parent_state)
    state[#state + 1] = index == #nodes
    node.data.indent_state = state
    rebuild_indent(node._children, state)
  end
end

function M.patch()
  local nodes = require("codediff.ui.explorer.nodes")
  if nodes.__collapse_patch then return end
  nodes.__collapse_patch = true

  local create_tree_file_nodes = nodes.create_tree_file_nodes
  nodes.create_tree_file_nodes = function(...)
    local built = create_tree_file_nodes(...)
    for _, node in ipairs(built) do
      merge_chains(node)
    end
    rebuild_indent(built, {})
    return built
  end
end

return M
