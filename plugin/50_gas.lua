-- ~/.config/nvim/plugin/50_gas.lua
-- Google Apps Script (glasp) integration for MiniMax / mini.nvim

local gas_group = vim.api.nvim_create_augroup("MiniMaxGoogleAppsScript", { clear = true })
local gas_types_root = vim.fn.expand("~/.local/share/types")

-- Optional toggle state if you ever want to pause auto-pushing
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
  if _G.MiniNotify then
    _G.MiniNotify.add(msg, level or vim.log.levels.INFO)
  else
    vim.notify(msg, level or vim.log.levels.INFO)
  end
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
        '    "target": "ES2019",',
        '    "lib": ["ES2019"],',
        '    "typeRoots": ["' .. gas_types_root .. '"]',
        "  }",
        "}",
      }
      vim.fn.writefile(lines, jsconfig)
    end

    -- Ensure .claspignore prevents glasp from uploading local LSP config files
    local ignore_file = project_dir .. "/.claspignore"
    if vim.fn.filereadable(ignore_file) == 0 then
      vim.fn.writefile({ "jsconfig.json", "tsconfig.json" }, ignore_file)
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

    notify("glasp: pushing...", vim.log.levels.INFO)

    vim.fn.jobstart({ "glasp", "push" }, {
      cwd = project_dir,
      stdout_buffered = true,
      stderr_buffered = true,
      on_exit = function(_, exit_code)
        vim.schedule(function()
          if exit_code == 0 then
            notify("glasp: push complete", vim.log.levels.INFO)
          else
            notify("glasp: push failed (exit " .. exit_code .. ")", vim.log.levels.ERROR)
          end
        end)
      end,
    })
  end,
})
