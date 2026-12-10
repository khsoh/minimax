-- ~/.config/nvim/plugin/50_gas.lua
-- Google Apps Script (glasp) integration for MiniMax / mini.nvim

local gas_group = vim.api.nvim_create_augroup("MiniMaxGoogleAppsScript", { clear = true })
local gas_types_root = vim.fn.expand("~/.local/share/types")

-- Toggle state for automatic push on save
vim.g.gas_auto_push = false

-- Register codedocs.nvim on disk without loading its Lua modules at startup
vim.pack.add({ Config.gh("jeangiraldoo/codedocs.nvim") })

local codedocs_loaded = false
local function generate_gas_jsdoc()
  if not codedocs_loaded then
    require("codedocs").setup({})
    codedocs_loaded = true
  end
  vim.cmd("Codedocs")
end

-- Find the nearest parent directory containing .clasp.json
local function find_clasp_project(filepath)
  if not filepath or filepath == "" or filepath:match("^%a+://") then
    return nil
  end
  local start_dir = vim.fn.isdirectory(filepath) == 1 and vim.fn.fnamemodify(filepath, ":p")
    or vim.fn.fnamemodify(filepath, ":p:h")
  local clasp_file = vim.fs.find(".clasp.json", {
    upward = true,
    path = start_dir,
    stop = vim.env.HOME,
  })[1]
  return clasp_file and vim.fs.dirname(clasp_file) or nil
end

-- Locate scripts/glaspw upward from project_dir, or fall back to global `glasp`
local function resolve_glasp_bin(project_dir)
  local wrapper = vim.fs.find("scripts/glaspw", {
    upward = true,
    path = project_dir,
    stop = vim.env.HOME,
  })[1]
  if wrapper and vim.fn.executable(wrapper) == 1 then
    return wrapper
  end
  return "glasp"
end

-- Notification helper compatible with both mini.notify (string keys) and vim.notify
local function notify(msg, level)
  level = level or "INFO"
  if _G.MiniNotify then
    _G.MiniNotify.add(msg, level or vim.log.levels.INFO)
  else
    vim.notify(msg, vim.log.levels[level] or vim.log.levels.INFO)
  end
end

-- Run glasp commands asynchronously inside the GAS project directory
local function run_glasp_cmd(subcmd, label, project_dir)
  project_dir = project_dir or find_clasp_project(vim.api.nvim_buf_get_name(0))
  if not project_dir then
    notify("Not inside a GAS project (.clasp.json not found)", "WARN")
    return
  end

  local glasp_bin = resolve_glasp_bin(project_dir)
  local bin_name = vim.fn.fnamemodify(glasp_bin, ":t")
  notify(bin_name .. ": " .. label .. "...", "INFO")

  -- Force macOS `open` to launch Google Chrome when running `glasp open`
  local cmd = { glasp_bin, subcmd }
  if subcmd == "open" and vim.fn.has("macunix") == 1 then
    cmd = {
      "sh",
      "-c",
      string.format(
        [[
          tmpdir=$(mktemp -d)
          trap 'rm -rf "$tmpdir"' EXIT
          printf '#!/bin/sh\n/usr/bin/open -a "Google Chrome" "$@"\n' > "$tmpdir/open"
          chmod +x "$tmpdir/open"
          PATH="$tmpdir:$PATH" %q open
        ]],
        glasp_bin
      ),
    }
  end

  vim.fn.jobstart(cmd, {
    cwd = project_dir,
    stdout_buffered = true,
    stderr_buffered = true,
    on_exit = function(_, exit_code)
      vim.schedule(function()
        if exit_code == 0 then
          notify("glasp: " .. label .. " complete", "INFO")
          if subcmd == "pull" then
            vim.cmd("checktime")
          end
        else
          notify(bin_name .. ": " .. label .. " failed (exit " .. exit_code .. ")", "ERROR")
        end
      end)
    end,
  })
end

-- 1. Auto-create jsconfig.json and .claspignore, and buffer-local keymaps when entering a GAS project
vim.api.nvim_create_autocmd({ "BufEnter", "DirChanged" }, {
  group = gas_group,
  callback = function(args)
    local project_dir = find_clasp_project(args.file)
    if not project_dir then
      return
    end

    -- Ensure jsconfig.json or tsconfig.json exists for ts_ls autocomplete
    local jsconfig = project_dir .. "/jsconfig.json"
    local tsconfig = project_dir .. "/tsconfig.json"
    if vim.fn.filereadable(jsconfig) == 0 and vim.fn.filereadable(tsconfig) == 0 then
      local lines = {
        "{",
        '  "compilerOptions": {',
        '    "target": "ES2022",',
        '    "lib": ["ES2022"],',
        '    "checkJs": true,',
        '    "typeRoots": ["' .. gas_types_root .. '"]',
        "  }",
        "}",
      }
      vim.fn.writefile(lines, jsconfig)
    end

    -- Ensure .claspignore excludes local config, template, credentials, and git metadata
    local ignore_file = project_dir .. "/.claspignore"
    if vim.fn.filereadable(ignore_file) == 0 then
      vim.fn.writefile({
        ".git/**",
        ".gitignore",
        ".glasp/**",
        "README.md",
        "jsconfig.json",
        "tsconfig.json",
        "clasp.template.json",
      }, ignore_file)
    end

    -- Bind GAS keymaps strictly to this buffer (keeps Node.js buffers untouched)
    if args.buf and vim.api.nvim_buf_is_valid(args.buf) then
      local map = function(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { buffer = args.buf, silent = true, desc = desc })
      end

      map("<leader>Gd", generate_gas_jsdoc, "GAS: Generate JSDoc")
      map("<leader>Gp", function()
        run_glasp_cmd("pull", "pulling", project_dir)
      end, "GAS: glasp pull")
      map("<leader>GP", function()
        run_glasp_cmd("push", "pushing", project_dir)
      end, "GAS: glasp push")
      map("<leader>Go", function()
        run_glasp_cmd("open", "opening in Chrome", project_dir)
      end, "GAS: glasp open")
      map("<leader>Gt", function()
        vim.g.gas_auto_push = not vim.g.gas_auto_push
        notify("GAS auto-push: " .. (vim.g.gas_auto_push and "ON" or "OFF"), "INFO")
      end, "GAS: Toggle auto-push on save")
      map("<leader>Gn", function()
        if _G.MiniNotify then
          _G.MiniNotify.clear()
        end
      end, "GAS: Clear notifications")
    end
  end,
})

-- 2. Optional auto-push changes on save (active only when vim.g.gas_auto_push == true)
vim.api.nvim_create_autocmd("BufWritePost", {
  group = gas_group,
  pattern = { "*.js", "*.ts", "*.html", "*.json", "appsscript.json" },
  callback = function(args)
    if not vim.g.gas_auto_push then
      return
    end

    local basename = vim.fn.fnamemodify(args.file, ":t")
    if basename == "jsconfig.json" or basename == "tsconfig.json" then
      return
    end

    local project_dir = find_clasp_project(args.file)
    if not project_dir then
      return
    end

    run_glasp_cmd("push", "pushing", project_dir)
  end,
})
