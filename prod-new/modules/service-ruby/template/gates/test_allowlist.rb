# frozen_string_literal: true

# The allowlist for test sources (test/test_helper.rb and test/{unit,contract,architecture}/test_*.rb), enforced by
# gates/boundary.rb. Pinned by sha256 (scripts/service-ruby-check.sh): widening it is a change to the TCB, which the base-ref check
# catches. A constant a test names must be (a) defined by the unit under lib/, (b) defined in the same file, in test/test_helper.rb
# or in test/support/ (the one place allowed to touch files, processes, signals, the environment and threads: Sandbox), or (c) one
# of CONSTS below. Everything else is refused, and REFUSED are the ones refused by name with a clear message.
module TestAllowlist
  CONSTS = %w[
    Minitest::Test Integer Float Rational BigDecimal String Symbol Array Hash Set Range Struct Data Comparable Time Date Regexp
    Object Class StringIO JSON IOError PropCheck Rack::MockRequest OpenTelemetry::SDK
  ].freeze
  REFUSED = %w[Process File Dir IO FileUtils Kernel ObjectSpace Ripper RubyVM Fiddle TracePoint Binding Marshal Signal Thread GC
               Socket Open3 Pathname Tempfile ENV ARGV].freeze
  STRING = %r{/proc|/dev/fd|/tmp/}
  REQUIRES = %r{\A(test_helper|support/[a-z_]+|svc(/[a-z_]+)+|json|stringio|set|date|time|bigdecimal|prop_check|rack/mock_request|minitest/autorun)\z}
  DEFINERS = %w[class module].freeze
  REQUIRE_NAMES = %w[require require_relative].freeze
  OUTPUT = %w[load warn puts print p printf putc pp].freeze # allowed WITH a receiver: a unit method or a StringIO, never Kernel's
  CALLS = %w[open system exec spawn fork exit exit! abort at_exit trap load autoload send public_send __send__ method public_method
             instance_variable_get instance_variable_set const_get const_set define_method binding eval instance_eval class_eval
             module_eval instance_exec class_exec module_exec puts print p warn printf putc pp gets readlines readline syscall
             alias_method class_variable_get class_variable_set remove_const remove_method undef_method singleton_class
             define_singleton_method].freeze

  # The checks, mixed into Boundary::Gate (they need its fail!, walk, ident_of and literal_arg). Rule `test-allowlist`; the
  # [bracketed tag] says which construct, so a hostile file can be counted by construct.
  module Rules
    def test_allowlist(src, tree, rel)
      toks = Ripper.lex(src).reject { |(_, kind, _)| kind == :on_sp }
      mine = defined_in(toks)
      toks.each { |(pos, kind, text)| token_rule(pos[0], kind, text, rel) }
      const_chains(toks).each { |c| chain_rule(c, mine, rel) }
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
      { line: line, chain: chain, lead: prev && prev[2] == '::', defn: prev && prev[1] == :on_kw && TestAllowlist::DEFINERS.include?(prev[2]),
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
