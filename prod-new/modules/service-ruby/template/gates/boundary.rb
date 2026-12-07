#!/usr/bin/env ruby
# frozen_string_literal: true

# boundary.rb [unit-dir]: the parser-backed source gate. It PARSES every Ruby file of the unit with Ripper (stdlib, no
# gems, no network); quoting, spacing, comments, heredocs and string contents cannot hide or fake anything, because
# nothing here lexes by hand. The shell/Python hermetic check only runs conservative raw-text scans next to it.
#
# Zones (lib/svc/<zone>/):   core -> nothing   orchestration -> core   shell -> core, orchestration
# config.ru and config/*.rb are shell. Every file of lib/svc/<zone>/ has ONE shape: `module Svc` / `module <Zone>` and
# nothing else at top level (plus literal require_relative lines), so no constant is ever defined or reopened
# outside the unit namespace (`class Time`, `class ::String`).
# Rules (FAIL <rule>: <file>:<line> <why>):
#   unparseable      the file does not parse
#   zone-unknown     a Ruby file under lib/ that is in no zone directory
#   zone-define      top-level code or a constant defined outside Svc::<Zone>, `class ::X`, alias/undef/BEGIN/END
#   zone-require     require/load/autoload outside the zone's allowance, non-literal, or a require_relative whose
#                    REALPATH leaves the allowed zones or the unit
#   zone-const       a constant outside the zone's allowance; `::X` is allowed only for the core value classes
#   zone-reopen      a definition that reopens a constant of another zone
#   dynamic-dispatch a call on the denylist (send, method, instance_method, bind_call, const_get, eval family, ...)
#   core-purity      core and orchestration are an ALLOWLIST: a receiverless call must be a named Kernel-level
#                    helper or a method the zone defines (rand, sleep, exit!, puts, at_exit ... fail); globals,
#                    backticks, %x fail
#   no-float         a Float literal in core/orchestration (money is Integer minor units)
#   env-one-place    ENV outside lib/svc/shell/config.rb
#   suppression      a suppression marker inside a COMMENT token (lint or type-check switches, coverage markers)
#   test-exit-green  a test source that can make the run exit green: exit/abort/at_exit/after_run/skip, SimpleCov,
#                    any Minitest constant but Minitest::Test, a class that is not a test class, a plugin file
# WHAT THIS CANNOT CATCH (documented residual, README): gem monkeypatching from a dependency, refinements loaded from
# a gem, method_missing tricks inside the allowlisted classes; test/architecture/test_boundaries.rb adds the runtime
# proof (core loads alone) and gates/run_tests.rb asserts the runner's own summary.
require 'ripper'
require_relative 'test_allowlist'

module Boundary
  ZONES = %w[core orchestration shell].freeze
  ZONE_NAME = { 'Core' => 'core', 'Orchestration' => 'orchestration', 'Shell' => 'shell' }.freeze
  ZONE_CAMEL = ZONE_NAME.invert.freeze
  MAY_USE = { 'core' => %w[core], 'orchestration' => %w[core orchestration], 'shell' => ZONES }.freeze
  VALUE_CLASSES = %w[Integer String Symbol Array Hash Regexp Struct Data Comparable StandardError ArgumentError TypeError
                     NilClass TrueClass FalseClass Range Set].freeze
  ALLOWED_CONSTS = { 'core' => VALUE_CLASSES, 'orchestration' => VALUE_CLASSES + %w[Mutex] }.freeze
  KERNEL_OK = %w[new raise format sprintf lambda proc block_given? attr_reader attr_writer attr_accessor private public protected
                 private_constant private_class_method module_function include extend freeze Integer String Array Hash
                 require_relative].freeze
  DENIED_CALLS = %w[const_get const_set const_missing const_source_location remove_const eval instance_eval class_eval
                    module_eval instance_exec class_exec module_exec send public_send __send__ method public_method
                    singleton_method instance_method instance_methods bind bind_call unbind instance_variable_get
                    instance_variable_set define_method define_singleton_method alias_method remove_method undef_method
                    autoload binding system exec spawn fork open popen require_dependency constantize safe_constantize
                    method_missing singleton_class extend_object prepend_features append_features ObjectSpace to_proc ancestors included_modules
                    prepend refine using import_methods to_sym intern].freeze
  REQUIRES = %w[require require_relative load autoload].freeze
  # Methods a RECEIVER call may name in core and orchestration (generated from the shipped zones, then frozen; the zone's
  # own methods are added at run time). Anything else fails naming the call.
  RECEIVER_OK = %w[append events span count dup fetch first freeze include? is_a? key? ljust match match? merge negative? new positive? reduce rjust
                   size synchronize to_s zero?].freeze # append/events/span: the injected journal and tracer ports
  DISPATCHERS = %w[reduce inject sum map flat_map collect each_with_object select filter reject find detect group_by sort_by min_by
                   max_by partition count tally zip public_send send __send__ try then tap instance_exec each_with_index sort max min].freeze
  NAME_BY_DATA = %w[reduce inject public_send send __send__].freeze
  OPERATOR_SYMS = %w[+ - * / <=> max min].freeze
  ALWAYS_DENIED = %w[refine using import_methods].freeze
  KERNEL_PRIVATE = Kernel.private_instance_methods.map(&:to_s).reject { |m| m.start_with?('initialize', 'respond_to_missing') }.freeze
  SUPPRESSION = /(rubocop|standard)\s*:\s*(disable|todo)|steep\s*:\s*ignore|:nocov:|sorbet\s*:\s*(ignore|false)|type\s*:\s*ignore|
                 simplecov\s*:\s*ignore|T\.unsafe|\#\s*typed\s*:|rbs\s*:\s*skip/xi
  TEST_ONLY = %w[include extend curry runnables runnable_methods after_run skip skip_until prepend to_sym intern to_proc singleton_method instance_method for_fd
                 fileno refine using import_methods].freeze
  TEST_IDENTS = (TestAllowlist::CALLS + TEST_ONLY).uniq.freeze
  TEST_CONSTS = %w[SimpleCov SystemExit CoverageFloor Kernel ObjectSpace IO Exception BasicObject].freeze
  TEST_DEFS = %w[run run_one_method runnable_methods methods_matching run_tests].freeze
  RESERVED = %w[Minitest SimpleCov Rack Puma OpenTelemetry Svc PropCheck Prop].freeze

  module_function

  def walk(node, &)
    return unless node.is_a?(Array)

    yield(node)
    node.each { |child| walk(child, &) }
  end

  def const_names(node)
    case node[0]
    when :var_ref, :const_ref then node[1][0] == :@const ? [node[1][1]] : nil
    when :top_const_ref then [node[1][1]]
    when :const_path_ref
      left = node[1].is_a?(Array) && %i[var_ref const_path_ref top_const_ref].include?(node[1][0]) ? const_names(node[1]) : nil
      left && [*left, node[2][1]]
    when :@const then [node[1]]
    end
  end

  def line_of(node)
    found = nil
    walk(node) { |n| found ||= n[2][0] if n[0].to_s.start_with?('@') && n[2].is_a?(Array) }
    found || 0
  end

  def zone_of(rel)
    parts = rel.split('/')
    return 'shell' if rel == 'config.ru' || (parts[0] == 'config' && rel.end_with?('.rb'))

    parts[0] == 'lib' && parts[1] == 'svc' && ZONES.include?(parts[2]) ? parts[2] : nil
  end

  def ident_of(call_head)
    return nil unless call_head.is_a?(Array)

    head = %i[fcall vcall].include?(call_head[0]) ? call_head[1] : call_head
    head.is_a?(Array) && %i[@ident @const].include?(head[0]) ? head : nil
  end

  # names a zone may call without a receiver: the named Kernel helpers, what the zone defines, attr_* and
  # Struct/Data members
  def own_names(trees)
    names = []
    trees.each do |tree|
      walk(tree) do |n|
        names << n[1][1] if n[0] == :def && n[1].is_a?(Array) && n[1][0] == :@ident
        names << n[3][1] if n[0] == :defs && n[3].is_a?(Array) && n[3][0] == :@ident
        next unless %i[command method_add_arg call command_call].include?(n[0])

        walk(n) { |s| names << s[1] if %i[@ident @const].include?(s[0]) && n[0] != :call && member_call?(n) && s[1].match?(/\A[a-z_]/) }
      end
    end
    names.uniq
  end

  def member_call?(node)
    text = node.flatten.grep(String)
    text.intersect?(%w[attr_reader attr_writer attr_accessor]) || text.first(4).intersect?(%w[Struct Data])
  end

  def run(root)
    Gate.new(File.expand_path(root)).run
  end

  module Sources
    def defined_names(trees)
      names = []
      trees.each do |tree|
        walk(tree) do |n|
          names << const_names(n[1]).to_a.last if %i[class module].include?(n[0]) && const_names(n[1])
          names << n[1][1][1] if n[0] == :assign && n[1][0] == :var_field && n[1][1][0] == :@const
        end
      end
      names.compact
    end

    def comments(src, rel)
      Ripper.lex(src).each do |(pos, kind, text)|
        next unless %i[on_comment on_embdoc on_embdoc_beg on_embdoc_end on___end__].include?(kind)

        fail!('suppression', rel, pos[0], "suppresses a gate: #{text.strip[0, 50]}") if text.match?(SUPPRESSION)
      end
      fail!('suppression', rel, 1, 'code after __END__ hides content from the gate') if src.match?(/^__END__$/)
    end

    def test_rules(tree, src, rel)
      dot = false
      Ripper.lex(src).each do |(pos, kind, text)|
        next if kind == :on_sp

        # a unit's own `config.load` or `log.warn` is a method call on an object; the same word as a receiverless call is Kernel's
        named = kind == :on_ident && TEST_IDENTS.include?(text) && !(dot && TestAllowlist::OUTPUT.include?(text))
        fail!('test-exit-green', rel, pos[0], "#{text} can end the run green or skip checks") if named
        dot = %w[. &.].include?(text) && %i[on_period on_op].include?(kind)
        fail!('test-exit-green', rel, pos[0], "#{text} belongs to the pinned gates") if kind == :on_const && TEST_CONSTS.include?(text)
      end
      test_allowlist(src, tree, rel)
      test_shape(tree, rel)
      mentions = paths = 0
      walk(tree) do |n|
        mentions += 1 if n[0] == :@const && n[1] == 'Minitest'
        paths += 1 if n[0] == :const_path_ref && const_names(n) == %w[Minitest Test]
        fail!('test-exit-green', rel, line_of(n), "defines #{n[1][1]}: a runner entry point") if n[0] == :def && TEST_DEFS.include?(n[1][1])
        test_definition(n, rel) if %i[class module].include?(n[0])
        test_structure(n, rel)
      end
      tree[1].each do |stmt|
        next unless rel.start_with?('test/unit/', 'test/contract/', 'test/architecture/')

        ok = %i[class module void_stmt].include?(stmt[0]) || (stmt[0] == :command && %w[require require_relative].include?(ident_of(stmt[1])&.at(1)))
        fail!('test-exit-green', rel, line_of(stmt), "top-level #{stmt[0]} in a test file (only classes, modules and requires)") unless ok
      end
      fail!('test-exit-green', rel, 1, 'Minitest may only be named as Minitest::Test') if mentions != paths
    end

    def test_structure(node, rel)
      case node[0]
      when :rescue_mod then fail!('test-exit-green', rel, line_of(node), 'a rescue modifier in a test can swallow a failed assertion')
      when :rescue then rescue_rule(node, rel)
      when :ensure then walk(node[1]) do |s|
        fail!('test-exit-green', rel, line_of(node), 'return/break/next in an ensure swallows a failure') if %i[return break next].include?(s[0])
      end
      when :call, :command_call
        meth = node[3]
        reaches = meth.is_a?(Array) && %w[include extend].include?(meth[1])
        fail!('test-exit-green', rel, line_of(node), "#{meth[1]} with a receiver reaches into another class") if reaches
      end
    end

    # rescue is allowed only for a named list of environment errors (the unit's own Svc:: domain errors):
    # bare, splat, Exception, StandardError and constants holding lists fail, so a failed assertion cannot be swallowed.
    def rescue_rule(node, rel)
      list = node[1]
      items = list.is_a?(Array) && list[0] == :mrhs_new_from_args ? [*list[1], list[2]].compact : list
      names = items.is_a?(Array) && items.all? { |e| e.is_a?(Array) && const_names(e) } ? items.map { |e| const_names(e).join('::') } : nil
      ok = names&.all? { |n| n.match?(/\A(Svc::\w+(::\w+)*)\z/) }
      return if ok

      fail!('test-exit-green', rel, line_of(node),
            'rescue in a test must name a Svc:: error (no bare, splat, Exception, StandardError or SystemCallError)')
    end

    def test_definition(node, rel)
      names = const_names(node[1]) || []
      clash = names.first.nil? || Object.const_defined?(names.first) || RESERVED.include?(names.first)
      return unless clash

      fail!('test-exit-green', rel, line_of(node[1]), "defines #{names.join('::')}, a name that exists elsewhere: a test may not reopen it")
    end
  end

  module Requires
    def literal_arg(node)
      args = node[2]
      args = args[1] if args.is_a?(Array) && args[0] == :args_add_block
      args = args[1] if args.is_a?(Array) && args[0] == :arg_paren && args[1].is_a?(Array)
      args = args[1] if args.is_a?(Array) && args[0] == :args_add_block
      lit = args.is_a?(Array) ? args.first : nil
      lit.is_a?(Array) && lit[0] == :string_literal && lit[1].length == 2 && lit[1][1][0] == :@tstring_content ? lit[1][1][1] : nil
    end

    def require_rule(node, name, line)
      text = literal_arg(node)
      if text.nil?
        fail!('zone-require', @rel, line, "#{name} with a non-literal argument in #{@zone}") if @strict || name != 'require_relative'
      elsif name == 'require_relative'
        relative_rule(text, line)
      elsif @strict
        fail!('zone-require', @rel, line, "#{@zone} may not #{name} #{text}")
      end
    end

    def relative_rule(text, line)
      path = File.expand_path(text.end_with?('.rb') ? text : "#{text}.rb", File.dirname(File.join(@root, @rel)))
      real = File.file?(path) ? File.realpath(path) : nil
      return fail!('zone-require', @rel, line, "require_relative #{text} does not exist") unless real
      return fail!('zone-require', @rel, line, "require_relative #{text} leaves the unit") unless real.start_with?("#{@real_root}/")

      target = real.delete_prefix("#{@real_root}/")
      tz = zone_of(target)
      ok = tz ? MAY_USE.fetch(@zone).include?(tz) : !@strict && target.start_with?('lib/')
      fail!('zone-require', @rel, line, "#{@zone} requires #{target}, which is not an allowed zone file") unless ok
    end
  end

  # One run over one unit: the state (root, failures, zone being walked) lives here, not in long parameter lists.
  class Gate
    include Boundary
    include Sources
    include TestAllowlist::Rules
    include TestAllowlist::Shape
    include TestAllowlist::State
    include TestAllowlist::Dispatch
    include Requires

    def initialize(root)
      @root = root
      @real_root = File.realpath(root)
      @failures = []
    end

    def fail!(rule, file, line, why) = @failures << "FAIL #{rule}: #{file}:#{line} #{why}"

    def run
      trees = parse_all
      test_tree_rules(trees)
      trees.each_key do |rel|
        unknown = rel.start_with?('lib/') && !zone_of(rel) && rel != 'lib/svc.rb'
        fail!('zone-unknown', rel, 1, 'a Ruby file under lib/ that is in no zone directory') if unknown
      end
      ZONES.each do |zone|
        group = trees.select { |rel, _| zone_of(rel) == zone }
        @own = own_names(trees.select { |rel, _| MAY_USE.fetch(zone).include?(zone_of(rel)) }.values)
        @defined = defined_names(group.values)
        group.each { |rel, tree| zone_rules(zone, rel, tree) }
      end
      @failures.uniq
    end

    def parse_all
      files = Dir.glob('**/*.{rb,ru}', base: @root).grep_v(%r{\A(vendor|coverage|\.steep|\.advisory-db|\.git)/}).sort
      files += %w[Gemfile Steepfile].select { |f| File.file?(File.join(@root, f)) }
      files.each_with_object({}) do |rel, trees|
        src = File.read(File.join(@root, rel))
        tree = Ripper.sexp(src)
        next fail!('unparseable', rel, 1, 'the file does not parse') if tree.nil?

        trees[rel] = tree
        comments(src, rel)
        test_rules(tree, src, rel) if rel.match?(%r{\Atest/(test_helper\.rb|(unit|contract|architecture)/test_\w+\.rb)\z})
        fail!('test-exit-green', rel, 1, 'a Minitest plugin file is auto-loaded by the runner') if rel.match?(%r{(\A|/)minitest/|_plugin\.rb\z})
      end
    end

    def zone_rules(zone, rel, tree)
      @zone = zone
      @rel = rel
      @strict = zone != 'shell'
      shape(tree) if rel.start_with?('lib/')
      walk(tree) { |n| node_rule(n) }
    end

    def node_rule(node)
      case node[0]
      when :class, :module then reopen_rule(node)
      when :var_ref, :const_path_ref, :top_const_ref then const_rule(node)
      when :@ident, :@const
        fail!('dynamic-dispatch', @rel, node[2][0], "#{node[1]} names a constant or method the gate cannot follow") if @strict && DENIED_CALLS.include?(node[1])
      when :@gvar then fail!('core-purity', @rel, node[2][0], "global #{node[1]} in #{@zone}") if @strict
      when :xstring_literal then fail!('core-purity', @rel, line_of(node), "a shell command in #{@zone}") if @strict
      when :@float then fail!('no-float', @rel, node[2][0], "float literal #{node[1]} in #{@zone}") if @strict
      when :alias, :var_alias, :undef, :BEGIN, :END then fail!('zone-define', @rel, line_of(node), "#{node[0]} rewrites names the gate follows") if @strict
      when :command, :fcall, :vcall, :method_add_arg
        call_rule(node)
        dispatcher_rule(node)
      when :call, :command_call
        receiver_rule(node)
        dispatcher_rule(node) if node[0] == :command_call
      when :dyna_symbol then fail!('dynamic-dispatch', @rel, line_of(node), 'a symbol built at run time names a method the gate cannot follow') if @strict
      when :args_add_block then block_symbol_rule(node)
      when :method_add_block then (@blocked ||= {}.compare_by_identity).store(node[1], true)
      when :def, :defs then def_rule(node)
      end
    end

    def receiver_rule(node)
      meth = node[3]
      return unless meth.is_a?(Array) && %i[@ident @const].include?(meth[0])

      name = meth[1]
      return fail!('zone-purity-refinement', @rel, meth[2][0], "#{name} is refused everywhere") if ALWAYS_DENIED.include?(name)
      return unless @strict && !RECEIVER_OK.include?(name) && !@own.include?(name)

      fail!('core-purity', @rel, meth[2][0], ".#{name} is not an allowed method call in #{@zone} (closed set of value-class methods and the zone's own)")
    end

    # a symbol handed to a dispatcher (reduce(:x), public_send(:x), map(&:x) ...) is a method name chosen as data
    def dispatcher_rule(node)
      return unless @strict

      head = node[0] == :method_add_arg ? node[1] : node
      meth = head.is_a?(Array) && %i[call command_call].include?(head[0]) ? head[3] : nil
      meth = node[1][1] if meth.nil? && node[0] == :command && node[1].is_a?(Array) && node[1][0] == :@ident
      return unless meth.is_a?(Array) && DISPATCHERS.include?(meth[1])

      args = { method_add_arg: node[2], command_call: node[4] }.fetch(node[0], node[2])
      name_by_data_rule(node, meth, args)
      walk(args) do |n|
        next unless n[0] == :symbol_literal

        sym = n[1][1]
        fail!('dynamic-dispatch', @rel, sym[2][0], ":#{sym[1]} passed to #{meth[1]}: not an operator symbol") unless OPERATOR_SYMS.include?(sym[1])
      end
    end

    # reduce/inject/public_send/send with a String or a variable (or anything but a symbol literal) as the METHOD NAME is a method
    # chosen as data; the type checker also notices, this gate refuses it on its own. With a block, reduce's argument is the initial
    # value and is not a name.
    def name_by_data_rule(node, meth, args)
      return unless NAME_BY_DATA.include?(meth[1]) && !@blocked&.key?(node)

      list = arg_nodes(args)
      pick = %w[reduce inject].include?(meth[1]) ? list.last : list.first
      return if pick.nil? || pick[0] == :symbol_literal

      fail!('dynamic-dispatch', @rel, line_of(node), "#{meth[1]} is given a #{pick[0]} as the method name: only a symbol literal is a name the gate can follow")
    end

    def arg_nodes(args)
      args = args[1] if args.is_a?(Array) && args[0] == :arg_paren
      args = args[1] if args.is_a?(Array) && args[0] == :args_add_block
      return [] unless args.is_a?(Array)

      args.first.is_a?(Symbol) ? [args] : args
    end

    def block_symbol_rule(node)
      sym = node[2]
      return unless @strict && sym.is_a?(Array) && sym[0] == :symbol_literal

      name = sym[1][1][1]
      return if RECEIVER_OK.include?(name) || @own.include?(name)

      fail!('core-purity', @rel, sym[1][1][2][0],
            "&:#{name} calls a method by name; not in the closed set")
    end

    def def_rule(node)
      name = node[0] == :def ? node[1] : node[3]
      return unless @strict && name.is_a?(Array) && KERNEL_PRIVATE.include?(name[1])

      fail!('zone-define', @rel, name[2][0], "def #{name[1]} shadows a Kernel method, so a receiverless call of it would pass the allowlist")
    end

    def reopen_rule(node)
      lead = node[1]
      top = lead[0] == :top_const_ref || lead.flatten.include?(:top_const_ref)
      fail!('zone-define', @rel, line_of(lead), '::-prefixed definition at any depth reopens a top-level constant') if top
      first = (const_names(lead) || []).first
      if first && first != 'Svc' && Object.const_defined?(first)
        fail!('zone-define', @rel, line_of(lead),
              "#{first} is a constant that exists outside the unit (builtin or stdlib): a zone does not define it")
      end
      names = const_names(node[1]) || []
      names = names.drop(1) if names.first == 'Svc'
      other = ZONE_NAME[names.first]
      fail!('zone-reopen', @rel, line_of(node[1]), "#{@zone} reopens a constant of #{other}") if other && other != @zone
    end

    def const_rule(node)
      names = const_names(node)
      return unless names

      top = node[0] == :top_const_ref || (node[0] == :const_path_ref && node.flatten.include?(:top_const_ref))
      names = names.drop(1) if names.first == 'Svc' && names.length > 1
      head = names.first
      line = line_of(node)
      fail!('env-one-place', @rel, line, 'ENV is read only in lib/svc/shell/config.rb') if head == 'ENV' && @rel != 'lib/svc/shell/config.rb'
      if ZONE_NAME.key?(head)
        target = ZONE_NAME.fetch(head)
        fail!('zone-const', @rel, line, "#{@zone} references #{names.join('::')} (zone #{target})") unless MAY_USE.fetch(@zone).include?(target)
      elsif @strict && top && !ALLOWED_CONSTS.fetch(@zone).include?(head)
        fail!('zone-const', @rel, line, "#{@zone} references ::#{names.join('::')}: a top-level constant outside the value classes")
      elsif @strict && !ALLOWED_CONSTS.fetch(@zone).include?(head) && !@defined.include?(head)
        fail!('zone-const', @rel, line, "#{@zone} references #{names.join('::')}, which is not in its allowlist")
      end
    end

    def call_rule(node)
      ident = ident_of(node[1])
      return unless ident

      name = ident[1]
      return if @own.include?(name) && !%w[require require_relative].include?(name)

      if REQUIRES.include?(name)
        require_rule(node, name, ident[2][0]) unless node[0] == :vcall
      elsif @strict && node[0] != :method_add_arg && !KERNEL_OK.include?(name)
        fail!('core-purity', @rel, ident[2][0], "#{name} is not an allowed call in #{@zone} (named Kernel helpers and the zone's own methods only)")
      end
    end

    # lib/svc/<zone>/*.rb: module Svc / module <Zone> and literal require lines, nothing else at top level.
    def shape(tree)
      tree[1].reject { |s| s[0] == :void_stmt }.each do |stmt|
        head = stmt[0] == :command ? ident_of(stmt[1])&.at(1) : nil
        next if head == 'require_relative' || (head == 'require' && @zone == 'shell')
        next if stmt[0] == :module && const_names(stmt[1]) && zone_module?(stmt)

        fail!('zone-define', @rel, line_of(stmt), "top level of a zone file is `module Svc; module #{ZONE_CAMEL[@zone]}` only (found #{stmt[0]})")
      end
    end

    def zone_module?(stmt)
      names = const_names(stmt[1])
      return names == ['Svc', ZONE_CAMEL[@zone]] if names.length == 2
      return false unless names == ['Svc']

      inner = stmt[2][1].reject { |s| s[0] == :void_stmt }
      inner.length == 1 && inner[0][0] == :module && const_names(inner[0][1]) == [ZONE_CAMEL[@zone]]
    end
  end
end

if $PROGRAM_NAME == __FILE__
  failures = Boundary.run(ARGV[0] || '.')
  failures.each { |f| puts f }
  puts(failures.empty? ? 'boundary: ok' : "boundary: FAIL #{failures.length}")
  exit(failures.empty? ? 0 : 1)
end
