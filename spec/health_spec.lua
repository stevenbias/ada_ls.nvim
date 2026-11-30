local stub = require("luassert.stub")
local common = require("spec.helpers.common")

describe("ada_ls.health", function()
  local health

  before_each(function()
    common.cleanup_packages()
    common.setup_vim_globals()
    common.setup_vim_health()
    rawset(vim, "version", function()
      return { major = 0, minor = 11, patch = 0 }
    end)
    health = require("ada_ls.health")
  end)

  after_each(function()
    common.cleanup_packages()
  end)

  describe("check", function()
    before_each(function()
      vim.fn.has = stub.new().returns(1)
      vim.fn.executable = stub.new().returns(1)
      vim.fn.system = stub.new().returns("gprbuild 24.0.0\n")
      vim.lsp.get_clients = stub.new().returns({})
      rawset(vim.api, "nvim_buf_get_name", stub.new().returns(""))
      vim.g.loaded_ada_ls = nil
      rawset(package.loaded, "ada_ls.spark.config", {
        get = function()
          return { proof_level = 0, options = { 1 } }
        end,
      })
      rawset(package.loaded, "ada_ls.utils", {
        get_conf_file = function()
          return nil
        end,
        get_server_project_name = function()
          return nil
        end,
      })
      rawset(package.loaded, "ada_ls.project", {
        decode_json_config = function()
          return nil, nil, nil
        end,
      })
    end)

    it("runs all health checks", function()
      health.check()
      assert.is_true(#vim.health.start.calls >= 5)
    end)

    it("checks ada_language_server executable", function()
      health.check()

      assert.stub(vim.fn.executable).was_called_with("ada_language_server")
    end)

    it("checks tree-sitter executable", function()
      health.check()

      assert.stub(vim.fn.executable).was_called_with("tree-sitter")
    end)

    describe("build tool dependencies", function()
      local directory
      local root
      local selected_project
      local original_cwd

      before_each(function()
        directory = os.tmpname()
        os.remove(directory)
        root = directory .. "/my crate"
        vim.call("mkdir", root .. "/projects", "p")
        vim.call("writefile", {}, root .. "/alire.toml")
        vim.fs = require("vim.fs")
        -- Busted's module paths are relative to the repository directory.
        require("ada_ls.gprtools")
        original_cwd = vim.call("getcwd")
        selected_project = root .. "/projects/main.gpr"
        rawset(vim.api, "nvim_buf_get_name", function()
          return root .. "/src/main.adb"
        end)
        common.setup_utils_mock({ conf_file = root .. "/.als.json" })
        rawset(package.loaded, "ada_ls.project", {
          decode_json_config = function()
            return selected_project, "", {}
          end,
        })
        vim.fn.executable = stub.new(nil, nil, function(cmd)
          return (cmd == "gprbuild" or cmd == "gprclean") and 0 or 1
        end)
      end)

      after_each(function()
        vim.call("chdir", original_cwd)
        vim.call("delete", directory, "rf")
      end)

      local function assert_gpr_required()
        assert.stub(vim.fn.executable).was_called_with("gprbuild")
        assert.stub(vim.fn.executable).was_called_with("gprclean")
        assert.stub(vim.fn.executable).was_not_called_with("alr")
        assert.is_true(
          common.find_stub_call(vim.health.error, "`gprbuild` not found")
        )
        assert.is_true(
          common.find_stub_call(vim.health.error, "`gprclean` not found")
        )
      end

      it("accepts Alire without globally installed GPR tools", function()
        vim.fn.system = stub.new().returns("alr 2.1.0\n")

        health.check()

        assert.stub(vim.fn.executable).was_called_with("alr")
        assert.stub(vim.fn.executable).was_not_called_with("gprbuild")
        assert.stub(vim.fn.executable).was_not_called_with("gprclean")
        assert.is_true(common.find_stub_call(vim.health.ok, "`alr` found"))
        assert.is_true(common.find_stub_call(vim.health.info, root))
      end)

      it("reports missing Alire without falling back to GPR tools", function()
        vim.fn.executable = stub.new().returns(0)

        health.check()

        assert.is_true(
          common.find_stub_call(vim.health.error, "`alr` not found")
        )
        assert.stub(vim.fn.executable).was_not_called_with("gprbuild")
        assert.stub(vim.fn.executable).was_not_called_with("gprclean")
      end)

      it(
        "detects Alire from the selected project outside the working directory",
        function()
          vim.call("chdir", directory)

          health.check()

          assert.stub(vim.fn.executable).was_called_with("alr")
          assert.is_true(common.find_stub_call(vim.health.info, root))
        end
      )

      it("uses the nearest manifest for nested crates", function()
        local nested_root = root .. "/projects"
        vim.call("writefile", {}, nested_root .. "/alire.toml")

        health.check()

        assert.is_true(
          common.find_stub_call(vim.health.info, "crate: " .. nested_root)
        )
      end)

      it(
        "requires GPR tools for a selected non-Alire project even inside a crate",
        function()
          selected_project = directory .. "/other.gpr"
          vim.call("chdir", root)

          health.check()

          assert_gpr_required()
        end
      )

      it(
        "retains GPR requirements and project warnings with no selection",
        function()
          selected_project = nil
          vim.call("chdir", root)

          health.check()

          assert_gpr_required()
          assert.is_true(
            common.find_stub_call(vim.health.warn, "not configured")
          )
        end
      )

      it("does not infer a crate from an empty project path", function()
        selected_project = ""
        vim.call("chdir", root)

        health.check()

        assert_gpr_required()
      end)

      it("ignores directories named alire.toml", function()
        vim.call("delete", root .. "/alire.toml")
        vim.call("mkdir", root .. "/alire.toml", "p")

        health.check()

        assert_gpr_required()
      end)
    end)

    it("reports ok when telescope.nvim is installed", function()
      rawset(package.loaded, "telescope", {})

      health.check()

      assert.is_true(
        common.find_stub_call(vim.health.ok, "telescope.nvim is installed")
      )
    end)

    it("reports warn when telescope.nvim is not installed", function()
      local original_loaded = package.loaded["telescope"]
      local original_preload = package.preload["telescope"]

      rawset(package.loaded, "telescope", nil)
      rawset(package.preload, "telescope", function()
        error("module not found")
      end)

      health.check()

      local telescope_warn_call = nil
      for _, call in ipairs(vim.health.warn.calls or {}) do
        if call.vals[1] == "telescope.nvim is not installed" then
          telescope_warn_call = call
          break
        end
      end

      assert.is_true(
        common.find_stub_call(
          vim.health.warn,
          "telescope.nvim is not installed"
        )
      )

      assert.is_true(telescope_warn_call ~= nil)
      assert.is_true(type(telescope_warn_call.vals[2]) == "table")
      assert.is_true(
        telescope_warn_call.vals[2][1]
          == "Optional dependency: enables Telescope UI for :Als pick_gpr"
      )
      assert.is_true(
        telescope_warn_call.vals[2][2] == "Required for :Als project_files"
      )

      rawset(package.loaded, "telescope", original_loaded)
      rawset(package.preload, "telescope", original_preload)
    end)

    it("reports Neovim >= 0.11 as ok", function()
      vim.fn.has = stub.new().returns(1)
      health.check()
      assert.is_true(common.find_stub_call(vim.health.ok, "Neovim"))
    end)

    it("reports Neovim < 0.11 as error", function()
      vim.fn.has = stub.new().returns(0)
      health.check()
      assert.is_true(common.find_stub_call(vim.health.error, "0.11"))
    end)

    it("reports plugin loaded when flag is set", function()
      vim.g.loaded_ada_ls = true
      health.check()
      assert.is_true(common.find_stub_call(vim.health.ok, "Plugin loaded"))
    end)

    it("reports plugin not loaded when flag is nil", function()
      vim.g.loaded_ada_ls = nil
      health.check()
      assert.is_true(
        common.find_stub_call(vim.health.warn, "Plugin not loaded")
      )
    end)

    it("reports ok when server project is configured", function()
      common.setup_utils_mock({ server_project = "my_project.gpr" })
      health.check()
      assert.is_true(common.find_stub_call(vim.health.ok, "ALS project:"))
    end)

    it("reports info when no server project configured", function()
      common.setup_utils_mock()
      health.check()
      assert.is_true(
        common.find_stub_call(vim.health.info, "No ALS project configured")
      )
    end)
  end)

  if os.getenv("ADA_LS_TEST_MODE") then
    describe("_check_executable", function()
      it("returns true and reports ok when found", function()
        vim.fn.executable = stub.new().returns(1)
        vim.fn.system = stub.new().returns("gprbuild 24.0.0\n")

        local result = health._check_executable("gprbuild")

        assert.is_true(result)
        assert.stub(vim.health.ok).was_called()
        local call_args = vim.health.ok.calls[1].vals
        assert.matches("gprbuild", call_args[1])
        assert.matches("24.0.0", call_args[1])
      end)

      it("warns when ada_language_server is older than supported", function()
        vim.fn.executable = stub.new().returns(1)
        vim.fn.system = stub.new().returns("ada_language_server 2026.1\n")

        local result = health._check_executable("ada_language_server")

        assert.is_true(result)
        assert.stub(vim.health.warn).was_called()
        local call_args = vim.health.warn.calls[1].vals
        assert.matches("older than supported minimum 2027.0", call_args[1])
      end)

      it(
        "reports ok when ada_language_server meets supported version",
        function()
          vim.fn.executable = stub.new().returns(1)
          vim.fn.system = stub.new().returns("ada_language_server 2027.0\n")

          local result = health._check_executable("ada_language_server")

          assert.is_true(result)
          assert.stub(vim.health.ok).was_called()
          local call_args = vim.health.ok.calls[1].vals
          assert.matches("supported: >= 2027.0", call_args[1])
        end
      )

      it("warns when ada_language_server version is unparsable", function()
        vim.fn.executable = stub.new().returns(1)
        vim.fn.system =
          stub.new().returns("ada_language_server version unknown\n")

        local result = health._check_executable("ada_language_server")

        assert.is_true(result)
        assert.stub(vim.health.warn).was_called()
        local call_args = vim.health.warn.calls[1].vals
        assert.matches("version could not be determined", call_args[1])
      end)

      it(
        "returns false and errors when required executable not found",
        function()
          vim.fn.executable = stub.new().returns(0)

          local result = health._check_executable("gprbuild")

          assert.is_false(result)
          assert.stub(vim.health.error).was_called()
          local call_args = vim.health.error.calls[1].vals
          assert.matches("gprbuild", call_args[1])
        end
      )

      it(
        "returns false and warns when optional executable not found",
        function()
          vim.fn.executable = stub.new().returns(0)

          local result =
            health._check_executable("gnatprove", { optional = true })

          assert.is_false(result)
          assert.stub(vim.health.warn).was_called()
          local call_args = vim.health.warn.calls[1].vals
          assert.matches("gnatprove", call_args[1])
        end
      )

      it("uses provided advice for optional executables", function()
        vim.fn.executable = stub.new().returns(0)

        health._check_executable("tree-sitter", {
          optional = true,
          advice = {
            "Install the tree-sitter CLI and ensure `tree-sitter` is available in PATH",
          },
        })

        local call_args = vim.health.warn.calls[1]
        local advice = call_args.vals[2]
        assert.is_table(advice)
        assert.matches("tree%-sitter CLI", advice[1])
      end)

      it("uses custom version_arg when provided", function()
        vim.fn.executable = stub.new().returns(1)
        vim.fn.system = stub.new().returns("custom version 1.0\n")

        health._check_executable("my_tool", { version_arg = "-v" })

        assert.stub(vim.fn.system).was_called()
        local call_args = vim.fn.system.calls[1].vals
        assert.matches("-v", call_args[1])
      end)

      it("uses default advice when not provided", function()
        vim.fn.executable = stub.new().returns(0)

        health._check_executable("missing_tool")

        local call_args = vim.health.error.calls[1]
        local advice = call_args.vals[2]
        assert.is_table(advice)
        assert.matches("package manager", advice[1])
      end)
    end)

    describe("_check_lsp_client", function()
      it("returns true and client when ada_ls is running", function()
        local mock_client = {
          name = "ada_ls",
          config = { root_dir = "/project/root" },
        }
        vim.lsp.get_clients = stub.new().returns({ mock_client })

        local ok, client = health._check_lsp_client()

        assert.is_true(ok)
        assert.equals(mock_client, client)
        assert.stub(vim.health.ok).was_called()
      end)

      it("reports 'unknown' when root_dir is nil", function()
        local mock_client = { name = "ada_ls", config = {} }
        vim.lsp.get_clients = stub.new().returns({ mock_client })

        health._check_lsp_client()

        local call_args = vim.health.ok.calls[1].vals
        assert.matches("unknown", call_args[1])
      end)

      it("returns false when no ada_ls client", function()
        vim.lsp.get_clients = stub.new().returns({})

        local ok, client = health._check_lsp_client()

        assert.is_false(ok)
        assert.is_nil(client)
        assert.stub(vim.health.error).was_called()
      end)

      it("warns instead of errors when executable is unavailable", function()
        vim.lsp.get_clients = stub.new().returns({})

        local ok, client = health._check_lsp_client(false)

        assert.is_false(ok)
        assert.is_nil(client)
        assert.stub(vim.health.warn).was_called()
        assert.is_false(common.find_stub_call(vim.health.error, "not running"))
      end)
    end)

    describe("_check_project_file", function()
      it("reports info when no buffer loaded", function()
        rawset(vim.api, "nvim_buf_get_name", stub.new().returns(""))

        health._check_project_file()

        assert.stub(vim.health.info).was_called()
        local call_args = vim.health.info.calls[1].vals
        assert.matches("No file loaded", call_args[1])
      end)

      it("reports ok when .als.json found with project file", function()
        rawset(
          vim.api,
          "nvim_buf_get_name",
          stub.new().returns("/project/main.adb")
        )
        common.setup_utils_mock({ conf_file = "/project/.als.json" })
        rawset(package.loaded, "ada_ls.project", {
          decode_json_config = function()
            return "/project/test.gpr", "", {}
          end,
        })

        health._check_project_file()

        assert.is_true(
          common.find_stub_call(vim.health.ok, "Configuration file found")
        )
        assert.is_true(
          common.find_stub_call(vim.health.ok, "Project file found")
        )
      end)

      it("reports warn when .als.json not found", function()
        rawset(
          vim.api,
          "nvim_buf_get_name",
          stub.new().returns("/project/main.adb")
        )
        common.setup_utils_mock()

        health._check_project_file()

        assert.is_true(
          common.find_stub_call(vim.health.warn, "Configuration file not found")
        )
      end)

      it("reports warn when project file not in config", function()
        rawset(
          vim.api,
          "nvim_buf_get_name",
          stub.new().returns("/project/main.adb")
        )
        common.setup_utils_mock({ conf_file = "/project/.als.json" })
        rawset(package.loaded, "ada_ls.project", {
          decode_json_config = function()
            return nil, nil, nil
          end,
        })

        health._check_project_file()

        assert.is_true(common.find_stub_call(vim.health.warn, "not configured"))
      end)
    end)

    describe("_check_config", function()
      it("reports info when spark.config fails to load", function()
        rawset(package.loaded, "ada_ls.spark.config", nil)
        rawset(package.preload, "ada_ls.spark.config", function()
          error("module not found")
        end)

        health._check_config()

        assert.stub(vim.health.info).was_called()
        local call_args = vim.health.info.calls[1].vals
        assert.matches("Using default configuration", call_args[1])
      end)

      it("reports ok when proof_level is valid", function()
        rawset(package.loaded, "ada_ls.spark.config", {
          get = function()
            return { proof_level = 2, options = { 1, 3 } }
          end,
        })

        health._check_config()

        assert.is_true(
          common.find_stub_call(vim.health.ok, "Configuration is valid")
        )
      end)

      it("reports error when proof_level is invalid", function()
        rawset(package.loaded, "ada_ls.spark.config", {
          get = function()
            return { proof_level = "bad", options = {} }
          end,
        })

        health._check_config()

        assert.is_true(
          common.find_stub_call(vim.health.error, "invalid proof_level")
        )
      end)
    end)
  end
end)
