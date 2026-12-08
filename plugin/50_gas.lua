-- ~/.config/nvim/plugin/50_gas.lua
-- Google Apps Script (glasp) integration for MiniMax / mini.nvim

local gas_group = vim.api.nvim_create_augroup("MiniMaxGoogleAppsScript", { clear = true })
local gas_types_root = vim.fn.expand("~/.local/share/types")

-- Toggle state for automatic push on save
vim.g.gas_auto_push = true

local function find_clasp_project(filepath)
  local start_dir = (filepath and filepath ~= "") and vim.fn.fnamemodify(filepath, ":p:h") or vim.fn.getcwd()
  local clasp_file = vim.fs.find(".clasp.json", {
    upward = true,
    path = start_dir,
    stop = vim.env.HOME,
  })[1]
  return clasp_file and vim.fs.dirname(clasp_file) or nil
end

local function notify(msg, level)
  level = level or "INFO"
  if _G.MiniNotify then
    _G.MiniNotify.add(msg, level or vim.log.levels.INFO)
  else
    vim.notify(msg, vim.log.levels[level] or vim.log.levels.INFO)
  end
end

local function run_glasp_cmd(subcmd, label, project_dir)
  project_dir = project_dir or find_clasp_project(vim.api.nvim_buf_get_name(0))
  if not project_dir then
    notify("Not inside a GAS project (.clasp.json not found)", "WARN")
    return
  end

  notify("glasp: " .. label .. "...", "INFO")

  -- Force macOS `open` to launch Google Chrome when running `glasp open`
  local cmd = { "glasp", subcmd }
  if subcmd == "open" and vim.fn.has("macunix") == 1 then
    cmd = {
      "sh",
      "-c",
      [[
        tmpdir=$(mktemp -d)
        trap 'rm -rf "$tmpdir"' EXIT
        printf '#!/bin/sh\n/usr/bin/open -a "Google Chrome" "$@"\n' > "$tmpdir/open"
        chmod +x "$tmpdir/open"
        PATH="$tmpdir:$PATH" glasp open
      ]],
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
          notify("glasp: " .. label .. " failed (exit " .. exit_code .. ")", "ERROR")
        end
      end)
    end,
  })
end

-- 1. Auto-create jsconfig.json and .claspignore when entering a GAS project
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
        '    "typeRoots": ["' .. gas_types_root .. '"]',
        "  }",
        "}",
      }
      vim.fn.writefile(lines, jsconfig)
    end

    -- Ensure .claspignore prevents glasp from uploading local LSP or Git files
    local ignore_file = project_dir .. "/.claspignore"
    if vim.fn.filereadable(ignore_file) == 0 then
      vim.fn.writefile({
        ".git/**",
        ".gitignore",
        ".glasp/**",
        "README.md",
        "jsconfig.json",
        "tsconfig.json",
      }, ignore_file)
    end
  end,
})

-- 2. Auto-push changes via `glasp push` whenever GAS source files are saved
vim.api.nvim_create_autocmd("BufWritePost", {
  group = gas_group,
  pattern = { "*.js", "*.ts", "*.html", "*.json" },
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

-- 3. Keymaps under <leader>G (avoids MiniMax's <leader>g Git mappings)
vim.keymap.set("n", "<leader>Gp", function()
  run_glasp_cmd("pull", "pulling")
end, { desc = "GAS: Pull from Google" })

vim.keymap.set("n", "<leader>Go", function()
  run_glasp_cmd("open", "opening in browser")
end, { desc = "GAS: Open in browser" })

vim.keymap.set("n", "<leader>GP", function()
  run_glasp_cmd("push", "pushing")
end, { desc = "GAS: Manual push" })

vim.keymap.set("n", "<leader>Gt", function()
  vim.g.gas_auto_push = not vim.g.gas_auto_push
  notify("glasp auto-push: " .. (vim.g.gas_auto_push and "ON" or "OFF"), "INFO")
end, { desc = "GAS: Toggle auto-push on save" })

vim.keymap.set("n", "<leader>Gn", function()
  if _G.MiniNotify then
    _G.MiniNotify.clear()
  end
end, { desc = "GAS: Clear notifications" })
