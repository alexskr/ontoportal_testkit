require_relative "test_helper"
require "ontoportal/testkit/docker_tasks"
require "bundler"
require "tmpdir"

module Ontoportal
  module Testkit
    class TestDockerTasks < Minitest::Test
      include EnvHelper

      HOOK_VARS = %w[
        OPTK_TEST_DOCKER_PROJECT_SUFFIX OPTK_TEST_DOCKER_PASS_ENV OPTK_TEST_DOCKER_MOUNTS OPTK_LOCAL_GEMS
        OPTK_TEST_DOCKER_CONTAINER_DEV_MODE OPTK_TEST_DOCKER_CONTAINER_BUILD
        OPTK_TEST_DOCKER_CONTAINER_MOUNT_WORKDIR OPTK_TEST_DOCKER_CONTAINER_BUNDLE_VOLUME OPTK_KEEP_CONTAINERS
      ].freeze

      FakeConfig = Struct.new(:component_name, :app_service, :backends, :dependency_services)

      def setup
        @saved_env = HOOK_VARS.to_h { |key| [key, ENV.delete(key)] }
        @tasks = DockerTasks.new
        @tasks.instance_variable_set(:@component_config, FakeConfig.new("demo", "test-container", [], []))
      end

      def teardown
        @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      end

      def call(method, *args, **kwargs)
        @tasks.send(method, *args, **kwargs)
      end

      def assert_aborts(pattern)
        _out, err = capture_io do
          assert_raises(SystemExit) { yield }
        end
        assert_match pattern, err
      end

      # --- project suffix -------------------------------------------------

      def test_scope_name_without_suffix_is_unchanged
        assert_equal "demo-fs-container", call(:compose_scope_name, key: :fs, container: true)
        assert_equal "demo-fs", call(:compose_scope_name, key: :fs, container: false)
      end

      def test_scope_name_appends_normalized_suffix
        with_env("OPTK_TEST_DOCKER_PROJECT_SUFFIX" => " Run.1 ") do
          assert_equal "demo-fs-container-run-1", call(:compose_scope_name, key: :fs, container: true)
        end
      end

      def test_blank_suffix_is_ignored
        with_env("OPTK_TEST_DOCKER_PROJECT_SUFFIX" => "  ") do
          assert_equal "demo-vo-container", call(:compose_scope_name, key: :vo, container: true)
          assert_equal [], call(:compose_down_cleanup_flags)
        end
      end

      def test_down_removes_volumes_and_local_images_only_with_suffix
        commands = []
        @tasks.define_singleton_method(:shell!) { |cmd| commands << cmd }

        call(:compose_down, files: ["base.yml"], compose_scope: "demo-fs-container", profiles: ["fs"])
        with_env("OPTK_TEST_DOCKER_PROJECT_SUFFIX" => "r1") do
          call(:compose_down, files: ["base.yml"], compose_scope: "demo-fs-container-r1", profiles: ["fs"])
        end

        assert_match(/ --profile fs down\z/, commands[0])
        assert_match(/ -p demo-fs-container-r1 .* --profile fs down -v --rmi local\z/, commands[1])
      end

      # --- defaults stay as they were -------------------------------------

      def test_run_flags_without_hooks_are_unchanged
        assert_equal "--build", call(:container_run_flags, compose_scope: "demo-fs-container")
      end

      def test_test_and_testopts_still_pass_through
        with_env("TEST" => "test/test_a.rb", "TESTOPTS" => "-n /x y/") do
          assert_equal "TEST=test/test_a.rb TESTOPTS=-n\\ /x\\ y/", call(:container_test_rake_args)
        end
      end

      # --- pass env -------------------------------------------------------

      def test_pass_env_passes_names_set_on_host_without_values
        with_env("OPTK_TEST_DOCKER_PASS_ENV" => "MY_OPT, MY_OUT ,UNSET_OPTK_VAR,EMPTY_OPTK_VAR",
          "MY_OPT" => "secret", "MY_OUT" => "/out", "UNSET_OPTK_VAR" => nil, "EMPTY_OPTK_VAR" => "") do
          assert_equal({"MY_OPT" => "secret", "MY_OUT" => "/out", "EMPTY_OPTK_VAR" => ""}, call(:pass_env_values))
          flags = call(:container_run_flags, compose_scope: "s")
          assert_equal "--build -e MY_OPT -e MY_OUT -e EMPTY_OPTK_VAR", flags
        end
      end

      def test_pass_env_uses_values_from_before_bundle_exec
        with_env("OPTK_TEST_DOCKER_PASS_ENV" => "RUBYOPT", "RUBYOPT" => "-W0 -rbundler/setup") do
          @tasks.define_singleton_method(:launch_env) { {"RUBYOPT" => "-W0"} }
          assert_equal({"RUBYOPT" => "-W0"}, call(:pass_env_values))
        end
      end

      def test_container_runs_hand_pass_env_values_to_compose
        calls = []
        @tasks.define_singleton_method(:with_container_stack) { |_key, &blk| blk.call(files: [], profiles: [], compose_scope: "s", run_flags: "-e MY_OPT") }
        @tasks.define_singleton_method(:shell!) { |cmd, env = {}| calls << [cmd, env] }
        with_env("OPTK_TEST_DOCKER_PASS_ENV" => "MY_OPT", "MY_OPT" => "v") do
          Dir.mktmpdir { |dir| Dir.chdir(dir) { call(:run_container_tests, :fs) } }
          call(:run_container_shell, :fs)
        end
        assert_equal [{"MY_OPT" => "v"}] * 2, calls.map(&:last)
        refute(calls.any? { |cmd, _| cmd.include?("MY_OPT=") })
      end

      def test_pass_env_rejects_invalid_names
        ["OK,BAD NAME", "A=1", "1A"].each do |list|
          with_env("OPTK_TEST_DOCKER_PASS_ENV" => list) do
            assert_aborts(/invalid name/) { call(:pass_env_values) }
          end
        end
      end

      # --- extra mounts ---------------------------------------------------

      def test_mounts_build_volume_flags
        with_env("OPTK_TEST_DOCKER_MOUNTS" => "/tmp/my out:/out,/data:/data:ro,/w:/w:rw") do
          assert_equal ["-v /tmp/my\\ out:/out", "-v /data:/data:ro", "-v /w:/w:rw"], call(:extra_mount_flags)
        end
      end

      def test_mounts_expand_relative_host_paths_against_component_dir
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            with_env("OPTK_TEST_DOCKER_MOUNTS" => "out:/out") do
              assert_equal ["-v #{Shellwords.escape("#{Dir.pwd}/out:/out")}"], call(:extra_mount_flags)
            end
          end
        end
      end

      def test_mounts_reject_malformed_entries
        ["/only-host", "/a:relative", "/a:/b:rx", "/a:/b:ro:extra", ":/b"].each do |entry|
          with_env("OPTK_TEST_DOCKER_MOUNTS" => entry) do
            assert_aborts(/expected host:container/) { call(:extra_mount_flags) }
          end
        end
      end

      # --- local gems -----------------------------------------------------

      def test_bundler_env_key_matches_bundler
        %w[my_gem my-gem some.gem].each do |name|
          assert_equal Bundler::Settings.key_for("local.#{name}"), call(:bundler_local_env_key, name)
        end
      end

      def test_local_gem_in_plain_checkout_mounts_only_the_checkout
        with_git_repo do |repo|
          with_env("OPTK_LOCAL_GEMS" => "my_gem=#{repo}") do
            flags = call(:local_gem_flags)
            assert_equal [
              "-v #{repo}:#{repo}:ro",
              "-e BUNDLE_LOCAL__MY_GEM=#{repo}",
              "-e BUNDLE_DISABLE_LOCAL_BRANCH_CHECK=true",
              "-e GIT_CONFIG_COUNT=1",
              "-e GIT_CONFIG_KEY_0=safe.directory",
              "-e GIT_CONFIG_VALUE_0=\\*"
            ], flags
          end
        end
      end

      def test_local_gem_worktree_also_mounts_git_common_dir
        with_git_repo do |repo|
          worktree = File.join(File.dirname(repo), "my_gem_wt")
          git(repo, "worktree", "add", "-q", "-b", "topic", worktree)
          other = File.join(File.dirname(repo), "other-gem")
          git(File.dirname(repo), "init", "-q", other)

          with_env("OPTK_LOCAL_GEMS" => "my_gem=#{worktree},other-gem=#{other}") do
            flags = call(:local_gem_flags)
            assert_includes flags, "-v #{worktree}:#{worktree}:ro"
            assert_includes flags, "-v #{repo}/.git:#{repo}/.git:ro"
            assert_includes flags, "-v #{other}:#{other}:ro"
            assert_includes flags, "-e BUNDLE_LOCAL__MY_GEM=#{worktree}"
            assert_includes flags, "-e BUNDLE_LOCAL__OTHER___GEM=#{other}"
            assert_equal 3, flags.count { |flag| flag.start_with?("-v ") }
            assert_equal 1, flags.count { |flag| flag.include?("GIT_CONFIG_COUNT") }
          end
        end
      end

      def test_local_gems_are_part_of_run_flags
        with_git_repo do |repo|
          with_env("OPTK_LOCAL_GEMS" => "my_gem=#{repo}", "OPTK_TEST_DOCKER_CONTAINER_BUILD" => "0") do
            assert call(:container_run_flags, compose_scope: "s").start_with?("-v #{repo}:#{repo}:ro -e BUNDLE_LOCAL__MY_GEM=")
          end
        end
      end

      def test_local_gems_reject_bad_entries
        ["my_gem", "my_gem=", "bad name=/x", "a;b=/x"].each do |entry|
          with_env("OPTK_LOCAL_GEMS" => entry) do
            assert_aborts(/expected gem=/) { call(:local_gem_flags) }
          end
        end
        with_env("OPTK_LOCAL_GEMS" => "my_gem=/nonexistent/optk/my_gem") do
          assert_aborts(/is not a git checkout/) { call(:local_gem_flags) }
        end
        Dir.mktmpdir do |dir|
          with_env("OPTK_LOCAL_GEMS" => "my_gem=#{dir}") do
            assert_aborts(/is not a git checkout/) { call(:local_gem_flags) }
          end
        end
      end

      private

      def with_git_repo
        Dir.mktmpdir do |tmp|
          repo = File.join(File.realpath(tmp), "my_gem")
          git(tmp, "init", "-q", repo)
          git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "--allow-empty", "-m", "init")
          yield repo
        end
      end

      def git(dir, *args)
        system("git", "-C", dir, *args, exception: true)
      end
    end
  end
end
