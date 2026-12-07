#!/usr/bin/env ruby
# frozen_string_literal: true

# boundary.rb [unit-dir]: the zone gate. It PARSES every file under lib/svc/ with Ripper (stdlib, no
# gems, no network) and walks the syntax tree, so quoting, spacing, comments and string contents
# cannot hide or fake a reference.
#
# Zones (lib/svc/<zone>/):   core -> nothing   orchestration -> core   shell -> core, orchestration
# Rules (FAIL <rule>: <file>:<line> <why>):
#   unparseable      the file does not parse
#   zone-unknown     a Ruby file under lib/svc/ that is in no zone directory
#   zone-require     require/require_relative/load/autoload outside the zone's allowance, or non-literal
#   zone-const       a constant outside the zone's allowance (another zone, or not in the allowlist)
#   zone-reopen      a class/module definition that reopens a constant of another zone
#   dynamic-dispatch const_get, send, eval, instance_variable_get ... in core/orchestration (they name
#                    constants or methods the walk cannot see)
#   core-purity      globals, backticks, %x in core/orchestration
#   no-float         a Float literal in core/orchestration (money is Integer minor units)
#   env-one-place    ENV outside lib/svc/shell/config.rb
# WHAT THIS CANNOT CATCH (Ruby constants are open and names can be built at runtime): a constant
# assembled from string pieces and resolved through something the denylist does not know, monkeypatching
# from a gem, refinements, method_missing, ObjectSpace. The allowlists fail closed for the constants and
# calls it can see; test/architecture/test_boundaries.rb adds the runtime proof (core loads alone).
require 'ripper'

ZONES = %w[core orchestration shell].freeze
ZONE_NAME = { 'Core' => 'core', 'Orchestration' => 'orchestration', 'Shell' => 'shell' }.freeze
MAY_USE = { 'core' => %w[core], 'orchestration' => %w[core orchestration], 'shell' => ZONES }.freeze
CORE_CONSTS = %w[Integer String Symbol Array Hash Regexp Struct Comparable StandardError ArgumentError TypeError].freeze
ALLOWED_CONSTS = { 'core' => CORE_CONSTS, 'orchestration' => CORE_CONSTS + %w[Mutex] }.freeze
DENIED_CALLS = %w[const_get const_set const_missing const_source_location eval instance_eval class_eval module_eval
                  instance_exec class_exec module_exec send public_send __send__ method public_method
                  instance_variable_get instance_variable_set define_method autoload binding system exec spawn
                  fork open popen require_dependency constantize safe_constantize].freeze
REQUIRES = %w[require require_relative load autoload].freeze

@failures = []
def fail!(rule, file, line, why)
  @failures << "FAIL #{rule}: #{file}:#{line} #{why}"
end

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
  parts[0] == 'lib' && parts[1] == 'svc' && ZONES.include?(parts[2]) ? parts[2] : nil
end

root = File.expand_path(ARGV[0] || '.')
File.join(root, 'lib', 'svc')
files = Dir.glob('**/*.rb', base: File.join(root, 'lib')).sort.map { |f| File.join('lib', f) }
parsed = {}
defined = Hash.new { |h, k| h[k] = [] }
files.each do |rel|
  tree = Ripper.sexp(File.read(File.join(root, rel)))
  if tree.nil?
    fail!('unparseable', rel, 1, 'the file does not parse')
    next
  end
  parsed[rel] = tree
  zone = zone_of(rel)
  fail!('zone-unknown', rel, 1, 'a Ruby file under lib/ that is in no zone directory') if zone.nil? && rel != 'lib/svc.rb'
  walk(tree) do |n|
    case n[0]
    when :class, :module then (const_names(n[1]) || []).last.then { |c| defined[zone] << c if c && zone }
    when :assign then (defined[zone] << n[1][1][1]) if zone && n[1][0] == :var_field && n[1][1][0] == :@const
    end
  end
end

parsed.each do |rel, tree|
  zone = zone_of(rel)
  next unless zone

  strict = zone != 'shell'
  allowed_zones = MAY_USE.fetch(zone)
  walk(tree) do |n|
    case n[0]
    when :class, :module
      names = const_names(n[1]) || []
      names = names.drop(1) if names.first == 'Svc'
      other = ZONE_NAME[names.first]
      fail!('zone-reopen', rel, line_of(n[1]), "#{zone} reopens a constant of #{other}") if other && other != zone
    when :var_ref, :const_path_ref, :top_const_ref
      names = const_names(n)
      next unless names

      names = names.drop(1) if names.first == 'Svc' && names.length > 1
      head = names.first
      fail!('env-one-place', rel, line_of(n), 'ENV is read only in lib/svc/shell/config.rb') if head == 'ENV' && rel != 'lib/svc/shell/config.rb'
      if ZONE_NAME.key?(head)
        target = ZONE_NAME.fetch(head)
        fail!('zone-const', rel, line_of(n), "#{zone} references #{names.join('::')} (zone #{target})") unless allowed_zones.include?(target)
      elsif strict && !ALLOWED_CONSTS.fetch(zone).include?(head) && !defined[zone].include?(head)
        fail!('zone-const', rel, line_of(n), "#{zone} references #{names.join('::')}, which is not in its allowlist")
      end
    when :@ident, :@const
      fail!('dynamic-dispatch', rel, n[2][0], "#{n[1]} names a constant or method the gate cannot follow") if strict && DENIED_CALLS.include?(n[1])
    when :@gvar then fail!('core-purity', rel, n[2][0], "global #{n[1]} in #{zone}") if strict
    when :xstring_literal then fail!('core-purity', rel, line_of(n), "a shell command in #{zone}") if strict
    when :@float then fail!('no-float', rel, n[2][0], "float literal #{n[1]} in #{zone}") if strict
    when :command, :fcall, :vcall, :method_add_arg
      ident = %i[fcall vcall].include?(n[1][0]) ? n[1][1] : n[1]
      next unless ident.is_a?(Array) && ident[0] == :@ident && REQUIRES.include?(ident[1])

      line = ident[2][0]
      arg = n[2]
      args = arg.is_a?(Array) && arg[0] == :args_add_block ? arg[1] : arg
      args = args[1] if args.is_a?(Array) && args[0] == :arg_paren && args[1].is_a?(Array)
      args = args[1] if args.is_a?(Array) && args[0] == :args_add_block
      lit = args.is_a?(Array) ? args.first : nil
      text = lit.is_a?(Array) && lit[0] == :string_literal && lit[1].length == 2 && lit[1][1][0] == :@tstring_content ? lit[1][1][1] : nil
      if text.nil?
        fail!('zone-require', rel, line, "#{ident[1]} with a non-literal argument in #{zone}") if strict
      elsif ident[1] == 'require_relative'
        target = File.expand_path("#{text}.rb", File.dirname(File.join(root, rel))).delete_prefix("#{root}/")
        tz = zone_of(target)
        fail!('zone-require', rel, line, "#{zone} requires #{target}, which is not an allowed zone file") unless tz ? allowed_zones.include?(tz) : !strict
        fail!('zone-require', rel, line, "require_relative #{text} does not exist") unless File.file?(File.join(root, target))
      elsif strict
        fail!('zone-require', rel, line, "#{zone} may not #{ident[1]} #{text}")
      end
    end
  end
end

@failures.uniq.each { |f| puts f }
puts(@failures.empty? ? 'boundary: ok' : "boundary: FAIL #{@failures.uniq.length}")
exit(@failures.empty? ? 0 : 1)
