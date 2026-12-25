-- QuickRun must open the Markdown preview through the plugin's real command,
-- which accepts no arguments. Only the function that starts the browser is stubbed.
vim.cmd('runtime autoload/mkdp/util.vim')
vim.g.smoke_preview_opens = 0
vim.cmd([[
  function! mkdp#util#open_preview_page() abort
    let g:smoke_preview_opens += 1
  endfunction
]])

vim.cmd('QuickRun')
assert(vim.g.smoke_preview_opens == 1, 'the first QuickRun must open the Markdown preview once')
vim.cmd('QuickRun')
assert(vim.g.smoke_preview_opens == 2, 'QuickRun must still open the preview once its plugin is loaded')

-- Setting the table replaces every upstream default, so the other types must stay.
for _, extension in ipairs({ 'c', 'cpp', 'git', 'php', 'py', 'vim' }) do
  assert(vim.g.quickrun_known_file_types[extension], extension .. ' lost its QuickRun command')
end
