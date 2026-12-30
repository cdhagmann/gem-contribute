# frozen_string_literal: true

require "open3"
require "stringio"
require "rubygems/commands/contribute_command"
require "rubygems/package"

# The plugin entry point and Gem::Command are one feature. The plan keeps
# their coverage in this file rather than mirroring Gem::Commands on disk.
# rubocop:disable RSpec/SpecFilePathFormat
RSpec.describe Gem::Commands::ContributeCommand do
  let(:stdout) { StringIO.new }
  let(:stderr) { StringIO.new }
  let(:command) { described_class.new }
  let(:ui) { Gem::StreamUI.new(StringIO.new, stdout, stderr, false) }

  def invoke(*args)
    command.use_ui(ui) { command.invoke(*args) }
  end

  def repo_root
    File.expand_path("..", __dir__)
  end

  it "registers contribute with Gem::CommandManager" do
    load File.expand_path("../lib/rubygems_plugin.rb", __dir__)

    manager = Gem::CommandManager.instance

    expect(manager.command_names).to include("contribute")
    expect(manager[:contribute]).to be_a(described_class)
  end

  it "delegates a bare invocation to scan exactly once" do
    allow(GemContribute::CLI).to receive(:run).and_return(0)

    invoke

    expect(GemContribute::CLI).to have_received(:run).once.with(
      ["scan"], stdout: stdout, stderr: stderr
    )
  end

  it "forwards a verb, its arguments, and CLI flags unchanged" do
    argv = ["--refresh", "fix", "sidekiq/123", "-e"]
    allow(GemContribute::CLI).to receive(:run).and_return(0)

    invoke(*argv)

    expect(GemContribute::CLI).to have_received(:run).once.with(
      argv, stdout: stdout, stderr: stderr
    )
  end

  it "shows command usage for --help without starting a scan" do
    allow(GemContribute::CLI).to receive(:run).and_return(0)

    expect { invoke("--help") }.not_to raise_error

    expect(GemContribute::CLI).not_to have_received(:run)
    expect(stdout.string).to include("Usage: gem contribute")
    expect(stdout.string).to include("scan")
  end

  it "prints the gem-contribute version for --version and exits successfully" do
    expect { invoke("--version") }.not_to raise_error

    expect(stdout.string).to eq("gem-contribute #{GemContribute::VERSION}\n")
    expect(stderr.string).to be_empty
  end

  it "preserves a nonzero CLI status and the error stream" do
    expect { invoke("nope") }.to raise_error(Gem::SystemExitException) do |error|
      expect(error.exit_code).to eq(2)
    end

    expect(stderr.string).to include("unknown command")
    expect(stderr.string).to include("nope")
  end

  it "does not load Rooibos or ratatui_ruby from the plugin or its help" do
    _out, err, status = Open3.capture3(
      child_env,
      Gem.ruby, "-Ilib", "-e", plugin_probe_script,
      chdir: repo_root
    )

    expect(status).to be_success, err
  end

  it "registers the packaged command from an isolated gem install" do
    Dir.mktmpdir("gem-contribute-rg-") do |root|
      outside, gem_home, gem_file = prepare_isolated_install(root)

      expect(gem_package_files(gem_file)).to include(
        "lib/rubygems_plugin.rb",
        "lib/rubygems/commands/contribute_command.rb"
      )
      install_isolated_gem(gem_file, gem_home)
      expect_installed_help(gem_home, outside, %w[help commands])
      expect_installed_help(gem_home, outside, %w[contribute --help])
      expect_installed_version(gem_home, outside)
    end
  end

  # Open3 merges the hash into the current environment. Bundler variables have
  # to be explicitly cleared or the child keeps this process's checkout setup.
  def child_env(gem_home: nil)
    env = Bundler.unbundled_env
    ENV.each_key do |key|
      bundled = key.start_with?("BUNDLE_", "BUNDLER_") || %w[RUBYOPT RUBYLIB].include?(key)
      env[key] = nil if bundled
    end
    return env unless gem_home

    env["GEM_HOME"] = gem_home
    env["GEM_PATH"] = gem_home
    env["HOME"] = gem_home
    env
  end

  def plugin_probe_script
    <<~'RUBY'
      require "stringio"
      forbidden = -> { $LOADED_FEATURES.grep(/rooibos|ratatui_ruby/) }
      load File.expand_path("lib/rubygems_plugin.rb")
      abort "plugin load pulled in #{forbidden.call.join(", ")}" unless forbidden.call.empty?
      stdout = StringIO.new
      command = Gem::CommandManager.instance[:contribute]
      command.ui = Gem::StreamUI.new(StringIO.new, stdout, StringIO.new, false)
      command.invoke("--help")
      abort "help pulled in #{forbidden.call.join(", ")}" unless forbidden.call.empty?
      abort "help missing usage:\n#{stdout.string}" unless stdout.string.include?("gem contribute")
    RUBY
  end

  def prepare_isolated_install(root)
    outside = File.join(root, "outside")
    gem_home = File.join(root, "gem-home")
    FileUtils.mkdir_p([outside, gem_home])
    [outside, gem_home, build_gem(File.join(root, "build"))]
  end

  def build_gem(dest_dir)
    FileUtils.mkdir_p(dest_dir)
    gem_file = File.join(dest_dir, "gem-contribute.gem")
    run_ruby_gem!(
      ["build", File.join(repo_root, "gem-contribute.gemspec"), "--output", gem_file],
      chdir: repo_root
    )
    gem_file
  end

  def gem_package_files(gem_file)
    Gem::Package.new(gem_file).contents
  end

  def install_isolated_gem(gem_file, gem_home)
    stage_runtime_dependencies(gem_home)
    run_ruby_gem!(
      ["install", gem_file, "--install-dir", gem_home, "--ignore-dependencies", "--no-document"],
      gem_home: gem_home,
      chdir: File.dirname(gem_home)
    )
  end

  def stage_runtime_dependencies(gem_home)
    gems_dir = File.join(gem_home, "gems")
    specs_dir = File.join(gem_home, "specifications")
    FileUtils.mkdir_p([gems_dir, specs_dir])

    runtime_dependency_specs.each do |spec|
      next if spec.default_gem?

      FileUtils.cp_r(spec.full_gem_path, gems_dir)
      FileUtils.cp(spec.loaded_from, File.join(specs_dir, "#{spec.full_name}.gemspec"))
    end
  end

  def runtime_dependency_specs
    specs = []
    seen = {}
    queue = Gem.loaded_specs.fetch("gem-contribute").runtime_dependencies.map(&:name)
    until queue.empty?
      name = queue.shift
      next if seen[name]

      seen[name] = true
      spec = Gem.loaded_specs[name] || Gem::Specification.find_by_name(name)
      specs << spec
      queue.concat(spec.runtime_dependencies.map(&:name))
    end
    specs
  end

  def expect_installed_help(gem_home, dir, args)
    result = run_installed_gem(gem_home, dir, *args)

    expect(result[:status]).to be_success, "#{result[:stdout]}\n#{result[:stderr]}"
    expect(result[:stdout]).to include("contribute")
  end

  def expect_installed_version(gem_home, dir)
    result = run_installed_gem(gem_home, dir, "contribute", "--version")

    expect(result[:status]).to be_success, "#{result[:stdout]}\n#{result[:stderr]}"
    expect(result[:stdout]).to eq("gem-contribute #{GemContribute::VERSION}\n")
  end

  def run_installed_gem(gem_home, dir, *args)
    stdout, stderr, status = Open3.capture3(
      child_env(gem_home: gem_home),
      Gem.ruby, "-S", "gem", *args, "--norc",
      chdir: dir
    )
    { status: status, stdout: stdout, stderr: stderr }
  end

  def run_ruby_gem!(args, chdir:, gem_home: nil)
    env = child_env(gem_home: gem_home)
    stdout, stderr, status = Open3.capture3(
      env, Gem.ruby, "-S", "gem", *args, "--norc", chdir: chdir
    )
    return if status.success?

    raise "gem #{args.first} failed (#{status.exitstatus}):\n#{stdout}\n#{stderr}"
  end
end
# rubocop:enable RSpec/SpecFilePathFormat
