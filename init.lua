-- ====================================================================
-- Neovim Configuration
-- Ported from m-vim (original by D0n9X1n)
-- Email: D0n9x1n@outlook.com
-- ====================================================================

-- Check before loading config or bootstrapping plugins.
if vim.fn.has('nvim-0.12') ~= 1 then
  error('This configuration requires Neovim 0.12 or later')
end

-- install.sh links each lua/config/*.lua on its own, so a pull can add or drop
-- a module the live config has no link for. Repair that before any of them load.
local function repair_config_links()
  local uv = vim.uv
  local src = debug.getinfo(1, "S").source:gsub("^@", "")
  local live = vim.fn.stdpath("config")
  local live_real = uv.fs_realpath(live)
  local entry = uv.fs_lstat(src)
  -- Only the live install's own linked init.lua repairs; `nvim -u` and copies do not.
  if vim.fs.basename(src) ~= "init.lua" or not entry or entry.type ~= "link"
      or uv.fs_realpath(vim.fs.dirname(src)) ~= live_real then
    return
  end
  local real = uv.fs_realpath(src)
  local checkout = real and vim.fs.dirname(real)
  if not checkout or checkout == live_real then return end
  -- Never write through a linked container.
  for _, dir in ipairs({ live, live .. "/lua", live .. "/lua/config" }) do
    local stat = uv.fs_lstat(dir)
    if not stat or stat.type ~= "directory" then return end
  end
  local from, to = checkout .. "/lua/config", live .. "/lua/config"
  local scan = uv.fs_scandir(from)
  if not scan then return end
  local private = { ["private.lua"] = true, ["private_config.lua"] = true }
  local linked, removed, failed = {}, {}, {}
  local function fallback(name)
    -- Load the exact checkout file; package.path stays untouched.
    local path = from .. "/" .. name
    package.preload["config." .. name:sub(1, -5)] = function() return dofile(path) end
    failed[#failed + 1] = name
  end
  while true do
    local name, kind = uv.fs_scandir_next(scan)
    if not name then break end
    kind = kind or (uv.fs_lstat(from .. "/" .. name) or {}).type
    if kind == "file" and name:match("%.lua$") and not private[name] then
      local path = to .. "/" .. name
      local stat = uv.fs_lstat(path)
      if not stat then
        if uv.fs_symlink(from .. "/" .. name, path) then linked[#linked + 1] = name else fallback(name) end
      elseif stat.type == "link" and not uv.fs_stat(path) then
        fallback(name) -- a broken link may be the user's own; leave it
      end
    end
  end
  -- Remove only same-name links install.sh made whose checkout file is gone.
  local live_scan = uv.fs_scandir(to)
  while live_scan do
    local name = uv.fs_scandir_next(live_scan)
    if not name then break end
    local path = to .. "/" .. name
    local dest = name:match("%.lua$") and not private[name] and uv.fs_readlink(path)
    -- install.sh writes the resolved checkout path (pwd -P); match it exactly.
    if dest == from .. "/" .. name and select(3, uv.fs_stat(dest)) == "ENOENT" then
      if uv.fs_unlink(path) then removed[#removed + 1] = name else failed[#failed + 1] = name end
    end
  end
  table.sort(linked); table.sort(removed); table.sort(failed)
  vim.schedule(function()
    if #linked + #removed > 0 then
      vim.notify(("nvim-config: repaired config links (linked: %s; removed: %s)"):format(
        #linked > 0 and table.concat(linked, ", ") or "none",
        #removed > 0 and table.concat(removed, ", ") or "none"), vim.log.levels.INFO)
    end
    if #failed > 0 then
      vim.notify(("nvim-config: could not repair config links for %s; run ./install.sh --no-deps from the checkout")
        :format(table.concat(failed, ", ")), vim.log.levels.WARN)
    end
  end)
end
repair_config_links()

-- Leader key
vim.g.mapleader = ","
vim.g.maplocalleader = ","

-- Load base configurations (settings/keymaps/autocmds)
require("config.settings")
require("config.keymaps")
require("config.autocmds")
require("config.plugins.config")

-- ====================================================================
-- Bootstrap lazy.nvim
-- ====================================================================
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not vim.loop.fs_stat(lazypath) then
  vim.fn.system({
    "git",
    "clone",
    "--filter=blob:none",
    "https://github.com/folke/lazy.nvim.git",
    "--branch=stable",
    lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

-- ====================================================================
-- Plugins spec (merge public + private)
-- ====================================================================
local spec = {
  -- load your normal plugins from lua/plugins/*.lua (your current structure)
  { import = "plugins" },
}

-- Optional: merge plugins from lua/config/private.lua (if exists)
-- private.lua should return a table like:
-- return { { "wakatime/vim-wakatime" }, { "folke/todo-comments.nvim", ... } }
local private_ok, private_plugins = pcall(require, "config.private")
if private_ok and type(private_plugins) == "table" then
  vim.list_extend(spec, private_plugins)
elseif not private_ok and vim.uv.fs_stat(vim.fn.stdpath("config") .. "/lua/config/private.lua") then
  -- Still non-fatal, but recorded: install.sh then removes no plugins, since
  -- this file's plugins would otherwise look unused.
  vim.g.private_spec_error = tostring(private_plugins)
end

-- Setup lazy.nvim
require("lazy").setup(spec, {
  defaults = {
    lazy = false, -- load plugins at startup by default
  },
  install = {
    missing = true,
    colorscheme = { "default" },
  },
  checker = {
    enabled = false, -- set true if you want auto update checking
  },
})

-- ====================================================================
-- Theme (load after plugins)
-- ====================================================================
require("config.theme")

-- ====================================================================
-- Optional: load private custom configs (keymaps/settings/autocmds)
-- If you want, create lua/config/private_config.lua for personal settings.
-- ====================================================================
pcall(require, "config.private_config")
