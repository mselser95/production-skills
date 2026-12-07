# frozen_string_literal: true

# Runs gates/run_tests.rb of the CURRENT directory with the named checks switched off, so a test can show that a hostile suite
# that is red turns green when exactly those checks are gone (a check no suite can make the difference for may be dead). Test code
# reaches this only through Sandbox.judge_suite; nothing in the shipped gates can switch a check off.
require File.join(Dir.pwd, 'gates', 'run_tests')

OFF = { 'nonce' => [:nonce_ok?, true], 'pid' => [:pid_ok?, true], 'set' => [:set_problems, []], 'canary' => [:canary, []],
        'tree' => [:tree_problems, []], 'coverage' => [:coverage_problems, []],
        'record' => [:record_problems, []],
        'wrapper' => [:wrapper_problems, []],
        'protocol' => [:protocol_problems, []] }.freeze
ARGV.each do |name|
  method, value = OFF.fetch(name) { abort "unknown check #{name}" }
  abort "gates/run_tests.rb has no #{method}: the check was renamed" unless RunTests.respond_to?(method)

  RunTests.singleton_class.prepend(Module.new { define_method(method) { |*| value } })
end
exit(RunTests.main(Dir.pwd))
