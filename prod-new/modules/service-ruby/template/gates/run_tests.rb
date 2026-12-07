# frozen_string_literal: true

# The test runner, and the judge. The suite runs in a CHILD (gates/child_run.rb). The PARENT requires four things to agree
# and never reads a verdict from text the tests can print:
#   1. the child's exit status is 0;
#   2. a JSON record carrying this run's NONCE arrived on a pipe the parent created (inherited as fd 3; the nonce was
#      sent on fd 4 and lives in a local of the reporter); a test cannot forge it without naming the constructs that
#      gates/boundary.rb refuses in test sources;
#   3. the record's test list EQUALS the set of `def test_*` methods the parent finds by parsing the test files with Ripper
#      (so a test that never ran, or a run of fewer or invented tests, fails) and every result is a pass;
#   4. line and branch coverage come from SimpleCov's own result file in a directory the parent made, never from stdout,
#      and are at or above the floors in gates/coverage_floor.rb.
# The console summary is printed for people and only cross-checked (runs must match the record).
require 'json'
require 'open3'
require 'rbconfig'
require 'ripper'
require 'securerandom'
require 'tmpdir'
require_relative 'coverage_floor'

def declared_tests(glob)
  found = []
  Dir[glob].each do |file|
    tree = Ripper.sexp(File.read(file))
    collect_tests(tree, [], found)
  end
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

def read_verdict(pipe)
  data = +''
  loop do
    data << pipe.read_nonblock(65_536)
  rescue IO::WaitReadable, EOFError
    break
  end
  data.lines.map { |l| JSON.parse(l) }.last
end

root = Dir.pwd
glob = File.expand_path('../test/**/test_*.rb', __dir__)
nonce = SecureRandom.hex(16)
cov_dir = Dir.mktmpdir('svc-coverage')
verdict_r, verdict_w = IO.pipe
nonce_r, nonce_w = IO.pipe
nonce_w.write(nonce)
nonce_w.close
out_r, out_w = IO.pipe
pid = Process.spawn({ 'SVC_COVERAGE_DIR' => cov_dir }, RbConfig.ruby, '-Ilib', '-Itest', File.expand_path('child_run.rb', __dir__), glob,
                    chdir: root, out: out_w, err: out_w, 3 => verdict_w, 4 => nonce_r)
[out_w, verdict_w, nonce_r].each(&:close)
console = out_r.read
_, status = Process.wait2(pid)
puts console
problems = []
problems << "the test process exited #{status.exitstatus.inspect}" unless status.success?
record = begin
  read_verdict(verdict_r)
rescue JSON::ParserError
  nil
end
if record.nil? || record['nonce'] != nonce
  problems << 'no signed verdict from the test process: it ended before it reported, or the record was forged'
else
  tests = record['tests']
  ran = tests.map { |t| t['test'] }.sort
  declared = declared_tests(glob)
  unless ran == declared
    diff = ((ran - declared) + (declared - ran)).first(3).join(', ')
    problems << "ran #{ran.length} tests, the test files declare #{declared.length}: #{diff}"
  end
  problems << 'no test ran' if tests.empty?
  bad = tests.reject { |t| t['status'] == 'pass' }
  problems << "#{bad.length} test(s) not passing: #{bad.first(3).map { |t| "#{t['test']}=#{t['status']}" }.join(', ')}" unless bad.empty?
  problems << 'no assertions ran' unless tests.sum { |t| t['assertions'].to_i }.positive?
  console_runs = console.scan(/^(\d+) runs, /).flatten.last.to_i
  problems << "console says #{console_runs} runs, the record #{tests.length}" unless console_runs == tests.length
end
last_run = File.join(cov_dir, '.last_run.json')
result = File.file?(last_run) ? JSON.parse(File.read(last_run))['result'] : nil
{ 'line' => CoverageFloor::LINE, 'branch' => CoverageFloor::BRANCH }.each do |kind, floor|
  pct = result && result[kind]
  problems << "no #{kind} coverage in SimpleCov's result file" if pct.nil?
  problems << "#{kind} coverage #{pct}% is below the pinned floor #{floor}%" if pct && pct.to_f < floor
end
FileUtils.rm_rf(cov_dir)
if problems.empty?
  puts "run_tests: ok (#{record['tests'].length} tests, coverage line #{result['line']}% branch #{result['branch']}%, " \
       "floors #{CoverageFloor::LINE}/#{CoverageFloor::BRANCH})"
else
  problems.each { |p| puts "FAIL run_tests: #{p}" }
  exit 1
end
