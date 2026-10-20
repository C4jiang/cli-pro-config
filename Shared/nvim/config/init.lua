vim.g.mapleader = ' '
vim.g.maplocalleader = ' '

-- Make the user-local .NET SDK visible even when Neovim is launched outside
-- a login shell (for example, from a GUI terminal launcher).
local dotnet_root = vim.fn.expand('~/.dotnet')
if vim.fn.isdirectory(dotnet_root) == 1 then
  vim.env.DOTNET_ROOT = dotnet_root
  vim.env.PATH = dotnet_root .. ':' .. (vim.env.PATH or '')
end

-- ========================================================================== --
--                                  SETTINGS                                  --
-- ========================================================================== --

local opt = vim.opt
opt.number = true
opt.relativenumber = true
opt.mouse = 'a'
opt.clipboard = 'unnamedplus'
opt.ignorecase = true
opt.smartcase = true
opt.termguicolors = true
opt.signcolumn = 'yes'
opt.updatetime = 250
opt.timeoutlen = 400
opt.splitright = true
opt.splitbelow = true
opt.scrolloff = 6
opt.sidescrolloff = 6
opt.wrap = false
opt.tabstop = 4
opt.shiftwidth = 4
opt.softtabstop = 4
opt.expandtab = true
opt.smartindent = true
opt.undofile = true

-- Let LSP servers shut down while Neovim's event loop still runs. OmniSharp
-- occasionally survives :qa! with its build host, so verify that process too.
vim.api.nvim_create_autocmd('VimLeavePre', {
  callback = function()
    local host_pid = vim.fn.getpid()
    local omnisharp_pids, processes = {}, {}
    for _, line in ipairs(vim.fn.systemlist({ 'ps', '-axo', 'pid=,ppid=,command=' })) do
      local pid, ppid, command = line:match('^%s*(%d+)%s+(%d+)%s+(.+)$')
      if pid then
        processes[#processes + 1] = { pid = tonumber(pid), ppid = tonumber(ppid) }
        if command:find('/OmniSharp ', 1, true)
          and command:match('%-%-hostPID%s+' .. host_pid .. '%f[%D]') then
          omnisharp_pids[#omnisharp_pids + 1] = tonumber(pid)
        end
      end
    end
    -- Include the MSBuild host: it can outlive a terminated OmniSharp parent.
    for _, process in ipairs(processes) do
      for _, parent_pid in ipairs(omnisharp_pids) do
        if process.ppid == parent_pid then
          omnisharp_pids[#omnisharp_pids + 1] = process.pid
          break
        end
      end
    end

    local function alive(pid)
      return vim.uv.kill(pid, 0) == 0
    end
    local function any_alive()
      for _, pid in ipairs(omnisharp_pids) do
        if alive(pid) then return true end
      end
      return false
    end

    for _, client in ipairs(vim.lsp.get_clients()) do
      -- Give OmniSharp time to close its MSBuild child before forcing it.
      client:stop(client.name == 'omnisharp' and 800 or true)
    end
    vim.wait(1200, function() return not any_alive() end, 50)
    for _, pid in ipairs(omnisharp_pids) do
      if alive(pid) then vim.uv.kill(pid, 'sigterm') end
    end
    vim.wait(600, function() return not any_alive() end, 50)
    for _, pid in ipairs(omnisharp_pids) do
      if alive(pid) then vim.uv.kill(pid, 'sigkill') end
    end
  end,
})

-- ========================================================================== --
--                                  KEYMAPS                                   --
-- ========================================================================== --

vim.keymap.set('n', '<leader>w', '<cmd>w<cr>', { desc = 'Save file' })
vim.keymap.set('n', '<leader>q', '<cmd>q<cr>', { desc = 'Quit' })
vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<cr>')

-- Window navigation
vim.keymap.set('n', '<C-h>', '<C-w>h')
vim.keymap.set('n', '<C-j>', '<C-w>j')
vim.keymap.set('n', '<C-k>', '<C-w>k')
vim.keymap.set('n', '<C-l>', '<C-w>l')

-- ========================================================================== --
--                                   PLUGINS                                  --
-- ========================================================================== --

local lazypath = vim.fn.stdpath('data') .. '/lazy/lazy.nvim'
if not vim.uv.fs_stat(lazypath) then
  vim.fn.system({
    'git',
    'clone',
    '--filter=blob:none',
    'https://github.com/folke/lazy.nvim.git',
    '--branch=stable',
    lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

-- Keep plugin setup failures visible. Hiding them makes partially loaded
-- plugins look like missing editor functionality.
local function configure_plugin(fn)
  local ok, err = pcall(fn)
  if not ok then
    vim.schedule(function()
      vim.notify('Neovim plugin setup failed: ' .. tostring(err), vim.log.levels.ERROR)
    end)
  end
  return ok, err
end

local function copilot_buffer_is_editable()
  local bufnr = vim.api.nvim_get_current_buf()
  if vim.bo[bufnr].buftype ~= '' or not vim.bo[bufnr].modifiable or vim.bo[bufnr].filetype == 'netrw' then
    vim.notify('Open a code file before requesting a Copilot suggestion', vim.log.levels.INFO)
    return false
  end
  return true
end

local function request_copilot_suggestion()
  if not copilot_buffer_is_editable() then
    return
  end
  local has_cmp, cmp = pcall(require, 'cmp')
  if has_cmp and cmp.visible() then
    cmp.abort()
  end

  local bufnr = vim.api.nvim_get_current_buf()
  local attempts = 0
  local function request_when_ready()
    if vim.api.nvim_get_current_buf() ~= bufnr or vim.fn.mode() ~= 'i' then
      return
    end
    if not require('copilot.client').initialized or vim.fn.pumvisible() == 1 then
      attempts = attempts + 1
      if attempts <= 50 then
        vim.defer_fn(request_when_ready, 100)
      else
        vim.notify('Copilot is not ready; try Ctrl-G again', vim.log.levels.WARN)
      end
      return
    end
    require('copilot.suggestion').next()
  end
  vim.schedule(request_when_ready)
end

require('lazy').setup({
  -- Colorscheme
  {
    'catppuccin/nvim',
    name = 'catppuccin',
    priority = 1000,
    config = function()
      configure_plugin(function()
        require('catppuccin').setup({ flavour = 'mocha' })
        vim.cmd.colorscheme 'catppuccin'
      end)
    end,
  },

  -- Icons
  { 'nvim-tree/nvim-web-devicons', lazy = true },

  -- Statusline
  {
    'nvim-lualine/lualine.nvim',
    dependencies = { 'nvim-tree/nvim-web-devicons' },
    config = function()
      configure_plugin(function()
        require('lualine').setup({
          options = {
            theme = 'catppuccin-nvim',
            component_separators = '|',
            section_separators = '',
          },
        })
      end)
    end,
  },

  -- File Explorer
  {
    'nvim-neo-tree/neo-tree.nvim',
    branch = 'v3.x',
    dependencies = {
      'nvim-lua/plenary.nvim',
      'nvim-tree/nvim-web-devicons',
      'MunifTanjim/nui.nvim',
    },
    keys = {
      { '<leader>e', '<cmd>Neotree toggle<cr>', desc = 'Toggle Explorer' },
    },
  },

  -- Which Key
  { 'folke/which-key.nvim', event = 'VeryLazy', opts = {} },

  -- Fuzzy Finder
  {
    'nvim-telescope/telescope.nvim',
    dependencies = { 'nvim-lua/plenary.nvim' },
    keys = {
      { '<leader>ff', '<cmd>Telescope find_files<cr>', desc = 'Find files' },
      { '<leader>fg', '<cmd>Telescope live_grep<cr>', desc = 'Live grep' },
      { '<leader>fb', '<cmd>Telescope buffers<cr>', desc = 'Buffers' },
    },
  },

  -- Treesitter (main branch: the old `nvim-treesitter.configs` module and its
  -- ensure_installed/highlight options no longer exist and are silently
  -- ignored, so parsers are installed and started explicitly here).
  {
    'nvim-treesitter/nvim-treesitter',
    branch = 'main',
    lazy = false,
    build = ':TSUpdate',
    config = function()
      configure_plugin(function()
        local ts = require('nvim-treesitter')
        local parsers = { 'lua', 'python', 'markdown', 'markdown_inline', 'json', 'c_sharp' }
        ts.setup()

        -- Building parsers needs the tree-sitter CLI (>= 0.25) and a C compiler.
        if vim.fn.executable('tree-sitter') == 1 then
          ts.install(parsers)
        else
          local installed = ts.get_installed and ts.get_installed() or {}
          if #installed == 0 then
            vim.schedule(function()
              vim.notify('nvim-treesitter: install tree-sitter CLI (brew install tree-sitter-cli), then restart',
                vim.log.levels.WARN)
            end)
          end
        end

        vim.api.nvim_create_autocmd('FileType', {
          group = vim.api.nvim_create_augroup('TreesitterStart', { clear = true }),
          callback = function(ev)
            -- No parser for this filetype -> keep regex syntax and indent.
            if not pcall(vim.treesitter.start, ev.buf) then return end
            -- Only switch indent when the language ships indent queries
            -- (c_sharp has none; Vim's built-in C# indent is better there).
            local lang = vim.treesitter.language.get_lang(vim.bo[ev.buf].filetype)
            local ok, query = pcall(vim.treesitter.query.get, lang, 'indents')
            if ok and query then
              vim.bo[ev.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
            end
          end,
        })
      end)
    end,
  },

  -- LSP (The main source of noise in 0.12)
  {
    'neovim/nvim-lspconfig',
    dependencies = {
      { 'williamboman/mason.nvim', config = true },
      'williamboman/mason-lspconfig.nvim',
      'hrsh7th/cmp-nvim-lsp',
    },
    config = function()
      configure_plugin(function()
        local mlsp = require('mason-lspconfig')
        local capabilities = require('cmp_nvim_lsp').default_capabilities()
        -- The current shell has a low file-descriptor limit. LSP file
        -- watchers can exhaust it in larger workspaces and interrupt redraws.
        capabilities.workspace = capabilities.workspace or {}
        capabilities.workspace.didChangeWatchedFiles =
          capabilities.workspace.didChangeWatchedFiles or {}
        capabilities.workspace.didChangeWatchedFiles.dynamicRegistration = false

        mlsp.setup({
          ensure_installed = { 'lua_ls', 'pyright', 'ruff', 'omnisharp' },
          -- Unity C# starts OmniSharp explicitly with a cache-only workspace.
          -- Mason's default auto-enable would also start a second instance on
          -- the full Unity solution and publish conflicting diagnostics.
          automatic_enable = { exclude = { 'omnisharp' } },
        })

        local servers = { 'lua_ls', 'pyright', 'ruff' }

        -- OmniSharp 1.x (the Mason package) cannot read Unity's newer .slnx
        -- solution files. Prefer v2 when installed; keep Mason as fallback.
        local omnisharp_v2 = vim.fn.stdpath('data') .. '/omnisharp-v2/OmniSharp'
        if vim.fn.executable(omnisharp_v2) == 1 then
          vim.lsp.config('omnisharp', {
            cmd = {
              omnisharp_v2,
              '-z',
              '--hostPID', tostring(vim.fn.getpid()),
              'DotNet:enablePackageRestore=false',
              '--encoding', 'utf-8',
              '--languageserver',
            },
            -- Apply this during initialize, before OmniSharp opens every
            -- generated package/sample project from Unity's .slnx file.
            init_options = { MsBuild = { LoadProjectsOnDemand = true } },
          })
        end

        -- Find the Unity project directory by walking upward from the .cs file.
        local function unity_root(path)
          local dir = vim.fs.dirname(path)
          while dir and dir ~= '' do
            if vim.fn.isdirectory(dir .. '/Assets') == 1
              and vim.fn.filereadable(dir .. '/ProjectSettings/ProjectVersion.txt') == 1 then
              return dir
            end
            local parent = vim.fs.dirname(dir)
            if parent == dir then break end
            dir = parent
          end
        end

        -- Some Unity projects have no generated .csproj, while others create
        -- a large .slnx containing every package sample. Give OmniSharp one
        -- small, cache-only project that points at Unity's installed API
        -- assemblies and this project's sources. Nothing is written to the
        -- Unity project itself.
        local function unity_workspace(root)
          local cache_root = vim.fn.stdpath('cache') .. '/unity-csharp/' .. vim.fn.sha256(root):sub(1, 16)
          vim.fn.mkdir(cache_root, 'p')
          local project_file = cache_root .. '/UnityWorkspace.csproj'
          local function xml(value)
            return (value:gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;'):gsub('"', '&quot;'))
          end

          local version
          local version_file = root .. '/ProjectSettings/ProjectVersion.txt'
          if vim.fn.filereadable(version_file) == 1 then
            for _, line in ipairs(vim.fn.readfile(version_file)) do
              version = line:match('^m_EditorVersion:%s*(%S+)')
              if version then break end
            end
          end

          local managed
          if version then
            local base = '/Applications/Unity/Hub/Editor/' .. version .. '/Unity.app/Contents'
            for _, candidate in ipairs({
              base .. '/Resources/Scripting/Managed',
              base .. '/Managed',
            }) do
              if vim.fn.isdirectory(candidate) == 1 then managed = candidate; break end
            end
          end

          local references, seen = {}, {}
          local function add_reference(path)
            local name = vim.fs.basename(path)
            if not name:lower():match('%.dll$') or name:match('^Assembly%-CSharp') or seen[name] then return end
            seen[name] = true
            local assembly = name:gsub('%.dll$', '')
            references[#references + 1] = ('    <Reference Include="%s"><HintPath>%s</HintPath><Private>false</Private></Reference>')
              :format(xml(assembly), xml(path))
          end

          if managed then
            for _, path in ipairs(vim.fn.glob(managed .. '/*.dll', false, true)) do add_reference(path) end
            for _, folder in ipairs({ 'UnityEngine', 'UnityEditor' }) do
              for _, path in ipairs(vim.fn.glob(managed .. '/' .. folder .. '/**/*.dll', false, true)) do add_reference(path) end
            end
          end
          for _, path in ipairs(vim.fn.glob(root .. '/Library/ScriptAssemblies/*.dll', false, true)) do add_reference(path) end
          table.sort(references)

          local constants = 'UNITY_EDITOR'
          local generated = root .. '/Assembly-CSharp.csproj'
          if vim.fn.filereadable(generated) == 1 then
            for _, line in ipairs(vim.fn.readfile(generated)) do
              local value = line:match('<DefineConstants>(.-)</DefineConstants>')
              if value then constants = value; break end
            end
          elseif version then
            local major, minor = version:match('^(%d+)%.(%d+)')
            if major and minor then
              constants = constants .. ';UNITY_' .. major .. '_' .. minor .. '_OR_NEWER'
              if tonumber(major) >= 6000 then constants = constants .. ';UNITY_6000_0_OR_NEWER;UNITY_2023_1_OR_NEWER;UNITY_2022_1_OR_NEWER'
              elseif tonumber(major) >= 2022 then constants = constants .. ';UNITY_2022_1_OR_NEWER;UNITY_2021_1_OR_NEWER'
              elseif tonumber(major) >= 2021 then constants = constants .. ';UNITY_2021_1_OR_NEWER'
              end
            end
          end

          local lines = {
            '<Project Sdk="Microsoft.NET.Sdk">',
            '  <PropertyGroup>',
            '    <TargetFramework>netstandard2.1</TargetFramework>',
            '    <LangVersion>latest</LangVersion>',
            '    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>',
            '    <EnableDefaultItems>false</EnableDefaultItems>',
            '    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>',
            '    <RestoreIgnoreFailedSources>true</RestoreIgnoreFailedSources>',
            '    <DefineConstants>' .. xml(constants) .. '</DefineConstants>',
            '  </PropertyGroup>',
            '  <ItemGroup>',
            '    <Compile Include="' .. xml(root .. '/Assets/**/*.cs') .. '" />',
            '    <Compile Include="' .. xml(root .. '/Packages/**/*.cs') .. '" />',
            '  </ItemGroup>',
            '  <ItemGroup>',
          }
          vim.list_extend(lines, references)
          vim.list_extend(lines, { '  </ItemGroup>', '</Project>', '' })
          vim.fn.writefile(lines, project_file)
          local solution_file = cache_root .. '/UnityWorkspace.slnx'
          vim.fn.writefile({
            '<Solution>',
            '  <Project Path="UnityWorkspace.csproj" />',
            '</Solution>',
            '',
          }, solution_file)
          return solution_file
        end

        vim.lsp.config('omnisharp', {
          capabilities = capabilities,
          cmd_env = (function()
            local sdk_dirs = vim.fn.glob(vim.fn.expand('~/.dotnet/sdk/*'), false, true)
            table.sort(sdk_dirs)
            local latest_sdk = sdk_dirs[#sdk_dirs]
            if not latest_sdk then return {} end
            return {
              DOTNET_ROOT = vim.fn.expand('~/.dotnet'),
              MSBuildSDKsPath = latest_sdk .. '/Sdks',
              DOTNET_MSBUILD_SDK_RESOLVER_SDKS_DIR = latest_sdk .. '/Sdks',
              DOTNET_MSBUILD_SDK_RESOLVER_SDKS_VER = vim.fs.basename(latest_sdk),
            }
          end)(),
          root_dir = function(bufnr, on_dir)
            local path = vim.api.nvim_buf_get_name(bufnr)
            local root = unity_root(path)
            if root then
              local project_file = unity_workspace(root)
              if vim.fn.executable(omnisharp_v2) == 1 then
                vim.lsp.config('omnisharp', {
                  cmd = {
                    omnisharp_v2,
                    '-s', project_file,
                    '-z',
                    '--hostPID', tostring(vim.fn.getpid()),
                    'DotNet:enablePackageRestore=false',
                    '--encoding', 'utf-8',
                    '--languageserver',
                  },
                })
              end
              on_dir(root)
            else
              local util = require('lspconfig.util')
              on_dir(util.root_pattern('*.slnx', '*.sln', '*.csproj', 'omnisharp.json')(path))
            end
          end,
          settings = {
            MsBuild = { LoadProjectsOnDemand = true },
            RoslynExtensionsOptions = { EnableAnalyzersSupport = false, EnableImportCompletion = true },
          },
        })

        -- Start OmniSharp explicitly for C# buffers. vim.lsp.start() does not
        -- resolve a function root_dir (only vim.lsp.enable() does), so resolve
        -- it here first. The Unity root callback prepares the cache project and
        -- updates `cmd`, so re-read the config after it has run.
        local function start_omnisharp(bufnr)
          local root_dir = vim.lsp.config.omnisharp.root_dir
          if type(root_dir) ~= 'function' then
            vim.lsp.start(vim.lsp.config.omnisharp, { bufnr = bufnr })
            return
          end
          root_dir(bufnr, function(dir)
            if not dir or not vim.api.nvim_buf_is_valid(bufnr) then return end
            local config = vim.deepcopy(vim.lsp.config.omnisharp)
            config.root_dir = dir
            vim.lsp.start(config, { bufnr = bufnr })
          end)
        end

        vim.api.nvim_create_autocmd('FileType', {
          group = vim.api.nvim_create_augroup('UnityCSharpLspStart', { clear = true }),
          pattern = 'cs',
          callback = function(ev)
            start_omnisharp(ev.buf)
          end,
        })

        local unity_timers = {}
        vim.api.nvim_create_autocmd('VimLeavePre', {
          callback = function()
            for buf, timer in pairs(unity_timers) do
              timer:stop()
              timer:close()
              unity_timers[buf] = nil
            end
          end,
        })
        for _, server in ipairs(servers) do
          vim.lsp.config(server, { capabilities = capabilities })
        end
        vim.lsp.enable(servers)

        vim.api.nvim_create_autocmd('LspAttach', {
          callback = function(ev)
            local client = vim.lsp.get_client_by_id(ev.data.client_id)
            local map = function(lhs, rhs, desc)
              vim.keymap.set('n', lhs, rhs, { buffer = ev.buf, desc = desc })
            end
            map('gd', vim.lsp.buf.definition, 'Goto definition')
            map('gr', vim.lsp.buf.references, 'Goto references')
            map('K', vim.lsp.buf.hover, 'Hover')

            if client and client.name:lower():find('omni', 1, true) then
              local started = vim.b[ev.buf].unity_lsp_started_at
              if started then
                local elapsed = (vim.uv or vim.loop).hrtime() / 1e9 - started
                vim.b[ev.buf].unity_lsp_started_at = nil
                local timer = unity_timers[ev.buf]
                unity_timers[ev.buf] = nil
                if timer then timer:stop(); timer:close() end
                vim.notify(('Unity C# 提示已就绪（%.1f 秒）'):format(elapsed), vim.log.levels.INFO)
                vim.api.nvim_echo({ { ('Unity C# 加载完成：%.1f 秒'):format(elapsed), 'MoreMsg' } }, false, {})
              end
            end
          end,
        })

        vim.api.nvim_create_autocmd('BufEnter', {
          group = vim.api.nvim_create_augroup('UnityCSharpLoadingStatus', { clear = true }),
          pattern = '*.cs',
          callback = function(ev)
            local path = vim.api.nvim_buf_get_name(ev.buf)
            if not unity_root(path) or vim.b[ev.buf].unity_lsp_started_at then return end

            for _, client in ipairs(vim.lsp.get_clients({ bufnr = ev.buf })) do
              if client.name:lower():find('omni', 1, true) then
                vim.notify('Unity C# 提示已就绪', vim.log.levels.INFO)
                return
              end
            end

            local uv = vim.uv or vim.loop
            vim.b[ev.buf].unity_lsp_started_at = uv.hrtime() / 1e9
            vim.notify('Unity C# 提示加载中：0 秒', vim.log.levels.INFO, { title = 'Neovim' })
            local timer = uv.new_timer()
            unity_timers[ev.buf] = timer
            timer:start(1000, 1000, vim.schedule_wrap(function()
              if not vim.api.nvim_buf_is_valid(ev.buf) then
                unity_timers[ev.buf] = nil
                timer:stop(); timer:close(); return
              end
              local started = vim.b[ev.buf].unity_lsp_started_at
              if not started then
                unity_timers[ev.buf] = nil
                timer:stop(); timer:close(); return
              end
              local elapsed = math.floor(uv.hrtime() / 1e9 - started)
              vim.api.nvim_echo({ { ('Unity C# 加载中：%d 秒'):format(elapsed), 'WarningMsg' } }, false, {})
              if elapsed >= 120 then
                vim.b[ev.buf].unity_lsp_started_at = nil
                unity_timers[ev.buf] = nil
                timer:stop(); timer:close()
                vim.notify('Unity C# 服务仍未就绪，请检查 :LspInfo 及 OmniSharp 安装', vim.log.levels.WARN)
              end
            end))
          end,
        })
        vim.schedule(function()
          local buf = vim.api.nvim_get_current_buf()
          if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == 'cs' then
            start_omnisharp(buf)
            vim.api.nvim_exec_autocmds('BufEnter', { buffer = buf })
          end
        end)
      end)
    end,
  },

  -- Autocompletion
  {
    'hrsh7th/nvim-cmp',
    dependencies = { 'L3MON4D3/LuaSnip', 'saadparwaiz1/cmp_luasnip', 'hrsh7th/cmp-nvim-lsp', 'hrsh7th/cmp-path' },
    config = function()
      configure_plugin(function()
        local cmp = require('cmp')
        local luasnip = require('luasnip')
        cmp.setup({
          snippet = { expand = function(args) luasnip.lsp_expand(args.body) end },
          mapping = cmp.mapping.preset.insert({
            ['<C-n>'] = cmp.mapping.select_next_item(),
            ['<C-p>'] = cmp.mapping.select_prev_item(),
            ['<C-Space>'] = cmp.mapping.complete(),
            ['<CR>'] = cmp.mapping.confirm({ select = true }),
          }),
          sources = { { name = 'nvim_lsp' }, { name = 'luasnip' }, { name = 'path' } },
        })
      end)
    end,
  },

  -- Pair brackets and expand paired braces onto indented lines with Enter.
  { 'windwp/nvim-autopairs', event = 'InsertEnter', opts = { check_ts = true, map_cr = true } },

  -- Request Copilot suggestions only when asked.
  {
    'zbirenbaum/copilot.lua',
    cmd = 'Copilot',
    event = 'InsertEnter',
    keys = {
      { '<C-g>', request_copilot_suggestion, mode = 'i', desc = 'Request Copilot suggestion' },
      {
        '<C-g>',
        function()
          if not copilot_buffer_is_editable() then
            return
          end
          vim.cmd('startinsert')
          vim.schedule(request_copilot_suggestion)
        end,
        mode = 'n',
        desc = 'Request Copilot suggestion',
      },
    },
    opts = {
      suggestion = {
        enabled = true,
        auto_trigger = false,
        keymap = {
          next = false,
          prev = false,
          dismiss = false,
          accept = '<C-y>',
        },
      },
      panel = { enabled = false },
      nes = { enabled = false },
    },
  },

  -- Git
  { 'lewis6991/gitsigns.nvim', opts = {} },
})

-- Hide the startup intro and routine short messages.
vim.opt.shortmess:append('AI')

-- Some terminal launchers resume their screen after Neovim's first draw.
-- Redraw once the startup screen is ready so the file buffer is visible.
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function()
    vim.schedule(function()
      vim.cmd('redraw!')
    end)
  end,
})
