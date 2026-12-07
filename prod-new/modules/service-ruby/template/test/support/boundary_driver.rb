# frozen_string_literal: true

# Runs the source gate (gates/boundary.rb) on a sandbox directory with the named rule methods switched off, so a test can show that
# a hostile file that is red turns green when exactly that rule is gone. Reached only through Sandbox.boundary_off.
require File.expand_path('../../gates/boundary', __dir__)

dir = ARGV.shift
ARGV.each do |name|
  rule = name.to_sym
  abort "Boundary::Gate has no #{rule}: the rule was renamed" unless Boundary::Gate.method_defined?(rule) || Boundary::Gate.private_method_defined?(rule)

  Boundary::Gate.prepend(Module.new { define_method(rule) { |*, **, &_block| nil } })
end
puts Boundary.run(dir)
