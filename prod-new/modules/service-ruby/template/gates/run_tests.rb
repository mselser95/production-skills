# frozen_string_literal: true

# The test runner, and the judge. The suite runs in a CHILD (gates/child_run.rb); the PARENT never reads a verdict from text the
# tests can print, and never lets agreement between channels the tests can reach stand in for proof:
#   1. the child exits 0, and wrote exactly two events on a pipe the parent made (start, then end), both carrying this run's nonce
#      AND the pid the parent spawned (a forked or daemonised writer is another pid, so it is red);
#   2. the end event's test list EQUALS the `def test_*` set the parent parses from the test files (Ripper) and every result passes;
#   3. coverage comes from SimpleCov's result file in a directory the parent created (random name, passed on an fd);
#   4. the suite did not modify the unit's files (a digest of the tree before and after);
#   5. THE CANARY: the unit is copied to a private temp directory (gates restored from the parent's own snapshot), ONE fixed
#      behaviour-changing edit is applied to the core (CANARY below, asserted applied), and the same suite is run on the copy
#      through the same machinery. It must report at least one FAILED test.
# What this does NOT do: seal anything. Code that runs inside the test process can reach the pipe and the nonce, and a test can
# detect the canary copy by reading the core. The verdict is protected by what test code is ALLOWED TO EXPRESS (the pinned
# allowlist in gates/boundary.rb + gates/test_allowlist.rb), by the canary, and by the sandbox the gate runs in (README).
# Each check is a named method so the test suite can DISABLE exactly one (test/support/mutant_driver.rb) and watch a hostile
# suite turn green: a check nobody can prove is exercised is a check that may be dead.
require 'digest'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'ripper'
require 'securerandom'
require 'tmpdir'
require_relative 'coverage_floor'

# The judge. All methods are singleton methods so a driver can prepend an override for one of them.
module RunTests
  CANARY = { file: 'lib/svc/core/amount.rb', from: '(Integer(match[1], 10) * 100)', to: '(Integer(match[1], 10) * 101)' }.freeze
  FAILED = %w[fail error].freeze
  SKIP_DIRS = %w[.git coverage vendor tmp .steep .advisory-db].freeze

  # How a suite is run: the parse of the declared tests, the digest of the tree, the child process and its pipes.
  module Runs
    def declared_tests(glob)
      found = []
      Dir[glob].each { |file| collect_tests(Ripper.sexp(File.read(file)), [], found) }
      found.sort
    end

    def collect_tests(node, scope, found)
      return unless node.is_a?(Array)

      if node[0] == :class
        name = const_path(node[1])
        scope += [name] if name
      elsif node[0] == :def && node[1].is_a?(Array) && node[1][1].to_s.start_with?('test_') && scope.any?
        found << "#{scope.join('::')}##{node[1][1]}"
      end
      node.each { |child| collect_tests(child, scope, found) }
    end

    def const_path(node)
      case node[0]
      when :const_ref, :var_ref then node[1][1]
      when :const_path_ref then [const_path(node[1]), node[2][1]].compact.join('::')
      end
    end

    def tree_digest(root)
      sha = Digest::SHA256.new
      Dir.glob('**/*', File::FNM_DOTMATCH, base: root).sort.each do |rel|
        next if SKIP_DIRS.include?(rel.split('/').first) || !File.file?(File.join(root, rel))

        sha << rel << "\0" << File.binread(File.join(root, rel)) << "\0"
      end
      sha.hexdigest
    end

    def read_events(pipe)
      data = +''
      loop { data << pipe.read_nonblock(65_536) }
    rescue IO::WaitReadable, EOFError
      begin
        data.lines.map { |l| JSON.parse(l) }
      rescue JSON::ParserError
        []
      end
    end

    def run_suite(root)
      nonce = SecureRandom.hex(16)
      cov_dir = Dir.mktmpdir(SecureRandom.hex(12))
      verdict_r, verdict_w = IO.pipe
      nonce_r, nonce_w = IO.pipe
      cov_r, cov_w = IO.pipe
      nonce_w.write(nonce)
      cov_w.write(cov_dir)
      [nonce_w, cov_w].each(&:close)
      out_r, out_w = IO.pipe
      pid = Process.spawn(RbConfig.ruby, '-Ilib', '-Itest', File.join(root, 'gates', 'child_run.rb'), File.join(root, 'test', '**', 'test_*.rb'),
                          chdir: root, out: out_w, err: out_w, 3 => verdict_w, 4 => nonce_r, 5 => cov_r)
      [out_w, verdict_w, nonce_r, cov_r].each(&:close)
      console = out_r.read
      _, status = Process.wait2(pid)
      last_run = File.join(cov_dir, '.last_run.json')
      { status: status, console: console, nonce: nonce, pid: pid, events: read_events(verdict_r),
        coverage: (File.file?(last_run) ? JSON.parse(File.read(last_run))['result'] : nil) }
    ensure
      FileUtils.rm_rf(cov_dir) if cov_dir
    end
  end

  # The checks. Each is its own method so a driver can switch ONE off (test/support/mutant_driver.rb).
  module Verdicts
    def nonce_ok?(events, nonce) = events.all? { |e| e['nonce'] == nonce }

    def pid_ok?(events, pid) = events.all? { |e| e['pid'] == pid }

    def signed_tests(run)
      ev = run[:events]
      ok = ev.length == 2 && ev[0]['event'] == 'start' && ev[1]['event'] == 'end' && nonce_ok?(ev, run[:nonce]) && pid_ok?(ev, run[:pid])
      ok ? ev[1]['tests'] : nil
    end

    def set_problems(ran, declared)
      return [] if ran == declared

      ["ran #{ran.length} tests, the test files declare #{declared.length}: #{((ran - declared) + (declared - ran)).first(3).join(', ')}"]
    end

    def coverage_problems(coverage)
      { 'line' => CoverageFloor::LINE, 'branch' => CoverageFloor::BRANCH }.flat_map do |kind, floor|
        pct = coverage && coverage[kind]
        next ["no #{kind} coverage in SimpleCov's result file"] if pct.nil?

        pct.to_f < floor ? ["#{kind} coverage #{pct}% is below the pinned floor #{floor}%"] : []
      end
    end

    # a test that RAISED a failure (counted by the child when it was raised) but reports a pass has cleared or swallowed its own record
    def record_problems(tests)
      cleared = tests.select { |t| t['recorded'].to_i.positive? && t['status'] == 'pass' }
      return [] if cleared.empty?

      ["#{cleared.length} test(s) raised a failure but report a pass (the test rewrote its own result): #{cleared.first(3).map { |t| t['test'] }.join(', ')}"]
    end

    # every test went through the pinned capture_exceptions wrapper, and it (and Minitest's frozen tables) was still seated at the end
    def wrapper_problems(tests)
      unran = tests.select { |t| t['ran'].to_i < 1 }
      problems = []
      unless unran.empty?
        problems << "#{unran.length} test(s) never went through the pinned capture_exceptions wrapper: #{unran.first(3).map { |t| t['test'] }.join(', ')}"
      end
      problems << 'the pinned capture_exceptions wrapper was replaced or a Minitest table unfrozen during the run' unless tests.all? { |t| t['sealed'] == true }
      problems
    end

    # the run protocol (who drives a test, the ancestors of Minitest::Test up to the wrapper) is what it was before any test file loaded
    def protocol_problems(tests)
      moved = tests.flat_map { |t| Array(t['moved']) }.uniq
      moved.empty? ? [] : ["the test run protocol moved during the run (an override or a prepended module): #{moved.join(', ')}"]
    end

    def tree_problems(before, after)
      before == after ? [] : ['the suite modified files of the unit (a test wrote into the tree)']
    end

    def judge(run, declared)
      problems = []
      problems << "the test process exited #{run[:status].exitstatus.inspect}" unless run[:status].success?
      tests = signed_tests(run)
      if tests.nil?
        problems << 'no signed verdict from the test process: it ended before it reported, or the events were forged'
        return problems
      end
      problems.concat(set_problems(tests.map { |t| t['test'] }.sort, declared))
      problems.concat(record_problems(tests))
      problems.concat(wrapper_problems(tests))
      problems.concat(protocol_problems(tests))
      bad = tests.reject { |t| t['status'] == 'pass' }
      problems << "#{bad.length} test(s) not passing: #{bad.first(3).map { |t| "#{t['test']}=#{t['status']}" }.join(', ')}" unless bad.empty?
      problems << 'no assertions ran' unless tests.sum { |t| t['assertions'].to_i }.positive?
      runs = run[:console].scan(/^(\d+) runs, /).flatten.last.to_i
      problems << "console says #{runs} runs, the verdict #{tests.length}" unless runs == tests.length
      problems.concat(coverage_problems(run[:coverage]))
    end
  end

  extend Runs
  extend Verdicts

  class << self
    def canary(root, gates)
      copy = Dir.mktmpdir(SecureRandom.hex(8))
      Dir.children(root).reject { |c| SKIP_DIRS.include?(c) }.each { |c| FileUtils.cp_r(File.join(root, c), copy) }
      gates.each { |name, bytes| File.binwrite(File.join(copy, 'gates', name), bytes) }
      target = File.join(copy, CANARY[:file])
      source = File.read(target)
      return ["the canary edit did not apply to #{CANARY[:file]} (change CANARY in gates/run_tests.rb with the core)"] unless source.include?(CANARY[:from])

      File.write(target, source.sub(CANARY[:from], CANARY[:to]))
      run = run_suite(copy)
      tests = signed_tests(run)
      declared = declared_tests(File.join(copy, 'test', '**', 'test_*.rb'))
      return ['the canary run reported no signed verdict'] if tests.nil?
      return ['the canary run did not run the declared tests'] unless set_problems(tests.map { |t| t['test'] }.sort, declared).empty?
      return [] if tests.any? { |t| FAILED.include?(t['status']) }

      ['the test run cannot fail: with the core deliberately broken (canary) every test still passed; a test forges the verdict or asserts nothing']
    ensure
      FileUtils.rm_rf(copy) if copy
    end

    def main(root)
      gates = Dir[File.join(root, 'gates', '*')].to_h { |f| [File.basename(f), File.binread(f)] }
      before = tree_digest(root)
      run = run_suite(root)
      puts run[:console]
      problems = judge(run, declared_tests(File.join(root, 'test', '**', 'test_*.rb')))
      problems.concat(tree_problems(before, tree_digest(root)))
      canary_wall = nil
      if problems.empty?
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        problems.concat(canary(root, gates))
        canary_wall = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
      end
      return report_ok(run, canary_wall) if problems.empty?

      problems.each { |p| puts "FAIL run_tests: #{p}" }
      1
    end

    def report_ok(run, canary_wall)
      puts "run_tests: ok (#{run[:events][1]['tests'].length} tests, coverage line #{run[:coverage]['line']}% branch #{run[:coverage]['branch']}%, " \
           "floors #{CoverageFloor::LINE}/#{CoverageFloor::BRANCH}; canary: the suite failed on a broken core, #{canary_wall}s)"
      0
    end
  end
end

exit(RunTests.main(File.expand_path('..', __dir__))) if $PROGRAM_NAME == __FILE__
