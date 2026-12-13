-- ====================================================================
-- Wilder Configuration
-- ====================================================================

local ok, wilder = pcall(require, 'wilder')
if not ok then
  return
end

wilder.setup({ modes = { ':', '/', '?' } })

-- Since Neovim 0.12, nvim_get_commands() reports a Lua `complete` as a
-- function. lazy.nvim command stubs (:Git, :Telescope, :Lazy, ...) always
-- use one. wilder stores that value in `cmdline.expand`, and its renderers
-- assign it to `l:expand`, which raises E704. The steps below stay in
-- Vimscript so the Funcref never crosses into Lua.
vim.cmd([[
function! s:lua_complete(ctx, cmdline) abort
  let l:res = wilder#cmdline#parse(a:cmdline)
  if l:res.pos == 0 || !wilder#cmdline#is_user_command(l:res.cmd)
    return v:false
  endif
  let l:cmds = extend(nvim_get_commands({}), nvim_buf_get_commands(0, {}))
  if type(get(get(l:cmds, l:res.cmd, {}), 'complete', v:null)) isnot v:t_func
    return v:false
  endif
  " The argument starts after the last unescaped space, as in native
  " completion: `two\ w` is one argument.
  let l:pos = len(a:cmdline) - 1
  while l:pos >= l:res.pos &&
        \ (a:cmdline[l:pos] !~# '\s' || (l:pos > 0 && a:cmdline[l:pos - 1] ==# '\'))
    let l:pos -= 1
  endwhile
  let l:pos += 1
  " A completer that throws, or a plugin that fails to load, shows no
  " candidates instead of interrupting typing.
  try
    let l:items = getcompletion(a:cmdline, 'cmdline')
  catch
    let l:items = []
  endtry
  " getcompletion() may have loaded the plugin and replaced the stub. Keep a
  " string completion type (for example `file` for :Ag) so devicons show on
  " the first draw.
  let l:Complete = get(get(extend(nvim_get_commands({}), nvim_buf_get_commands(0, {})),
        \ l:res.cmd, {}), 'complete', '')
  let l:arg = a:cmdline[l:pos :]
  return {
        \ 'value': l:items,
        \ 'pos': l:pos,
        \ 'replace': [function('s:replace')],
        \ 'data': {'pos': l:pos, 'query': l:arg,
        \          'cmdline.command': l:res.cmd, 'cmdline.arg': l:arg, 'cmdline.match_arg': l:arg,
        \          'cmdline.expand': type(l:Complete) is v:t_string ? l:Complete : ''},
        \ }
endfunction

" Keep the text before the argument, then insert the candidate. Unlike
" wilder#cmdline#replace, this does not split `two\ w` at the escaped space.
function! s:replace(ctx, x, data) abort
  return a:ctx.cmdline[: a:data.pos - 1] . a:x
endfunction

function! s:string_expand(ctx, data) abort
  if type(a:data) is v:t_dict && type(get(a:data, 'cmdline.expand', '')) isnot v:t_string
    let a:data['cmdline.expand'] = ''
  endif
  return a:data
endfunction

call wilder#set_option('pipeline', [
      \ wilder#branch(
      \   [wilder#check({-> getcmdtype() ==# ':'}), {ctx, x -> s:lua_complete(ctx, x)}],
      \   wilder#cmdline_pipeline(),
      \   has('nvim') && has('python3')
      \     ? wilder#python_search_pipeline()
      \     : wilder#vim_search_pipeline(),
      \ ),
      \ wilder#result({'data': {ctx, x, data -> s:string_expand(ctx, data)}}),
      \ ])
]])

-- Basic popup menu renderer with a simple highlighing scheme.
wilder.set_option('renderer', wilder.popupmenu_renderer(wilder.popupmenu_border_theme({
  border = 'rounded',
  highlighter = wilder.basic_highlighter(),
  left = { ' ', wilder.popupmenu_devicons() },
  right = { ' ', wilder.popupmenu_scrollbar() },
})))
