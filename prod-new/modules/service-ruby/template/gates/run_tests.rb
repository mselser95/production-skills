# frozen_string_literal: true

# The test runner, and the judge. The suite runs in a CHILD (gates/child_run.rb); the PARENT never reads a verdict from text the
# tests can print, and never lets agreement between channels the tests can reach stand in for proof:
#   1. the child exits 0, and wrote exactly two events on a pipe the parent made (start, then end), both carrying this run's nonce;
#   2. the end event's test list EQUALS the `def test_*` set the parent parses from the test files (Ripper) and every result passes;
#   3. coverage comes from SimpleCov's result file in a directory the parent created with a random name and passed on an fd;
#   4. the suite did not modify the unit's files (a digest of the tree before and after);
#   5. THE CANARY: the unit is copied to a private temp directory (gates restored from the parent's own snapshot), ONE fixed
#      behaviour-changing edit is applied to the core (CANARY below, asserted applied), and the same suite is run on the copy
#      through the same machinery. It must report at least one FAILED test. A suite that stays green on the canary forges its
#      verdict or asserts nothing, and is red. This holds even if every source rule and the nonce check are bypassed.
# What the canary does not show: that EVERY test can fail. A test that asserts nothing real is not caught while any other test
# notices the canary. It is one seeded fault, not mutation testing (README).
require 'digest'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'ripper'
require 'securerandom'
require 'tmpdir'
require_relative 'coverage_floor'

CANARY = { file: 'lib/svc/core/amount.rb', from: '(Integer(match[1], 10) * 100)', to: '(Integer(match[1], 10) * 101)' }.freeze
FAILED = %w[fail error].freeze
SKIP_DIRS = %w[.git coverage vendor tmp .steep .advisory-db].freeze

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
  data.lines.map { |l| JSON.parse(l) }
rescue JSON::ParserError
  []
end

def run_suite(root)
  nonce = SecureRandom.hex(16)
  cov_dir = Dir.mktmpdir("svc-cov-#{SecureRandom.hex(8)}-")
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
  { status: status, console: console, nonce: nonce, events: read_events(verdict_r),
    coverage: (File.file?(last_run) ? JSON.parse(File.read(last_run))['result'] : nil) }
ensure
  FileUtils.rm_rf(cov_dir) if cov_dir
end

def signed_tests(run)
  ev = run[:events]
  ok = ev.length == 2 && ev[0]['event'] == 'start' && ev[1]['event'] == 'end' && ev.all? { |e| e['nonce'] == run[:nonce] }
  ok ? ev[1]['tests'] : nil
end

def judge(run, declared)
  problems = []
  problems << "the test process exited #{run[:status].exitstatus.inspect}" unless run[:status].success?
  tests = signed_tests(run)
  if tests.nil?
    problems << 'no signed verdict from the test process: it ended before it reported, or the events were forged'
    return problems
  end
  ran = tests.map { |t| t['test'] }.sort
  unless ran == declared
    problems << "ran #{ran.length} tests, the test files declare #{declared.length}: #{((ran - declared) + (declared - ran)).first(3).join(', ')}"
  end
  bad = tests.reject { |t| t['status'] == 'pass' }
  problems << "#{bad.length} test(s) not passing: #{bad.first(3).map { |t| "#{t['test']}=#{t['status']}" }.join(', ')}" unless bad.empty?
  problems << 'no assertions ran' unless tests.sum { |t| t['assertions'].to_i }.positive?
  runs = run[:console].scan(/^(\d+) runs, /).flatten.last.to_i
  problems << "console says #{runs} runs, the verdict #{tests.length}" unless runs == tests.length
  { 'line' => CoverageFloor::LINE, 'branch' => CoverageFloor::BRANCH }.each do |kind, floor|
    pct = run[:coverage] && run[:coverage][kind]
    problems << "no #{kind} coverage in SimpleCov's result file" if pct.nil?
    problems << "#{kind} coverage #{pct}% is below the pinned floor #{floor}%" if pct && pct.to_f < floor
  end
  problems
end

def canary(root, gates)
  copy = Dir.mktmpdir('svc-canary-')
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
  return ['the canary run did not run the declared tests'] unless tests.map { |t| t['test'] }.sort == declared
  return [] if tests.any? { |t| FAILED.include?(t['status']) }

  ['the test run cannot fail: with the core deliberately broken (canary) every test still passed; a test forges the verdict or asserts nothing']
ensure
  FileUtils.rm_rf(copy) if copy
end

root = File.expand_path('..', __dir__)
gates = Dir[File.join(root, 'gates', '*')].to_h { |f| [File.basename(f), File.binread(f)] }
before = tree_digest(root)
run = run_suite(root)
puts run[:console]
problems = judge(run, declared_tests(File.join(root, 'test', '**', 'test_*.rb')))
problems << 'the suite modified files of the unit (a test wrote into the tree)' unless tree_digest(root) == before
canary_wall = nil
if problems.empty?
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  problems.concat(canary(root, gates))
  canary_wall = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
end
if problems.empty?
  puts "run_tests: ok (#{run[:events][1]['tests'].length} tests, coverage line #{run[:coverage]['line']}% branch #{run[:coverage]['branch']}%, " \
       "floors #{CoverageFloor::LINE}/#{CoverageFloor::BRANCH}; canary: the suite failed on a broken core, #{canary_wall}s)"
else
  problems.each { |p| puts "FAIL run_tests: #{p}" }
  exit 1
end
