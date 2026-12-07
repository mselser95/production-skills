# frozen_string_literal: true

require 'fileutils'
require 'net/http'
require 'open3'
require 'rbconfig'
require 'socket'
require 'timeout'
require 'tmpdir'
require 'yaml'
require_relative 'suites'

# THE one place test code may touch the file system, a process, a signal, the environment or a thread. Test files under
# test/{unit,contract,architecture} are held by gates/boundary.rb to an ALLOWLIST (gates/test_allowlist.rb) that has no File, Dir,
# Process, Signal, ENV, Thread or IO in it: they call the NARROW, named operations below instead. Nothing here runs a command a
# caller supplies, writes outside a directory it made, or hands out a handle. This file is pinned by sha256 (a change needs the
# base-ref check) and is NOT held to the allowlist itself.
module Sandbox
  ROOT = File.expand_path('../..', __dir__)
  PROBES = {
    boundary: ['gates/boundary.rb', ROOT],
    shell_free: ['-e', <<~RUBY],
      $LOAD_PATH.unshift('lib')
      require 'svc/orchestration/ledger_service'
      shell = $LOADED_FEATURES.grep(%r{/lib/svc/shell/})
      abort("shell files loaded: \#{shell}") unless shell.empty?
      abort('Shell constant defined') if Svc.const_defined?(:Shell)
      abort('core is not loaded') unless Svc::Core.const_defined?(:Ledger)
    RUBY
    core_alone: ['-e', <<~RUBY]
      $LOAD_PATH.unshift('lib')
      require 'svc/core/ledger'
      bad = $LOADED_FEATURES.grep(%r{/lib/svc/(shell|orchestration)/})
      abort("loaded: \#{bad}") unless bad.empty?
      abort('zone leaked') if Svc.const_defined?(:Shell) || Svc.const_defined?(:Orchestration)
    RUBY
  }.freeze
  # What test code may READ from the unit: the manifests and make files the provenance and observability contracts check, and the
  # test files themselves (their verifies headers). NOT lib/: a test that can read the core can detect the canary copy.
  READABLE = %r{\A(production\.yaml|Makefile|unit\.mk|observability/[a-z-]+\.yaml|test/(unit|contract|architecture)/test_[a-z0-9_]+\.rb)\z}
  GLOBS = ['test/{unit,contract,architecture}/test_*.rb'].freeze
  ENV_KEY = /\ASVC_[A-Z0-9_]+\z/
  @dirs = []
  @lock = Mutex.new
  @memo_lock = Mutex.new

  # A running Puma, started by the shipped config with the slow rackup; the handle can only talk to it and stop it. Private to this
  # file: tests reach it through Sandbox.server, which validates the environment.
  class Server
    HOST = '127.0.0.1'

    def initialize(env)
      env.each do |key, value|
        raise ArgumentError, "environment name #{key.inspect} is not SVC_[A-Z0-9_]+" unless key.is_a?(String) && key.match?(ENV_KEY)
        raise ArgumentError, "environment value for #{key} is not a single line" unless value.is_a?(String) && !value.match?(/[\n\0]/)
      end
      server = TCPServer.new(HOST, 0)
      @port = server.addr[1]
      server.close
      @pid = Process.spawn(env.merge('SVC_PORT' => @port.to_s), 'bundle', 'exec', 'puma', '-C', File.join(__dir__, 'puma_slow.rb'),
                           %i[out err] => File::NULL, chdir: ROOT)
    end

    def get(path)
      Net::HTTP.get_response(URI("http://#{HOST}:#{@port}#{path}"))
    rescue SystemCallError
      nil
    end

    def refused?
      TCPSocket.new(HOST, @port).close
      false
    rescue Errno::ECONNREFUSED
      true
    end

    def term = Process.kill('TERM', @pid)

    def finish(seconds)
      _, status = Timeout.timeout(seconds) { Process.wait2(@pid) }
      @pid = nil
      status
    end

    def close
      return unless @pid

      Process.kill('KILL', @pid)
      Process.wait(@pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
  private_constant :Server

  class << self
    def read(rel) = File.read(unit_path(rel, READABLE))

    def file?(rel) = File.file?(unit_path(rel))

    def glob(pattern)
      raise ArgumentError, "#{pattern.inspect} is not a pattern tests may glob" unless GLOBS.include?(pattern)

      Dir.glob(pattern, base: ROOT).sort
    end

    def yaml(rel) = YAML.safe_load_file(unit_path(rel, READABLE), permitted_classes: [], aliases: false)

    # the span names the unit's code emits, and nothing else from lib/
    def span_names_in_lib
      Dir.glob('lib/**/*.rb', base: ROOT).map { |rel| File.read(File.join(ROOT, rel)) }.join("\n").scan(/'(svc\.[a-z_.]+)'/).flatten.uniq.sort
    end

    def frozen_literal_gaps
      (Dir.glob('{lib,test,gates,config,bin}/**/*.rb', base: ROOT).sort + %w[config.ru Gemfile Steepfile]).reject do |rel|
        File.foreach(File.join(ROOT, rel)).first(2).any? { |l| l.chomp == '# frozen_string_literal: true' }
      end
    end

    def probe(name)
      out, status = Open3.capture2e(RbConfig.ruby, *PROBES.fetch(name), chdir: ROOT)
      [out, status.success?]
    end

    def tmpdir(prefix = 'sandbox')
      dir = Dir.mktmpdir(prefix)
      @lock.synchronize { @dirs << dir }
      yield dir
    ensure
      @lock.synchronize { @dirs.delete(dir) }
      FileUtils.rm_rf(dir) if dir
    end

    # writes never follow a symlink and never leave the directory the sandbox made
    def write(dir, rel, text)
      target = inside(dir, rel)
      FileUtils.mkdir_p(File.dirname(target))
      real = File.realpath(File.dirname(target))
      raise ArgumentError, "#{rel} leaves the sandbox" unless real == File.realpath(dir) || real.start_with?("#{File.realpath(dir)}/")
      raise ArgumentError, "#{rel} is a symbolic link" if File.symlink?(target)

      File.open(target, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o644) { |f| f.write(text) }
    end

    # a link whose target (resolved from the link's own directory) stays inside the sandbox directory
    def symlink(dir, rel, target)
      link = inside(dir, rel)
      resolved = File.expand_path(target, File.dirname(link))
      inside_dir = resolved.start_with?("#{File.expand_path(dir)}/")
      raise ArgumentError, "link target #{target.inspect} leaves the sandbox" unless inside_dir

      File.symlink(target, link)
    end

    private

    # a path under the unit, never absolute, never traversing; `allowed` (a Regexp) narrows it further
    def unit_path(rel, allowed = nil)
      raise ArgumentError, "#{rel.inspect} is not a unit-relative path" unless rel.is_a?(String) && !rel.empty? && !rel.match?(/[\n\0]/)
      raise ArgumentError, "#{rel} leaves the unit" if rel.start_with?('/') || rel.split('/').include?('..')
      raise ArgumentError, "#{rel} is not a file tests may read" if allowed && !rel.match?(allowed)

      File.join(ROOT, rel)
    end

    def inside(dir, rel)
      raise ArgumentError, 'not a sandbox directory' unless @lock.synchronize { @dirs.include?(dir) }
      raise ArgumentError, "#{rel.inspect} is not a relative path" unless rel.is_a?(String) && !rel.empty? && !rel.match?(/[\n\0]/)
      raise ArgumentError, "#{rel} leaves the sandbox" if rel.start_with?('/') || rel.split('/').include?('..')

      File.join(dir, rel)
    end
  end

  # Drivers of the pinned gates over files the sandbox made.
  module Gates
    def boundary(dir)
      require_relative '../../gates/boundary'
      inside(dir, '.')
      Boundary.run(dir)
    end

    # the source gate with the named rule methods switched off (test/support/boundary_driver.rb)
    def boundary_off(dir, off)
      inside(dir, '.')
      out, = Open3.capture2e(RbConfig.ruby, File.join(__dir__, 'boundary_driver.rb'), dir, *off.map(&:to_s))
      out.lines.map(&:chomp)
    end

    # the source gate on a suite on disk: the same files judge_suite runs
    def boundary_of_suite(spec)
      tmpdir('suite') do |dir|
        Suites.layout(spec).each { |rel, text| write(dir, rel, text) }
        boundary(dir)
      end
    end

    # A hostile or honest suite on disk, judged by the real gates/run_tests.rb (or by it with ONE named check disabled).
    def judge_suite(spec)
      tmpdir('suite') do |dir|
        Suites.layout(spec).each { |rel, text| write(dir, rel, text) }
        FileUtils.mkdir_p(inside(dir, 'gates'))
        %w[run_tests.rb child_run.rb coverage.rb coverage_floor.rb].each do |g|
          FileUtils.cp(File.join(ROOT, 'gates', g), inside(dir, "gates/#{g}"))
        end
        mutants = spec.fetch(:disable, []).map(&:to_s)
        cmd = mutants.empty? ? [RbConfig.ruby, 'gates/run_tests.rb'] : [RbConfig.ruby, File.join(__dir__, 'mutant_driver.rb'), *mutants]
        out, status = Open3.capture2e(*cmd, chdir: dir)
        [out, status.success?]
      end
    end

    def coverage_problems(line, branch)
      require_relative '../../gates/run_tests'
      RunTests.coverage_problems('line' => line, 'branch' => branch)
    end

    # [] when the frozen Minitest name list (gates/test_allowlist.rb) still covers the installed Minitest, else what drifted
    def minitest_drift
      require_relative '../../gates/test_allowlist'
      mods = [Minitest::Test, Minitest::Assertions, Minitest::Runnable, Minitest::Reportable, Minitest::Test::LifecycleHooks]
      own = mods.flat_map { |m| m.instance_methods(false) + m.private_instance_methods(false) }.map(&:to_s).grep(/\A[a-z_][a-zA-Z0-9_]*[?!]?\z/)
      unclassified = own.grep_v(/\A(assert|refute)/) - TestAllowlist::STATE_CALLS - TestAllowlist::STATE_ALLOWED
      problems = own.reject { |n| TestAllowlist::MINITEST_NAMES.include?(n) }.map { |n| "#{n} is a Minitest method missing from MINITEST_NAMES" }
      problems += unclassified.map { |n| "#{n} is a new Minitest method on neither STATE_CALLS nor STATE_ALLOWED" }
      stale = Minitest::VERSION != TestAllowlist::MINITEST_VERSION
      problems << "MINITEST_NAMES was generated for #{TestAllowlist::MINITEST_VERSION}, installed #{Minitest::VERSION}" if stale
      problems
    end
  end

  # Threads, time, signals, the environment and a running server: the narrow handles tests may use.
  module Live
    def memo(key)
      @memo_lock.synchronize { (@memo ||= {})[key] ||= yield }
    end

    def parallel_map(items, width)
      items.each_slice(width).flat_map { |batch| batch.map { |item| Thread.new { yield item } }.map(&:value) }
    end

    def async(&) = Thread.new(&)

    def within(seconds, &) = Timeout.timeout(seconds, &)

    def wait_until(seconds)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      until (found = yield)
        raise 'timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
      found
    end

    def with_env(name, value)
      raise ArgumentError, "#{name.inspect} is not an SVC_ variable" unless name.is_a?(String) && name.match?(ENV_KEY)
      raise ArgumentError, "the value for #{name} is not a single line" unless value.is_a?(String) && !value.match?(/[\n\0]/)

      ENV[name] = value
      yield
    ensure
      ENV.delete(name) if name.is_a?(String) && name.match?(ENV_KEY)
    end

    # SIGUSR2 with a handler that hands :previous over; the handler is put back whatever happens.
    def user2_chain
      handed = Queue.new
      Signal.trap('USR2') { handed << :previous }
      yield handed
    ensure
      Signal.trap('USR2', 'DEFAULT')
    end

    def send_user2 = Process.kill('USR2', Process.pid)

    def server(token:, **env)
      srv = Server.new(env.transform_keys { |k| "SVC_#{k.to_s.upcase}" }.merge('SVC_WRITE_TOKEN' => token))
      yield srv
    ensure
      srv&.close
    end
  end

  extend Gates
  extend Live
end
