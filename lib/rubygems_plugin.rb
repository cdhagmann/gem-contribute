# frozen_string_literal: true

# RubyGems loads this file for unrelated `gem` commands too. Register only;
# the command class and gem-contribute load when this command actually runs.
require "rubygems/command_manager"

Gem::CommandManager.instance.register_command(:contribute)
