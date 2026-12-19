-- Startup repair of the per-file link install (issue #46).
-- Run by scripts/smoke.sh as `nvim -l`; each fixture starts a real child Neovim.
local uv = vim.uv
local public = assert(vim.env.NVIM_SMOKE_PUBLIC_CONFIG, 'NVIM_SMOKE_PUBLIC_CONFIG unset')
local repo = assert(vim.env.NVIM_SMOKE_REPO, 'NVIM_SMOKE_REPO unset')
local no_install = assert(vim.env.NVIM_SMOKE_NO_INSTALL, 'NVIM_SMOKE_NO_INSTALL unset')
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p')
local is_root = uv.getuid() == 0
local failures = {}

local function check(ok, message)
  if not ok then failures[#failures + 1] = message end
  return ok
end

local function join(...) return table.concat({ ... }, '/') end
local function link(target, path) assert(uv.fs_symlink(target, path)) end

-- A checkout copy; `privates` adds sentinel private files that must never load.
local function checkout(dir, privates)
  vim.fn.mkdir(vim.fs.dirname(dir), 'p')
  assert(vim.system({ 'cp', '-R', public, dir }):wait().code == 0)
  vim.fn.writefile({ 'return {}' }, join(dir, 'lua/config/zz_fixture.lua'))
  if privates ~= false then
    vim.fn.writefile({ 'vim.g.relink_private = true', 'return {}' }, join(dir, 'lua/config/private.lua'))
    vim.fn.writefile({ 'vim.g.relink_private_config = true' }, join(dir, 'lua/config/private_config.lua'))
    -- A checkout link to a private file is not a public module.
    assert(uv.fs_symlink('private.lua', join(dir, 'lua/config/alias.lua')))
  end
  -- install.sh links to the resolved checkout path (pwd -P).
  return assert(uv.fs_realpath(dir))
end

local function public_names(dir)
  local names = {}
  for name, kind in vim.fs.dir(join(dir, 'lua/config')) do
    if kind == 'file' and name:match('%.lua$') and name ~= 'private.lua' and name ~= 'private_config.lua' then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- install.sh's layout: real containers, one link per runtime item.
local function install(live, src, skip)
  skip = skip or {}
  vim.fn.mkdir(join(live, 'lua/config'), 'p')
  for _, item in ipairs({ 'init.lua', 'UltiSnips', 'lua/plugins', 'lua/config/plugins' }) do
    link(join(src, item), join(live, item))
  end
  for _, name in ipairs(public_names(src)) do
    if not skip[name] then link(join(src, 'lua/config', name), join(live, 'lua/config', name)) end
  end
end

-- Names, types, and link targets; links are never followed.
local function listing(dir)
  local lines = {}
  local function walk(path, rel)
    local stat = uv.fs_lstat(path)
    if not stat then return end
    local line = rel .. ' ' .. stat.type
    if stat.type == 'link' then line = line .. ' -> ' .. tostring(uv.fs_readlink(path)) end
    lines[#lines + 1] = line
    if stat.type == 'directory' then
      local handle = uv.fs_scandir(path)
      while handle do
        local name = uv.fs_scandir_next(handle)
        if not name then break end
        walk(join(path, name), rel .. '/' .. name)
      end
    end
  end
  walk(dir, '.')
  table.sort(lines)
  return table.concat(lines, '\n')
end

-- Start a child Neovim. Returns { ok, output, notes = { {level, message} } }.
-- `tolerant` skips the startup-error checks (for layouts that cannot start).
local function start(opts)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local notes, marker = join(dir, 'notes'), join(dir, 'passed')
  local recorder = ('lua local f, n = %q, vim.notify; vim.notify = function(m, l, o) '
    .. 'local h = io.open(f, "a"); h:write((l or 2) .. "\\t" .. tostring(m):gsub("\\n", " ") .. "\\n"); h:close(); '
    .. 'return n(m, l, o) end; vim.g.relink_path0 = package.path'):format(notes)
  local cmd = { 'nvim', '--headless', '-i', 'NONE', '-n',
    '--cmd', 'lua dofile(' .. vim.inspect(repo .. '/scripts/smoke-guard.lua') .. ')',
    '--cmd', 'lua dofile(' .. vim.inspect(no_install) .. ')',
    '--cmd', recorder }
  if opts.init then vim.list_extend(cmd, { '-u', opts.init }) end
  for _, command in ipairs(opts.commands or {}) do
    vim.list_extend(cmd, { '-c', 'lua _G.smoke_command(' .. vim.inspect(command) .. ')' })
  end
  vim.list_extend(cmd, { '-c', 'lua _G.smoke_finish()', '-c', 'qa!' })
  local env = { XDG_CONFIG_HOME = opts.xdg, NVIM_SMOKE_SUCCESS = marker }
  local result = vim.system(cmd, { env = env, text = true, timeout = 45000 }):wait()
  local output = (result.stdout or '') .. (result.stderr or '')
  local recorded = {}
  if uv.fs_stat(notes) then
    for _, line in ipairs(vim.fn.readfile(notes)) do
      local level, message = line:match('^(%d+)\t(.*)$')
      if level then recorded[#recorded + 1] = { tonumber(level), message } end
    end
  end
  local errored = output:find('\nError') or output:find('^Error') or output:find('E%d%d+:')
  local ok = result.code == 0 and uv.fs_stat(marker) ~= nil and not errored
  return { ok = opts.tolerant or ok, output = output, notes = recorded }
end

local function at(notes, level)
  local found = {}
  for _, note in ipairs(notes) do
    if note[1] == level and note[2]:find('nvim-config', 1, true) then found[#found + 1] = note[2] end
  end
  return found
end

local INFO, WARN = vim.log.levels.INFO, vim.log.levels.WARN
local function target(path) return uv.fs_readlink(path) end
-- A created link: a symlink that resolves to the checkout file.
local function linked(path, want)
  local stat = uv.fs_lstat(path)
  return stat ~= nil and stat.type == 'link' and uv.fs_realpath(path) == uv.fs_realpath(want)
end
local function has(text, ...)
  for _, part in ipairs({ ... }) do
    if not text:find(part, 1, true) then return false end
  end
  return true
end
local checks = "lua assert(vim.g.colors_name == 'apollo', 'apollo inactive'); "
  .. "assert(package.path == vim.g.relink_path0, 'package.path changed'); "
  .. "assert(not pcall(require, 'config.alias') and not vim.g.relink_private, 'checkout private alias loaded'); "
  .. "assert(not vim.g.relink_private and not vim.g.relink_private_config, 'checkout private module loaded'); "
  .. "assert(package.loaded['config.keymaps'], 'keymaps not loaded')"

local function case(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  check(ok, name .. ': ' .. tostring(err))
end

-- A: missing links are created, installer-shaped stale links removed, everything else kept.
case('A repair', function()
  local base = join(root, 'a')
  local src = checkout(join(base, 'checkout'))
  local live = join(base, 'xdg/nvim')
  install(live, src, { ['settings.lua'] = true, ['diagnostic_colors.lua'] = true, ['keymaps.lua'] = true, ['zz_fixture.lua'] = true })
  local cfg = join(live, 'lua/config')
  link('/nonexistent/old/keymaps.lua', join(cfg, 'keymaps.lua'))
  link(join(src, 'lua/config/topbar.lua'), join(cfg, 'topbar.lua'))
  link(join(src, 'lua/config/topbar.lua'), join(cfg, 'my-alias.lua'))
  link(join(src, 'lua/config/topbar.lua'), join(cfg, 'notes'))
  link('/nonexistent/outside.lua', join(cfg, 'outside.lua'))
  link(join(src, 'lua/config'), join(base, 'mine'))
  link(join(base, 'mine/mine.lua'), join(cfg, 'mine.lua'))
  local run = start({ xdg = join(base, 'xdg'), commands = { checks } })
  check(run.ok, 'A: startup failed: ' .. run.output)
  for _, name in ipairs({ 'settings.lua', 'diagnostic_colors.lua', 'zz_fixture.lua' }) do
    check(linked(join(cfg, name), join(src, 'lua/config', name)), 'A: ' .. name .. ' not linked to the checkout')
  end
  check(target(join(cfg, 'keymaps.lua')) == '/nonexistent/old/keymaps.lua', 'A: user dangling keymaps.lua link changed')
  check(uv.fs_lstat(join(cfg, 'topbar.lua')) == nil, 'A: stale topbar.lua link kept')
  check(target(join(cfg, 'my-alias.lua')) == join(src, 'lua/config/topbar.lua'), 'A: alias link changed')
  check(target(join(cfg, 'notes')) == join(src, 'lua/config/topbar.lua'), 'A: non-Lua link changed')
  check(target(join(cfg, 'outside.lua')) == '/nonexistent/outside.lua', 'A: outside link changed')
  check(target(join(cfg, 'mine.lua')) == join(base, 'mine/mine.lua'), 'A: user link through a directory alias removed')
  check(uv.fs_lstat(join(cfg, 'alias.lua')) == nil, 'A: checkout link to private.lua was linked as public')
  local info, warn = at(run.notes, INFO), at(run.notes, WARN)
  check(#info == 1 and info[1] == 'nvim-config: repaired config links '
      .. '(linked: diagnostic_colors.lua, settings.lua, zz_fixture.lua; removed: topbar.lua)',
    'A: expected one exact INFO, got ' .. vim.inspect(info))
  check(#warn == 1 and has(warn[1] or '', 'keymaps.lua', './install.sh --no-deps'),
    'A: expected one WARN naming keymaps.lua, got ' .. vim.inspect(warn))
  local before = listing(live)
  local again = start({ xdg = join(base, 'xdg'), commands = { checks } })
  check(again.ok, 'A: second startup failed: ' .. again.output)
  check(#at(again.notes, INFO) == 0, 'A: second start repeated the repair message')
  local again_warn = at(again.notes, WARN)
  check(#again_warn == 1 and again_warn[1] == warn[1], 'A: second start must repeat the same single WARN')
  check(listing(live) == before, 'A: second start changed the tree')
end)

-- B: links cannot be written; startup falls back to exact checkout paths.
if not is_root then
  case('B fallback', function()
    local base = join(root, 'b')
    local src = checkout(join(base, 'ch;e?ck/nvim-config'))
    local live = join(base, 'xdg/nvim')
    install(live, src, { ['settings.lua'] = true, ['diagnostic_colors.lua'] = true })
    local cfg = join(live, 'lua/config')
    link(join(src, 'lua/config/topbar.lua'), join(cfg, 'topbar.lua'))
    assert(uv.fs_chmod(cfg, tonumber('555', 8)))
    local denied = not uv.fs_symlink('x', join(cfg, 'probe.lua'))
    local ok, err = pcall(function()
      check(denied, 'B: chmod 555 did not deny link creation')
      local run = start({ xdg = join(base, 'xdg'), commands = {
        checks,
        'lua assert(not package.path:find(' .. vim.inspect(src) .. ', 1, true), "checkout added to package.path")',
      } })
      check(run.ok, 'B: startup failed: ' .. run.output)
      local warn = at(run.notes, WARN)
      check(#warn == 1 and has(warn[1] or '', 'settings.lua', 'diagnostic_colors.lua', 'topbar.lua', './install.sh --no-deps'),
        'B: expected one WARN naming every failed file, got ' .. vim.inspect(warn))
      check(#at(run.notes, INFO) == 0, 'B: no INFO expected when nothing changed')
      check(uv.fs_lstat(join(cfg, 'topbar.lua')) ~= nil, 'B: stale link must remain when unlink fails')
    end)
    uv.fs_chmod(cfg, tonumber('755', 8))
    assert(ok, err)
  end)
end

-- C: layouts the repair must leave alone.
local function untouched(name, opts)
  case(name, function()
    local trees = opts.trees
    local before = {}
    for i, tree in ipairs(trees) do before[i] = listing(tree) end
    local run = start(opts)
    check(run.ok, name .. ': startup failed: ' .. run.output)
    for i, tree in ipairs(trees) do
      check(listing(tree) == before[i], name .. ': tree changed: ' .. tree)
    end
    check(#at(run.notes, INFO) == 0 and #at(run.notes, WARN) == 0,
      name .. ': unexpected repair message ' .. vim.inspect(run.notes))
  end)
end

-- A complete install plus an unlinked public module and a stale link: bait for any repair.
local function baited(live, src)
  install(live, src, { ['zz_fixture.lua'] = true })
  link(join(src, 'lua/config/topbar.lua'), join(live, 'lua/config/topbar.lua'))
end

do
  local base = join(root, 'c1')
  local src = checkout(join(base, 'checkout'))
  local real = join(base, 'real')
  baited(real, src)
  vim.fn.mkdir(join(base, 'xdg'), 'p')
  link(real, join(base, 'xdg/nvim'))
  untouched('C1 symlinked root', { xdg = join(base, 'xdg'), trees = { real, join(base, 'xdg') } })
end
do
  local base = join(root, 'c2')
  local src = checkout(join(base, 'checkout'))
  local live = join(base, 'xdg/nvim')
  local external = join(base, 'external')
  baited(join(base, 'staging'), src)
  vim.fn.mkdir(live, 'p')
  assert(uv.fs_rename(join(base, 'staging/lua'), external))
  assert(uv.fs_rename(join(base, 'staging/init.lua'), join(live, 'init.lua')))
  assert(uv.fs_rename(join(base, 'staging/UltiSnips'), join(live, 'UltiSnips')))
  link(external, join(live, 'lua'))
  untouched('C2 symlinked lua', { xdg = join(base, 'xdg'), trees = { live, external } })
end
do
  local base = join(root, 'c3')
  local src = checkout(join(base, 'checkout'))
  local live = join(base, 'xdg/nvim')
  local external = join(base, 'external-config')
  baited(live, src)
  assert(uv.fs_rename(join(live, 'lua/config'), external))
  link(external, join(live, 'lua/config'))
  untouched('C3 symlinked lua/config', { xdg = join(base, 'xdg'), trees = { live, external } })
end
do
  local base = join(root, 'c4')
  local src = checkout(join(base, 'checkout'))
  local other = checkout(join(base, 'other'))
  local live = join(base, 'xdg/nvim')
  baited(live, src)
  link(join(other, 'init.lua'), join(live, 'alternate.lua'))
  untouched('C4 -u alternate link beside init.lua', { xdg = join(base, 'xdg'), init = join(live, 'alternate.lua'),
    trees = { live } })
end
do
  local base = join(root, 'c5')
  local direct = checkout(join(base, 'xdg/nvim'))
  link(join(direct, 'lua/config/topbar.lua'), join(direct, 'lua/config/topbar-stale.lua'))
  untouched('C5 checkout is the config dir', { xdg = join(base, 'xdg'), trees = { direct } })
end
do
  local base = join(root, 'c6')
  local src = checkout(join(base, 'checkout'))
  local other = checkout(join(base, 'other'))
  local live = join(base, 'xdg/nvim')
  baited(live, src)
  vim.fn.mkdir(join(base, 'elsewhere'), 'p')
  link(join(other, 'init.lua'), join(base, 'elsewhere/init.lua'))
  untouched('C6 -u init.lua in another directory', { xdg = join(base, 'xdg'), init = join(base, 'elsewhere/init.lua'),
    trees = { live } })
end
case('C7 missing lua/config', function()
  local base = join(root, 'c7')
  local src = checkout(join(base, 'checkout'))
  local live = join(base, 'xdg/nvim')
  vim.fn.mkdir(join(live, 'lua'), 'p')
  link(join(src, 'init.lua'), join(live, 'init.lua'))
  local before = listing(live)
  local run = start({ xdg = join(base, 'xdg'), tolerant = true })
  check(listing(live) == before, 'C7: repair created or changed files without lua/config')
  check(run.output:find("module 'config.settings' not found", 1, true) ~= nil,
    'C7: expected only the missing config.settings failure, got ' .. run.output)
  check(#at(run.notes, INFO) == 0 and #at(run.notes, WARN) == 0, 'C7: unexpected repair message')
end)
do
  local base = join(root, 'c8')
  local src = checkout(join(base, 'checkout'), false)
  local live = join(base, 'xdg/nvim')
  install(live, src, { ['settings.lua'] = true, ['keymaps.lua'] = true, ['zz_fixture.lua'] = true })
  local cfg = join(live, 'lua/config')
  vim.fn.writefile(vim.fn.readfile(join(src, 'lua/config/settings.lua')), join(cfg, 'settings.lua'))
  vim.fn.writefile(vim.fn.readfile(join(src, 'lua/config/keymaps.lua')), join(base, 'custom-keymaps.lua'))
  link(join(base, 'custom-keymaps.lua'), join(cfg, 'keymaps.lua'))
  vim.fn.mkdir(join(cfg, 'zz_fixture.lua'), 'p')
  link(join(src, 'lua/config/private.lua'), join(cfg, 'private.lua'))
  link(join(src, 'lua/config/private_config.lua'), join(cfg, 'private_config.lua'))
  untouched('C8 collisions', { xdg = join(base, 'xdg'), trees = { live } })
end

-- D: listing limits.
if not is_root then
  case('D1 unlistable checkout', function()
    local base = join(root, 'd1')
    local src = checkout(join(base, 'checkout'))
    local live = join(base, 'xdg/nvim')
    install(live, src)
    link(join(src, 'lua/config/topbar.lua'), join(live, 'lua/config/topbar.lua'))
    local dir = join(src, 'lua/config')
    assert(uv.fs_chmod(dir, tonumber('311', 8)))
    local ok, err = pcall(function()
      check(uv.fs_scandir(dir) == nil, 'D1: chmod 311 did not deny listing')
      local before = listing(live)
      local run = start({ xdg = join(base, 'xdg'), commands = { checks } })
      check(run.ok, 'D1: startup failed: ' .. run.output)
      check(listing(live) == before, 'D1: tree changed')
      check(#at(run.notes, INFO) == 0 and #at(run.notes, WARN) == 0, 'D1: unexpected repair message')
    end)
    uv.fs_chmod(dir, tonumber('755', 8))
    assert(ok, err)
  end)
  case('D2 unlistable live config', function()
    local base = join(root, 'd2')
    local src = checkout(join(base, 'checkout'))
    local live = join(base, 'xdg/nvim')
    install(live, src, { ['diagnostic_colors.lua'] = true })
    local cfg = join(live, 'lua/config')
    link(join(src, 'lua/config/topbar.lua'), join(cfg, 'topbar.lua'))
    assert(uv.fs_chmod(cfg, tonumber('311', 8)))
    local ok, err = pcall(function()
      check(uv.fs_scandir(cfg) == nil, 'D2: chmod 311 did not deny listing')
      local run = start({ xdg = join(base, 'xdg'), commands = { checks } })
      check(run.ok, 'D2: startup failed: ' .. run.output)
      check(linked(join(cfg, 'diagnostic_colors.lua'), join(src, 'lua/config/diagnostic_colors.lua')),
        'D2: missing link not created')
      check(uv.fs_lstat(join(cfg, 'topbar.lua')) ~= nil, 'D2: stale link removed without a listing')
      local info = at(run.notes, INFO)
      check(#info == 1 and has(info[1] or '', 'diagnostic_colors.lua'), 'D2: expected one INFO, got ' .. vim.inspect(info))
      check(#at(run.notes, WARN) == 0, 'D2: unexpected WARN')
    end)
    uv.fs_chmod(cfg, tonumber('755', 8))
    assert(ok, err)
  end)
end

vim.fn.delete(root, 'rf')
if #failures > 0 then
  io.stderr:write(table.concat(failures, '\n\n') .. '\n')
  os.exit(1)
end
print('PASS: startup relink regression' .. (is_root and ' (permission cases skipped as root)' or ''))
