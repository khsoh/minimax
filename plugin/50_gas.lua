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

-- Find the nearest parent directory containing .clasp.json or clasp.template.json
local function find_clasp_project(filepath)
  if not filepath or filepath == "" or filepath:match("^%a+://") then
    return nil
  end
  local start_dir = vim.fn.isdirectory(filepath) == 1 and vim.fn.fnamemodify(filepath, ":p")
    or vim.fn.fnamemodify(filepath, ":p:h")
  local clasp_file = vim.fs.find({ ".clasp.json", "clasp.template.json" }, {
    upward = true,
    path = start_dir,
    stop = vim.env.HOME,
  })[1]
  return clasp_file and vim.fs.dirname(clasp_file) or nil
end

-- Find the GAS monorepo root if we are in a Git repo with an executable scripts/glaspw
local function find_gas_monorepo_root(filepath)
  if not filepath or filepath == "" or filepath:match("^%a+://") then
    return nil
  end
  local start_dir = vim.fn.isdirectory(filepath) == 1 and vim.fn.fnamemodify(filepath, ":p")
    or vim.fn.fnamemodify(filepath, ":p:h")

  local glaspw = vim.fs.find("scripts/glaspw", {
    upward = true,
    path = start_dir,
    stop = vim.env.HOME,
  })[1]
  if not glaspw or vim.fn.executable(glaspw) ~= 1 then
    return nil
  end

  local repo_root = vim.fs.dirname(vim.fs.dirname(glaspw))
  local has_git = vim.fn.isdirectory(repo_root .. "/.git") == 1 or vim.fn.filereadable(repo_root .. "/.git") == 1
  local has_layout = vim.fn.isdirectory(repo_root .. "/apps") == 1
    or vim.fn.isdirectory(repo_root .. "/lib") == 1
    or vim.fn.isdirectory(repo_root .. "/templates") == 1

  return (has_git and has_layout) and repo_root or nil
end

-- Locate scripts/glaspw upward from start_dir, or fall back to global `glasp`
local function resolve_glasp_bin(start_dir)
  local wrapper = vim.fs.find("scripts/glaspw", {
    upward = true,
    path = start_dir,
    stop = vim.env.HOME,
  })[1]
  if wrapper and vim.fn.executable(wrapper) == 1 then
    return wrapper
  end
  return "glasp"
end

-- Notification helper with automatic timeout for MiniNotify
local function notify(msg, level)
  level = level or "INFO"
  if _G.MiniNotify then
    local id = _G.MiniNotify.add(msg, level)
    local timeout = (level == "ERROR") and 8000 or 4000
    vim.defer_fn(function()
      pcall(_G.MiniNotify.remove, id)
    end, timeout)
  else
    vim.notify(msg, vim.log.levels[level] or vim.log.levels.INFO)
  end
end

-- Recursively copy template files without overwriting files already created by `glaspw create`
local function copy_template_dir(src_dir, dst_dir)
  if vim.fn.isdirectory(src_dir) == 0 then
    return
  end
  for name, ftype in vim.fs.dir(src_dir) do
    local src = src_dir .. "/" .. name
    local target_name = (name == ".env.example") and ".env" or name
    local dst = dst_dir .. "/" .. target_name

    if ftype == "directory" then
      vim.fn.mkdir(dst, "p")
      copy_template_dir(src, dst)
    elseif vim.fn.filereadable(dst) == 0 then
      vim.uv.fs_copyfile(src, dst)
    end
  end
end

-- Scaffold a new GAS project under apps/<title> or lib/<title> from anywhere
local function gas_new_project(root)
  root = root or find_gas_monorepo_root(vim.api.nvim_buf_get_name(0))
  if not root then
    notify("Not inside a GAS monorepo (Git repo + scripts/glaspw not found)", "WARN")
    return
  end

  vim.ui.select({ "apps", "lib" }, { prompt = "GAS project category:" }, function(kind)
    if not kind then
      return
    end

    vim.ui.input({ prompt = "New GAS project title: " }, function(raw_title)
      if not raw_title then
        return
      end

      local title = vim.trim(raw_title)
      if title == "" then
        return
      end

      if title:find("[/\\]") or title == "." or title == ".." then
        notify("Invalid project title (cannot contain path separators)", "ERROR")
        return
      end

      local dir = root .. "/" .. kind .. "/" .. title
      if vim.uv.fs_stat(dir) then
        notify("Project already exists: " .. kind .. "/" .. title, "WARN")
        local existing_init = dir .. "/00_Init.js"
        if vim.fn.filereadable(existing_init) == 1 then
          vim.cmd.edit(vim.fn.fnameescape(existing_init))
        end
        return
      end

      vim.fn.mkdir(dir, "p")

      local glasp_bin = resolve_glasp_bin(dir)
      notify("Creating GAS project: " .. kind .. "/" .. title .. "...", "INFO")

      local stderr_lines = {}
      vim.fn.jobstart({ glasp_bin, "create", "--type", "standalone", "--title", title }, {
        cwd = dir,
        stdout_buffered = true,
        stderr_buffered = true,
        on_stderr = function(_, data)
          if data then
            for _, line in ipairs(data) do
              if line ~= "" then
                table.insert(stderr_lines, line)
              end
            end
          end
        end,
        on_exit = function(_, exit_code)
          vim.schedule(function()
            if exit_code == 0 then
              -- Populate remaining files from templates/base and templates/<kind>
              copy_template_dir(root .. "/templates/base", dir)
              copy_template_dir(root .. "/templates/" .. kind, dir)

              local init_file = dir .. "/00_Init.js"
              if vim.fn.filereadable(init_file) == 0 then
                vim.fn.writefile({ "// @ts-check", "" }, init_file)
              end

              notify("Created " .. kind .. "/" .. title, "INFO")
              vim.cmd.edit(vim.fn.fnameescape(init_file))
            else
              local err_detail = #stderr_lines > 0 and ("\n" .. table.concat(stderr_lines, "\n")) or ""
              notify("glasp create failed (exit " .. exit_code .. ")" .. err_detail, "ERROR")
            end
          end)
        end,
      })
    end)
  end)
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

  local stderr_lines = {}
  vim.fn.jobstart(cmd, {
    cwd = project_dir,
    stdout_buffered = true,
    stderr_buffered = true,
    on_stderr = function(_, data)
      if data then
        for _, line in ipairs(data) do
          if line ~= "" then
            table.insert(stderr_lines, line)
          end
        end
      end
    end,
    on_exit = function(_, exit_code)
      vim.schedule(function()
        if exit_code == 0 then
          notify("glasp: " .. label .. " complete", "INFO")
          if subcmd == "pull" then
            vim.cmd("checktime")
          end
        else
          local err_detail = #stderr_lines > 0 and ("\n" .. table.concat(stderr_lines, "\n")) or ""
          notify(bin_name .. ": " .. label .. " failed (exit " .. exit_code .. ")" .. err_detail, "ERROR")
        end
      end)
    end,
  })
end

-- 1. Bind monorepo and subproject GAS keymaps buffer-locally on BufEnter / DirChanged
vim.api.nvim_create_autocmd({ "BufEnter", "DirChanged" }, {
  group = gas_group,
  callback = function(args)
    local buf = args.buf or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
      return
    end

    local target = (args.file and args.file ~= "") and args.file or vim.fn.getcwd()

    local map = function(lhs, rhs, desc)
      vim.keymap.set("n", lhs, rhs, { buffer = args.buf, silent = true, desc = desc })
    end

    -- Enable <leader>Gn anywhere inside a valid GAS monorepo
    local monorepo_root = find_gas_monorepo_root(target)
    if monorepo_root then
      map("<leader>Gn", function()
        gas_new_project(monorepo_root)
      end, "GAS: New project")
    end

    -- Enable subproject keymaps only inside a specific GAS project directory
    local project_dir = find_clasp_project(target)
    if not project_dir then
      return
    end

    -- Fallback: ensure jsconfig.json or tsconfig.json exists for ts_ls autocomplete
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

    -- Bind GAS keymaps strictly to this buffer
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
    if basename == "jsconfig.json" or basename == "tsconfig.json" or basename == "clasp.template.json" then
      return
    end

    local project_dir = find_clasp_project(args.file)
    if not project_dir then
      return
    end

    run_glasp_cmd("push", "pushing", project_dir)
  end,
})
