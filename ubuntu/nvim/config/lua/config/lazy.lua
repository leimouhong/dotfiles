local uv = vim.uv or vim.loop
local lazyroot = vim.fn.stdpath("data") .. "/lazy/"
local lockfile = vim.fn.stdpath("config") .. "/lazy-lock.json"

-- LazyVim 的插件清單必須在第一次安裝前可讀，否則 lazy.nvim 會重寫尚未載入的版本記錄。
local function bootstrap(repo, default_ref)
  local name = repo:match("[^/]+$")
  local path = lazyroot .. name
  if uv.fs_stat(path) then
    return path
  end

  local ref = default_ref
  if vim.fn.filereadable(lockfile) == 1 then
    local lock = vim.json.decode(table.concat(vim.fn.readfile(lockfile), "\n"))
    ref = lock[name] and lock[name].commit or default_ref
  end
  vim.fn.mkdir(lazyroot, "p")
  local tmp = assert(uv.fs_mkdtemp(vim.fn.stdpath("data") .. "/.bootstrap-XXXXXX"))
  local output = vim.fn.system({
    "git", "clone", "--filter=blob:none", "--no-checkout", "https://github.com/" .. repo .. ".git", tmp,
  })
  if vim.v.shell_error == 0 then
    output = vim.fn.system({ "git", "-C", tmp, "checkout", "--detach", ref })
  end
  if vim.v.shell_error ~= 0 then
    vim.fn.delete(tmp, "rf")
    error("Failed to bootstrap " .. name .. ": " .. output)
  end
  local installed, err = uv.fs_rename(tmp, path)
  if not installed then
    vim.fn.delete(tmp, "rf")
    assert(uv.fs_stat(path), err)
  end
  return path
end

vim.opt.rtp:prepend(bootstrap("folke/lazy.nvim", "stable"))
bootstrap("LazyVim/LazyVim", "HEAD")

require("lazy").setup({
  spec = {
    -- add LazyVim and import its plugins
    { "LazyVim/LazyVim", import = "lazyvim.plugins" },
    -- import/override with your plugins
    { import = "plugins" },
  },
  defaults = {
    -- By default, only LazyVim plugins will be lazy-loaded. Your custom plugins will load during startup.
    -- If you know what you're doing, you can set this to `true` to have all your custom plugins lazy-loaded by default.
    lazy = false,
    -- It's recommended to leave version=false for now, since a lot the plugin that support versioning,
    -- have outdated releases, which may break your Neovim install.
    version = false, -- always use the latest git commit
    -- version = "*", -- try installing the latest stable version for plugins that support semver
  },
  install = { colorscheme = { "tokyonight", "habamax" } },
  checker = {
    enabled = true, -- check for plugin updates periodically
    notify = false, -- notify on update
  }, -- automatically check for plugin updates
  performance = {
    rtp = {
      -- disable some rtp plugins
      disabled_plugins = {
        "gzip",
        -- "matchit",
        -- "matchparen",
        -- "netrwPlugin",
        "tarPlugin",
        "tohtml",
        "tutor",
        "zipPlugin",
      },
    },
  },
  rocks = {
    enabled = false,
  },
})
