# frozen_string_literal: true

require "rubygems/command"

module Gem
  module Commands
    # `gem contribute` — RubyGems adapter over GemContribute::CLI.
    #
    # Bare invocation runs `scan`. This command keeps that default on its own,
    # including if the standalone binary later treats an empty argument list
    # as a TUI launch.
    class ContributeCommand < Gem::Command
      def initialize
        super(
          "contribute",
          "Find and contribute to the open-source Ruby gems your project depends on."
        )
      end

      def usage
        "#{program_name} [COMMAND] [ARGS]"
      end

      def arguments
        "COMMAND       Optional gem-contribute verb (default: scan)"
      end

      def description
        <<~DESC
          Runs gem-contribute verbs. With no command, scans ./Gemfile.lock.

          Commands: init, scan, issues, config, auth, fork, open, fix, submit.

          Flags such as --refresh, -e, -a, and --no-comment are forwarded
          to gem-contribute.
        DESC
      end

      def execute
        require "gem_contribute"

        status = GemContribute::CLI.run(forwarded_arguments, stdout: ui.outs, stderr: ui.errs)
        terminate_interaction(status) unless status.zero?
      end

      private

      # Gem::Command parses the whole argument list before #execute and rejects
      # options it does not own. Drop OptionParser's built-in `--version`
      # switch and stop at the first positional or unknown flag so `fix
      # sidekiq/123 -e`, `--refresh`, and `--version` reach the CLI parser.
      def handle_options(args)
        parser.base.long.delete("version")
        args = add_extra_args(args)
        check_deprecated_options(args)
        @options = @defaults.dup
        parser.raise_unknown = false
        parser.order!(args)
        @options[:args] = args
      end

      def forwarded_arguments
        args = options[:args]
        return ["scan"] if args.nil? || args.empty?

        args
      end
    end
  end
end
