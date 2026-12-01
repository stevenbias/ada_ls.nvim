local M = {}

local ALS_EXECUTABLE = "ada_language_server"
local MIN_ALS_VERSION = "2027.0"

local function parse_version(text)
  if type(text) ~= "string" then
    return nil
  end

  local major, minor, patch = text:match("(%d+)%.(%d+)%.(%d+)")
  if major and minor and patch then
    return { tonumber(major), tonumber(minor), tonumber(patch) }
  end

  major, minor = text:match("(%d+)%.(%d+)")
  if major and minor then
    return { tonumber(major), tonumber(minor), 0 }
  end

  return nil
end

local function version_at_least(actual, minimum)
  for i = 1, 3 do
    local a = actual[i] or 0
    local b = minimum[i] or 0
    if a > b then
      return true
    end
    if a < b then
      return false
    end
  end
  return true
end

local function check_executable(cmd, opts)
  opts = opts or {}
  local found = vim.fn.executable(cmd) == 1

  if found then
    local version_cmd = opts.version_arg or "--version"
    local version_result = vim.fn.system(cmd .. " " .. version_cmd .. " 2>&1")
    local version_line = vim.split(version_result, "\n")[1] or ""
    local version = vim.trim(version_line)

    if cmd == ALS_EXECUTABLE then
      local detected = parse_version(version)
      local minimum = parse_version(MIN_ALS_VERSION)

      if detected and minimum then
        if version_at_least(detected, minimum) then
          vim.health.ok(
            string.format(
              "`%s` found (%s; supported: >= %s)",
              cmd,
              version,
              MIN_ALS_VERSION
            )
          )
        else
          vim.health.warn(
            string.format(
              "`%s` found (%s) but is older than supported minimum %s",
              cmd,
              version,
              MIN_ALS_VERSION
            )
          )
        end
      else
        vim.health.warn(
          string.format(
            "`%s` found (%s) but version could not be determined (supported: >= %s)",
            cmd,
            version,
            MIN_ALS_VERSION
          )
        )
      end
    else
      vim.health.ok(string.format("`%s` found (%s)", cmd, version))
    end

    return true
  else
    if opts.optional then
      vim.health.warn(string.format("`%s` not found", cmd), opts.advice or {})
    else
      vim.health.error(
        string.format("`%s` not found", cmd),
        opts.advice or { "Install it with your package manager" }
      )
    end
    return false
  end
end

local function check_lsp_client(als_available)
  local clients = vim.lsp.get_clients({ name = "ada_ls" })

  if #clients > 0 then
    local client = clients[1]
    local root_dir = client.config.root_dir or "unknown"
    vim.health.ok(
      string.format("Ada Language Server running (root: %s)", root_dir)
    )
    return true, client
  else
    local advice = {
      "Open an Ada file to start the server",
      "Run :Als pick_gpr if no project is selected yet",
      "Run :checkhealth vim.lsp for more LSP details",
    }
    if als_available == false then
      vim.health.warn("Ada Language Server not running", {
        "Install ada_language_server",
        "Then reopen an Ada file and rerun :checkhealth ada_ls",
      })
    else
      vim.health.error("Ada Language Server not running", advice)
    end
    return false, nil
  end
end

local function check_project_file()
  local bufname = vim.api.nvim_buf_get_name(0)

  if not bufname or bufname == "" then
    vim.health.info("No file loaded - skipping project checks")
    return
  end

  local project_file = nil
  local utils = require("ada_ls.utils")
  local conf_file = nil

  if type(utils.get_json_file) == "function" then
    conf_file = utils.get_json_file()
  end
  if not conf_file and type(utils.get_conf_file) == "function" then
    conf_file = utils.get_conf_file()
  end

  if conf_file then
    vim.health.ok("Configuration file found (" .. conf_file .. ")")
    project_file = require("ada_ls.project").decode_json_config(conf_file)
    if project_file then
      vim.health.ok(string.format("Project file found (%s)", project_file))
    end
  end

  if not conf_file then
    vim.health.warn("Configuration file not found", {
      "Run :Als pick_gpr to select a GPR file",
      "Or manually create .als.json with projectFile field",
    })
  end

  if not project_file then
    vim.health.warn("Project file (.als.json) not configured", {
      "Run :Als pick_gpr to select a GPR file",
      "Or manually create .als.json with projectFile field",
    })
  end
  return project_file
end

local function check_config()
  local ok, config = pcall(require, "ada_ls.spark.config")
  if not ok then
    vim.health.info("Using default configuration")
    return
  end

  local cfg = config.get()
  vim.health.info(string.format("proof_level = %s", tostring(cfg.proof_level)))
  vim.health.info(
    string.format("options = { %s }", table.concat(cfg.options or {}, ", "))
  )

  if
    type(cfg.proof_level) == "number"
    and cfg.proof_level >= 0
    and cfg.proof_level <= 4
  then
    vim.health.ok("Configuration is valid")
  else
    vim.health.error("Configuration has invalid proof_level (must be 0-4)")
  end
end

local function check_telescope()
  local ok = pcall(require, "telescope")
  if ok then
    vim.health.ok("telescope.nvim is installed")
  else
    vim.health.warn("telescope.nvim is not installed", {
      "Optional dependency: enables Telescope UI for :Als pick_gpr",
      "Required for :Als project_files",
    })
  end
end

function M.check()
  vim.health.start("ada_ls.nvim: Neovim version")
  if vim.fn.has("nvim-0.11") == 1 then
    local version = vim.version()
    vim.health.ok(
      string.format(
        "Neovim %d.%d.%d",
        version.major,
        version.minor,
        version.patch
      )
    )
  else
    vim.health.error(
      "Neovim >= 0.11 required",
      { "Upgrade Neovim to version 0.11 or newer" }
    )
  end

  vim.health.start("ada_ls.nvim: Project detection")
  local project_file = check_project_file()
  local alire_root = require("ada_ls.gprtools").alire_root(project_file)

  vim.health.start("ada_ls.nvim: External dependencies")
  local als_available = check_executable(ALS_EXECUTABLE, {
    advice = {
      "Install ada_language_server",
      "Required for Ada Language Server features and :Als commands",
    },
  })
  if alire_root then
    vim.health.info("Alire manages build tools for crate: " .. alire_root)
    check_executable("alr", {
      advice = {
        "Install Alire and ensure alr is available in PATH",
        "Required for :Als build and :Als clean in this Alire project",
      },
    })
  else
    check_executable("gprbuild", {
      advice = {
        "Install gprbuild (part of GNAT toolchain)",
        "Required for :Als build",
      },
    })
    check_executable("gprclean", {
      advice = {
        "Install gprclean (part of GNAT toolchain)",
        "Required for :Als clean",
      },
    })
  end
  check_executable("gnatprove", {
    optional = true,
    advice = {
      "Install gnatprove",
      "Required for :Spark prove commands",
    },
  })
  check_executable("tree-sitter", {
    optional = true,
    advice = {
      "Install the tree-sitter CLI and ensure `tree-sitter` is available in PATH",
      "Required by nvim-treesitter to build the Ada parser automatically",
      "Needed for GPR Tree-sitter highlighting when the Ada parser is missing",
    },
  })
  check_telescope()

  vim.health.start("ada_ls.nvim: Ada Language Server")
  check_lsp_client(als_available)

  vim.health.start("ada_ls.nvim: Configuration")
  check_config()

  vim.health.start("ada_ls.nvim: ALS project")
  local get_server_project = require("ada_ls.utils").get_server_project_name
  if get_server_project then
    local server_project = get_server_project()
    if server_project then
      vim.health.ok(string.format("ALS project: %s", server_project))
    else
      vim.health.info("No ALS project configured")
    end
  end

  vim.health.start("ada_ls.nvim: Plugin status")
  if vim.g.loaded_ada_ls then
    vim.health.ok("Plugin loaded")
  else
    vim.health.warn("Plugin not loaded", {
      "Ensure plugin is properly installed",
      "Check that plugin/ada_ls.lua can be found",
    })
  end
end

if os.getenv("ADA_LS_TEST_MODE") then
  M._check_executable = check_executable
  M._check_lsp_client = check_lsp_client
  M._check_project_file = check_project_file
  M._check_config = check_config
end

return M
