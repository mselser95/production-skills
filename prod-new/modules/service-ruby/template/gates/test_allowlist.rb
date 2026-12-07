# frozen_string_literal: true

# The allowlist for test sources (test/test_helper.rb and test/{unit,contract,architecture}/test_*.rb), enforced by
# gates/boundary.rb. Pinned by sha256 (scripts/service-ruby-check.sh): widening it is a change to the TCB, which the base-ref check
# catches. A constant a test names must be (a) defined by the unit under lib/, (b) defined in the same file, in test/test_helper.rb
# or in test/support/ (the one place allowed to touch files, processes, signals, the environment and threads: Sandbox), or (c) one
# of CONSTS below. Everything else is refused, and REFUSED are the ones refused by name with a clear message.
module TestAllowlist
  CONSTS = %w[
    Minitest::Test Integer Float Rational BigDecimal String Symbol Array Hash Set Range Struct Data Comparable Time Date Regexp
    Object StringIO JSON IOError ArgumentError NameError PropCheck Rack::MockRequest OpenTelemetry::SDK
  ].freeze
  REFUSED = %w[Process File Dir IO FileUtils Kernel ObjectSpace Ripper RubyVM Fiddle TracePoint Binding Marshal Signal Thread GC
               Socket Open3 Pathname Tempfile ENV ARGV].freeze
  # Every instance method (public or private) of Minitest::Test, its modules, Object and Kernel in the pinned Minitest, plus the
  # run-protocol names by hand. A test class may not define one of these (so it cannot override Minitest's protocol); it may
  # define test_*, setup, teardown and helpers with any OTHER name. Regenerate with the Minitest version change: the drift row in
  # test/architecture/test_test_allowlist.rb fails when MINITEST_VERSION is not the installed one.
  MINITEST_VERSION = '6.1.0'
  MINITEST_NAMES = %w[
    __callee__ __dir__ __id__ __method__ __send__ _synchronize
    abort after_setup after_teardown assert assert_empty assert_equal
    assert_in_delta assert_in_epsilon assert_includes assert_instance_of assert_kind_of assert_match
    assert_nil assert_operator assert_output assert_path_exists assert_pattern assert_predicate
    assert_raises assert_respond_to assert_same assert_silent assert_throws assertions
    at_exit autoload autoload? before_setup before_teardown binding
    block_given? caller caller_locations capture_exceptions capture_io capture_subprocess_io
    catch class class_name clone define_singleton_method diff
    display dup enum_for eql? equal? error?
    eval exception_details exec exit exit! extend
    fail fail_after failure failures flunk fork
    format freeze frozen? gem gem_original_require gets
    global_variables hash i_suck_and_my_tests_are_order_dependent! initialize initialize_clone initialize_copy
    initialize_dup inspect instance_eval instance_exec instance_of? instance_variable_defined?
    instance_variable_get instance_variable_set instance_variables instance_variables_to_inspect is_a? iterator?
    itself jruby? kind_of? lambda load local_variables
    location loop make_my_diffs_pretty! message metadata metadata?
    method method_missing methods mri? mu_pp mu_pp_for_diff
    name neuter_exception new_exception nil? no_warning_require object_id
    open osx? p parallelize_me! pass passed?
    pp print printf private_methods proc protected_methods
    public_method public_methods public_send putc puts raise
    rand readline readlines refute refute_empty refute_equal
    refute_in_delta refute_in_epsilon refute_includes refute_instance_of refute_kind_of refute_match
    refute_nil refute_operator refute_path_exists refute_pattern refute_predicate refute_respond_to
    refute_same remove_instance_variable require require_relative respond_to? respond_to_missing?
    result_code run runnable_methods sanitize_exception select send
    set_trace_func setup singleton_class singleton_method singleton_method_added singleton_method_removed
    singleton_method_undefined singleton_methods skip skip_until skipped? sleep
    spawn sprintf srand syscall system tap
    teardown test then things_to_diff throw time
    time_it to_enum to_s trace_var trap untrace_var
    warn windows? with_info_handler yield_self
  ].freeze
  SHAPE_OK = %w[setup teardown].freeze
  # The framework's own record of a run: a test may not read or change it (a teardown that clears `failures` turns a red test
  # green). Every non-assertion Minitest::Test/Runnable/Assertions/Reportable/LifecycleHooks method of the pinned Minitest, bar
  # flunk, name, message, diff, mu_pp and setup/teardown definitions; and the ivars Minitest keeps its state in.
  STATE_CALLS = %w[_synchronize after_setup after_teardown before_setup before_teardown capture_exceptions capture_io
                   capture_subprocess_io class_name error? exception_details fail_after failure failures location metadata metadata?
                   mu_pp_for_diff neuter_exception new_exception pass passed? result_code run sanitize_exception skip skip_until skipped?
                   things_to_diff time time_it assertions].freeze
  # the non-assertion Minitest methods a test MAY name (everything else the pinned Minitest defines is in STATE_CALLS: a drift row
  # fails when Minitest grows a method on neither list)
  STATE_ALLOWED = %w[flunk name message diff mu_pp setup teardown initialize].freeze
  FRAMEWORK_IVARS = %w[@NAME @failures @assertions @time @metadata @passed @skipped @klass @source_location].freeze
  VISIBILITY = %w[private protected public].freeze
  STRING = %r{/proc|/dev/fd|/tmp/}
  REQUIRES = %r{\A(test_helper|support/[a-z_]+|svc(/[a-z_]+)+|json|stringio|set|date|time|bigdecimal|prop_check|rack/mock_request|minitest/autorun)\z}
  DEFINERS = %w[class module].freeze
  CLASSY = %i[class module].freeze
  DEFS = %i[def defs].freeze
  REQUIRE_NAMES = %w[require require_relative].freeze
  OUTPUT = %w[load warn puts print p printf putc pp].freeze # allowed WITH a receiver: a unit method or a StringIO, never Kernel's
  CALLS = %w[open system exec spawn fork exit exit! abort at_exit trap load autoload send public_send __send__ method public_method
             instance_variable_get instance_variable_set const_get const_set define_method binding eval instance_eval class_eval
             module_eval instance_exec class_exec module_exec puts print p warn printf putc pp gets readlines readline syscall
             alias_method class_variable_get class_variable_set remove_const remove_method undef_method singleton_class
             define_singleton_method].freeze

  # The checks, mixed into Boundary::Gate (they need its fail!, walk, ident_of and literal_arg). Rule `test-allowlist`; the
  # [bracketed tag] says which construct, so a hostile file can be counted by construct.
  # The SHAPE rules: what a test class may define, and that one file owns each class.
  module Shape
    LANE = %r{\Atest/(unit|contract|architecture)/test_\w+\.rb\z}

    def lane_file?(rel) = rel.match?(LANE)

    # The SHAPE of test code: a def is a direct statement of a class or module body (never nested, never `def self.` outside the
    # helper), a test class defines only test_*, setup, teardown and helpers that are no Minitest/Object/Kernel method, `super`
    # appears only in setup/teardown, nothing is aliased, undefined or opened with `class << x`.
    def test_shape(tree, rel)
      direct = {}.compare_by_identity
      supers = {}.compare_by_identity
      walk(tree) do |n|
        next unless TestAllowlist::CLASSY.include?(n[0])

        lane_file?(rel) ? class_shape(n, rel, direct, supers) : direct_defs(n, direct)
      end
      walk(tree) { |n| shape_node(n, rel, direct, supers) }
    end

    def direct_defs(node, direct)
      body_stmts(node).each { |st| direct[st] = true if TestAllowlist::DEFS.include?(st[0]) }
    end

    def body_stmts(node)
      body = node[0] == :class ? node[3] : node[2]
      body.is_a?(Array) && body[0] == :bodystmt && body[1].is_a?(Array) ? body[1] : []
    end

    def class_shape(node, rel, direct, supers)
      sup = node[0] == :class ? node[2] : nil
      test_class = sup && const_names(sup) == %w[Minitest Test]
      if sup && !test_class && !shared_names.include?(const_names(sup)&.first)
        fail!('test-allowlist', rel, line_of(node), '[superclass] a class in a test inherits Minitest::Test or a class of the unit, nothing else')
      end
      body_stmts(node).each do |st|
        direct[st] = true if TestAllowlist::DEFS.include?(st[0])
        stmt_shape(st, rel, test_class, supers)
      end
    end

    def stmt_shape(stmt, rel, test_class, supers)
      return def_shape(stmt, rel, false, supers) if !test_class && stmt[0] == :def
      return unless test_class

      case stmt[0]
      when :def then def_shape(stmt, rel, test_class, supers)
      when :assign, :void_stmt, :class, :module, :defs then nil
      when :vcall then visibility_rule(stmt, rel)
      else fail!('test-allowlist', rel, line_of(stmt), "[class body] a #{stmt[0]} statement: a test class holds defs and constants only")
      end
    end

    def visibility_rule(stmt, rel)
      return if TestAllowlist::VISIBILITY.include?(stmt[1][1])

      fail!('test-allowlist', rel, line_of(stmt), '[class body] only visibility keywords')
    end

    def def_shape(stmt, rel, test_class, supers)
      name = stmt[1][1]
      ok_name = !test_class || name.start_with?('test_') || TestAllowlist::SHAPE_OK.include?(name) ||
                !(TestAllowlist::MINITEST_NAMES.include?(name) || name.start_with?('i_suck'))
      fail!('test-allowlist', rel, line_of(stmt), "[def #{name}] overrides Minitest's or Object's protocol") unless ok_name
      return unless TestAllowlist::SHAPE_OK.include?(name)

      walk(stmt) { |n| supers[n] = true if %i[super zsuper].include?(n[0]) }
    end

    def singleton_rule(node, rel, direct)
      return if rel == 'test/test_helper.rb' && direct.key?(node)

      fail!('test-allowlist', rel, line_of(node), '[def self.] a singleton method in a test')
    end

    def shape_node(node, rel, direct, supers)
      case node[0]
      when :def then fail!('test-allowlist', rel, line_of(node), '[def] nested or outside a class body') unless direct.key?(node)
      when :defs then singleton_rule(node, rel, direct)
      when :sclass then fail!('test-allowlist', rel, line_of(node), '[class << x] opens a singleton class')
      when :alias, :var_alias, :undef then fail!('test-allowlist', rel, line_of(node), "[#{node[0]}] renames or removes a method")
      when :super, :zsuper then fail!('test-allowlist', rel, line_of(node), '[super] only inside setup and teardown') unless supers.key?(node)
      end
    end

    # ALL test files together: a class or module is defined in exactly ONE test file (a second file reopening it is how a test
    # overrides another test's run protocol).
    def test_tree_rules(trees)
      owners = Hash.new { |h, k| h[k] = [] }
      trees.each do |rel, tree|
        next unless rel == 'test/test_helper.rb' || lane_file?(rel)

        definitions(tree, [], []).each { |name| owners[name] |= [rel] }
      end
      owners.each do |name, files|
        fail!('test-allowlist', files.first, 1, "[reopen #{name}] defined in #{files.join(' and ')}: one test file owns a class") if files.length > 1
      end
    end

    def definitions(node, scope, out)
      return out unless node.is_a?(Array)

      names = TestAllowlist::CLASSY.include?(node[0]) ? const_names(node[1]) : nil
      full = names ? scope + names : scope
      out << full.join('::') if names
      node.each { |child| definitions(child, full, out) }
      out
    end
  end

  # Refuses every name through which a test could read or rewrite the framework's record of its own run.
  module State
    def state_rule(toks, rel)
      prev = nil
      toks.each do |(pos, kind, text)|
        state_token(pos[0], kind, text, prev, rel)
        prev = [kind, text]
      end
    end

    def state_token(line, kind, text, prev, rel)
      named = kind == :on_ident && TestAllowlist::STATE_CALLS.include?(text) && prev != [:on_kw, 'def']
      held = kind == :on_ivar && TestAllowlist::FRAMEWORK_IVARS.include?(text)
      return unless named || held

      fail!('test-allowlist', rel, line, "[framework state #{text}] a test may not read or change the framework's record of its own run")
    end
  end

  # Dynamic dispatch as a SYNTAX class, not a list of spellings: a block built from a value, and string or symbol literals whose
  # whole content names the framework's state (adjacent literals are joined; numeric escapes are refused).
  module Dispatch
    GLUE = %i[on_tstring_beg on_tstring_end on_symbeg].freeze

    def dispatch_rule(tree, toks, rel)
      walk(tree) { |n| block_pass_rule(n, rel) if n[0] == :args_add_block && n[2] }
      buffer = +''
      line = 0
      toks.each do |(pos, kind, text)|
        if kind == :on_tstring_content
          line = pos[0] if buffer.empty?
          buffer << text
        elsif !GLUE.include?(kind)
          literal_rule(buffer, line, rel)
          buffer = +''
        end
      end
      literal_rule(buffer, line, rel)
    end

    def block_pass_rule(node, rel)
      blk = node[2]
      name = blk.is_a?(Array) && blk[0] == :symbol_literal && blk[1][0] == :symbol ? blk[1][1] : nil
      named = name && name[0] == :@ident && (TestAllowlist::STATE_CALLS + TestAllowlist::CALLS).include?(name[1])
      return if name && !named && %i[@ident @op].include?(name[0])

      fail!('test-allowlist', rel, line_of(blk),
            '[block-pass] only a literal &:name of an ordinary method is allowed: a block built from a value picks a method by data')
    end

    def literal_rule(text, line, rel)
      return if text.empty?

      if text.match?(/\\[xu0-7]/)
        fail!('test-allowlist', rel, line, '[escape] a numeric escape in a string can spell a name the rules look for')
      elsif (TestAllowlist::STATE_CALLS + TestAllowlist::FRAMEWORK_IVARS).include?(text)
        fail!('test-allowlist', rel, line, "[literal #{text}] a string or symbol that names the framework's state")
      end
    end
  end

  module Rules
    def test_allowlist(src, tree, rel)
      toks = Ripper.lex(src).reject { |(_, kind, _)| kind == :on_sp }
      mine = defined_in(toks)
      toks.each { |(pos, kind, text)| token_rule(pos[0], kind, text, rel) }
      const_chains(toks).each { |c| chain_rule(c, mine, rel) }
      state_rule(toks, rel)
      dispatch_rule(tree, toks, rel)
      test_requires(tree, toks, rel)
    end

    def token_rule(line, kind, text, rel)
      case kind
      when :on_gvar then fail!('test-allowlist', rel, line, "[global #{text}] a global variable can reach the run's streams")
      when :on_backtick then fail!('test-allowlist', rel, line, '[shell command] a backtick or %x command in a test')
      when :on_tstring_content
        hit = text[TestAllowlist::STRING]
        fail!('test-allowlist', rel, line, "[string #{hit}] a path into the process or the temp directory") if hit
      end
    end

    def chain_rule(entry, mine, rel)
      chain = entry[:chain]
      line = entry[:line]
      if entry[:assign] && TestAllowlist::REFUSED.include?(chain.first)
        return fail!('test-allowlist', rel, line, "[const #{chain.first}] assigned: a test may not redefine a refused name")
      end
      return if entry[:defn] || entry[:assign]
      return fail!('test-allowlist', rel, line, "[top-level ::#{chain.first}] a ::-prefixed constant") if entry[:lead]

      if chain.first(2) == %w[Minitest Test] && (chain.length > 2 || !entry[:sup])
        return fail!('test-allowlist', rel, line, '[Minitest::Test] allowed only as the superclass in `class X < Minitest::Test`')
      end
      return if chain_allowed?(chain, mine)

      fail!('test-allowlist', rel, line, "[const #{chain.first}] is not in the test allowlist (gates/test_allowlist.rb); " \
                                         'file, process, signal, environment and thread access goes through test/support')
    end

    def chain_allowed?(chain, mine)
      return true if (mine | shared_names).include?(chain.first) && !TestAllowlist::REFUSED.include?(chain.first)

      joined = chain.join('::')
      TestAllowlist::CONSTS.any? { |a| joined == a || joined.start_with?("#{a}::") }
    end

    def const_chains(toks)
      out = []
      i = 0
      while i < toks.length
        entry, i = chain_at(toks, i)
        out << entry if entry
      end
      out
    end

    # the constant chain (A::B::C) starting at token `at`, and the index after it; [nil, at + 1] when that token is not a constant
    def chain_at(toks, at)
      pos, kind, text = toks[at]
      return [nil, at + 1] unless kind == :on_const

      chain = [text]
      nxt = at + 1
      while toks[nxt] && toks[nxt][2] == '::' && toks[nxt + 1] && toks[nxt + 1][1] == :on_const
        chain << toks[nxt + 1][2]
        nxt += 2
      end
      [chain_entry(pos[0], chain, at.positive? ? toks[at - 1] : nil, toks[nxt]), nxt]
    end

    def chain_entry(line, chain, prev, after)
      { line: line, chain: chain, lead: prev && prev[2] == '::', sup: prev && prev[1] == :on_op && prev[2] == '<', defn: prev && prev[1] == :on_kw && TestAllowlist::DEFINERS.include?(prev[2]),
        assign: chain.length == 1 && after && after[1] == :on_op && after[2] == '=' }
    end

    def defined_in(toks)
      const_chains(toks).flat_map { |c| c[:defn] || c[:assign] ? c[:chain] : [] }
    end

    # names the unit's own lib, test_helper and test/support define (support is pinned; a refused name defined there is not laundered)
    def shared_names
      @shared_names ||= Dir.glob(%w[lib/**/*.rb test/test_helper.rb test/support/*.rb], base: @root).flat_map do |rel|
        defined_in(Ripper.lex(File.read(File.join(@root, rel))).reject { |(_, kind, _)| kind == :on_sp })
      end.uniq
    end

    def test_requires(tree, toks, rel)
      idents = toks.count { |(_, kind, text)| kind == :on_ident && TestAllowlist::REQUIRE_NAMES.include?(text) }
      seen = 0
      walk(tree) do |n|
        id = n[0] == :command ? ident_of(n[1]) : nil
        next unless id && TestAllowlist::REQUIRE_NAMES.include?(id[1])

        seen += 1
        require_literal_rule(id, literal_arg(n), rel)
      end
      fail!('test-allowlist', rel, 1, '[require] a require the gate cannot read (parenthesised or not a literal)') unless idents == seen
    end

    def require_literal_rule(ident, lit, rel)
      ok = ident[1] == 'require' ? lit&.match?(TestAllowlist::REQUIRES) : (rel == 'test/test_helper.rb' && lit == '../gates/coverage')
      return if ok

      fail!('test-allowlist', rel, ident[2][0], "[require #{lit.inspect}] a test may require only the unit, test/support and the assertion libraries")
    end
  end
end
