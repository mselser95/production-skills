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
  @dirs = []
  @lock = Mutex.new

  # A running Puma, started by the shipped config with the slow rackup; the handle can only talk to it and stop it.
  class Server
    HOST = '127.0.0.1'

    def initialize(env)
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

  class << self
    def path(rel)
      raise ArgumentError, "#{rel} leaves the unit" if rel.start_with?('/') || rel.split('/').include?('..')

      File.join(ROOT, rel)
    end

    def read(rel) = File.read(path(rel))

    def file?(rel) = File.file?(path(rel))

    def glob(pattern) = Dir.glob(pattern, base: ROOT).sort

    def yaml(rel) = YAML.safe_load_file(path(rel), permitted_classes: [], aliases: false)

    def lib_source = glob('lib/**/*.rb').map { |rel| read(rel) }.join("\n")

    def frozen_literal_gaps
      (glob('{lib,test,gates,config,bin}/**/*.rb') + %w[config.ru Gemfile Steepfile]).reject do |rel|
        File.foreach(path(rel)).first(2).any? { |l| l.chomp == '# frozen_string_literal: true' }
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

    def inside(dir, rel)
      raise ArgumentError, 'not a sandbox directory' unless @lock.synchronize { @dirs.include?(dir) }
      raise ArgumentError, "#{rel} leaves the sandbox" if rel.start_with?('/') || rel.split('/').include?('..')

      File.join(dir, rel)
    end

    def write(dir, rel, text)
      target = inside(dir, rel)
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, text)
    end

    def symlink(dir, rel, target) = File.symlink(target, inside(dir, rel))

    def boundary(dir)
      require_relative '../../gates/boundary'
      inside(dir, '.')
      Boundary.run(dir)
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
  end

  # Threads, time, signals, the environment and a running server: the narrow handles tests may use.
  module Live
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
      raise ArgumentError, "#{name} is not an SVC_ variable" unless name.match?(/\ASVC_[A-Z_]+\z/)

      ENV[name] = value
      yield
    ensure
      ENV.delete(name)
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

  extend Live
end
