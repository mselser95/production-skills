# frozen_string_literal: true

# verifies: units_ledger/observability_contract

require 'test_helper'
require 'yaml'

class TestObservability < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def manifest(name)
    YAML.safe_load_file(File.join(ROOT, 'observability', name), permitted_classes: [], aliases: false)
  end

  def source
    Dir.glob("#{ROOT}/lib/**/*.rb").map { |f| File.read(f) }.join("\n")
  end

  def test_a_real_scrape_exposes_exactly_the_declared_series_and_labels
    built = Fixtures.build
    client = Rack::MockRequest.new(built.app)
    client.post('/v1/deposit', 'HTTP_AUTHORIZATION' => "Bearer #{Fixtures::TOKEN}", input: '{"id":"o1","amount":"1.00"}')
    scraped = client.get('/metrics').body.lines.reject { |l| l.start_with?('#') }.to_h do |line|
      name = line[/\A[a-z_]+/].sub(/_(bucket|sum|count)\z/, '')
      [name, line[/\{(.*)\}/, 1].to_s.scan(/([a-z_]+)=/).flatten.sort - ['le']]
    end
    declared = manifest('emitted-metrics.yaml').to_h { |m| [m.fetch('name'), m.fetch('labels').sort] }

    assert_equal declared, scraped
  end

  def test_the_manifest_matches_the_registry_both_ways
    declared = manifest('emitted-metrics.yaml').to_h { |m| [m['name'], [m['type'], m['labels']]] }
    registry = Svc::Shell::Metrics::DECLARED.to_h { |name, d| [name, [d[:type], d[:labels]]] }

    assert_equal declared, registry
    declared.each_key { |name| assert_match(/\Asvc_[a-z_]+\z/, name) }
  end

  def test_span_names_in_code_and_manifest_match_both_ways
    in_code = source.scan(/'(svc\.[a-z_.]+)'/).flatten.uniq.sort
    in_manifest = manifest('spans.yaml').map { |s| s.fetch('name') }.sort

    assert_equal in_manifest, in_code
    manifest('spans.yaml').each { |s| assert_path_exists File.join(ROOT, s.fetch('emitted_by')[/\S+/]), s['name'] }
  end
end
