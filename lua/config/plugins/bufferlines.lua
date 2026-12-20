-- ====================================================================
-- Bufferlines Configuration
-- ====================================================================

require('bufferlines').setup({
  highlights = function(defaults)
    local highlights = defaults.highlights
    local palette = require('apollo.palette')
    local diagnostic = require('config.diagnostic_colors')
    local background = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).bg or 'NONE'
    local function blend(top, bottom, alpha)
      local channels = {}
      for i = 2, 6, 2 do
        local a, b = tonumber(top:sub(i, i + 1), 16), tonumber(bottom:sub(i, i + 1), 16)
        channels[#channels + 1] = math.floor(b + (a - b) * alpha + 0.5)
      end
      return ('#%02x%02x%02x'):format(unpack(channels))
    end
    -- Tab state backgrounds: tabs shown in another split get an info tint.
    -- Hidden tabs sit halfway between the editor background and Apollo selection: dark, but still a tab.
    local hidden, visible = blend(palette.selection, palette.background, 0.5), blend(palette.info, palette.background, 0.3)
    local editor_parts = { fill = true, tab = true, tab_separator = true, tab_close = true, trunc_marker = true, offset_separator = true }
    for name, group in pairs(highlights) do
      if name:match('_selected$') then
        -- Apollo accent block: the whole active tab is dark text on the accent; only the pick letter keeps its color.
        group.bg = palette.accent
        if name ~= 'pick_selected' then group.fg = palette.background end
      elseif editor_parts[name] then
        group.bg = background
      elseif group.bg ~= nil then
        group.bg = name:match('_visible$') and visible or hidden
      end
    end
    highlights.buffer_selected = { fg = palette.background, bg = palette.accent, bold = true, italic = false }
    highlights.background = { fg = palette.foregroundSecondary, bg = hidden }
    highlights.buffer = { fg = palette.foregroundSecondary, bg = hidden }
    highlights.buffer_visible = { fg = palette.foregroundBright, bg = visible, underline = true, sp = palette.info }
    highlights.modified = { fg = palette.success, bg = hidden }
    highlights.modified_visible = { fg = palette.success, bg = visible, underline = true, sp = palette.info }
    -- Diagnostics never recolor the name; they show as a dot in the diagnostic color on every tab state.
    for _, level in ipairs({ 'error', 'warning', 'info', 'hint' }) do
      highlights[level] = vim.deepcopy(highlights.buffer)
      highlights[level .. '_visible'] = vim.deepcopy(highlights.buffer_visible)
    end
    -- The error dot is a lighter red than the diagnostic error color so it keeps 3:1 contrast on split tabs.
    for level, color in pairs({ error = '#ff5147', warning = diagnostic.warning }) do
      highlights[level .. '_diagnostic'] = { fg = color, bg = hidden }
      highlights[level .. '_diagnostic_visible'] = { fg = color, bg = visible, underline = true, sp = palette.info }
      -- Orange would vanish on the yellow accent, so the active tab's dot keeps its color on a hidden-tab cell.
      highlights[level .. '_diagnostic_selected'] = { fg = color, bg = hidden }
    end
    highlights.separator = { fg = background, bg = hidden }
    highlights.separator_visible = { fg = background, bg = visible }
    highlights.separator_selected = { fg = background, bg = palette.accent }
    return highlights
  end,
  options = {
    mode = 'buffers',
    multiline = { enabled = true, max_rows = 3 },
    name_formatter = function(buf)
      if buf.bufnr and vim.bo[buf.bufnr].buftype == 'terminal' then return 'Terminal' end
      local basename = vim.fn.fnamemodify(buf.path, ':t')
      return basename ~= '' and basename or buf.name
    end,
    show_buffer_icons = true,
    show_buffer_close_icons = false,
    close_command = require('config.keymaps').close_buffer,
    show_tab_indicators = false,
    show_close_icon = false,
    separator_style = 'slope',
    indicator = {
      style = 'icon',
      icon = ' ',
    },
    -- Tabs fit their content: no padding beyond the fixed parts; names longer than 16 end in an ellipsis.
    max_name_length = 16,
    tab_size = 0,
    enforce_regular_tabs = false,
    -- Keep plain names: without regular tabs the plugin would prefix duplicates with their path (terminals get job paths).
    show_duplicate_prefix = false,
    truncate_names = true,
    diagnostics = 'nvim_lsp',
    diagnostics_indicator = function(_, _, counts)
      if (counts.error or 0) > 0 or (counts.warning or 0) > 0 then return '●' end
      return ''
    end,
    color_modified_name = true,
    always_show_bufferline = true,
  },
})

local saved_cursor
local hidden_cursor = 'n-v:block-blinkon0-BufferlineHiddenCursor'
local group = vim.api.nvim_create_augroup('BufferlineHeaderCursor', { clear = true })

local function restore_cursor()
  if not saved_cursor then return end
  local applied = saved_cursor == '' and hidden_cursor or saved_cursor .. ',' .. hidden_cursor
  if vim.o.guicursor == applied then vim.o.guicursor = saved_cursor end
  saved_cursor = nil
end

local function update_cursor()
  local runtime = require('bufferlines.multiline.runtime')
  if runtime.owns(vim.api.nvim_get_current_win()) then
    local background = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).bg or '#000000'
    vim.api.nvim_set_hl(0, 'BufferlineHiddenCursor', { fg = background, bg = background, blend = 100 })
    if not saved_cursor then
      saved_cursor = vim.o.guicursor
      vim.o.guicursor = saved_cursor == '' and hidden_cursor or saved_cursor .. ',' .. hidden_cursor
    end
  else
    restore_cursor()
  end
end

vim.api.nvim_create_autocmd({ 'WinEnter', 'BufEnter', 'ColorScheme' }, {
  group = group,
  callback = update_cursor,
})
vim.api.nvim_create_autocmd({ 'WinLeave', 'VimLeavePre' }, {
  group = group,
  callback = restore_cursor,
})
