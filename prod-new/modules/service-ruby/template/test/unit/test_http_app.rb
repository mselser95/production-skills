# frozen_string_literal: true

# verifies: units_ledger/http_surface
# verifies: units_ledger/write_authn

require 'test_helper'
require 'json'

class TestHttpApp < Minitest::Test
  AUTH = { 'HTTP_AUTHORIZATION' => "Bearer #{Fixtures::TOKEN}" }.freeze

  def setup
    @built = Fixtures.build
    @client = Rack::MockRequest.new(@built.app)
  end

  def post(path, body, headers = AUTH)
    @client.post(path, headers.merge(input: body))
  end

  def test_deposit_then_read_the_balance
    response = post('/v1/deposit', '{"id":"d1","amount":"12.34"}')

    assert_equal 200, response.status
    assert_equal({ 'outcome' => 'applied', 'balance' => '12.34' }, JSON.parse(response.body))
    assert_equal '12.34', JSON.parse(@client.get('/v1/balance').body)['balance']
  end

  def test_writes_without_the_exact_bearer_token_are_refused_and_do_nothing
    ['', 'Bearer wrong', "Bearer #{Fixtures::TOKEN}x", Fixtures::TOKEN, 'Basic abc'].each do |header|
      response = post('/v1/deposit', '{"id":"d1","amount":"1.00"}', { 'HTTP_AUTHORIZATION' => header })

      assert_equal 401, response.status
    end
    assert_equal 401, post('/v1/deposit', '{"id":"d1","amount":"1.00"}', {}).status
    assert_equal '0.00', JSON.parse(@client.get('/v1/balance').body)['balance']
  end

  def test_domain_outcomes_map_to_statuses
    assert_equal 409, post('/v1/withdraw', '{"id":"w1","amount":"1.00"}').status
    assert_equal 422, post('/v1/deposit', '{"id":"d1","amount":"1.001"}').status
    assert_equal 200, post('/v1/deposit', '{"id":"d2","amount":"3"}').status
    assert_equal 200, post('/v1/deposit', '{"id":"d2","amount":"3"}').status
    assert_equal 'duplicate', JSON.parse(post('/v1/deposit', '{"id":"d2","amount":"3"}').body)['outcome']
  end

  def test_input_is_strict_and_bounded
    ['not json', '[]', '{"id":"a"}', '{"id":"a","amount":"1","x":"y"}', '{"id":1,"amount":"1"}', ''].each do |body|
      assert_equal 400, post('/v1/deposit', body).status, body
    end
    assert_equal 413, post('/v1/deposit', "{\"id\":\"a\",\"amount\":\"#{'1' * 5000}\"}").status
    assert_equal 413, @client.post('/v1/deposit', AUTH.merge(input: '{}', 'CONTENT_LENGTH' => '99999')).status
  end

  def test_routing_refuses_unknown_paths_and_methods
    assert_equal 404, @client.get('/nope').status
    response = @client.get('/v1/deposit')

    assert_equal 405, response.status
    assert_equal 'POST', response.headers['allow']
    assert_equal 405, @client.post('/healthz').status
  end

  def test_health_and_readiness_and_drain
    assert_equal 200, @client.get('/healthz').status
    assert_equal 200, @client.get('/readyz').status
    @built.lifecycle.drain!

    assert_equal 503, @client.get('/readyz').status
    assert_equal 200, @client.get('/healthz').status
  end

  def test_an_internal_failure_is_a_500_without_detail
    app = Svc::Shell::HttpApp.new(service: Object.new, metrics: Svc::Shell::Metrics.new, lifecycle: @built.lifecycle,
                                  tracing: Svc::Shell::Tracing.setup(otlp_endpoint: nil, revision: 't', exporter: Fixtures.exporter), token: Fixtures::TOKEN)
    response = Rack::MockRequest.new(app).get('/v1/balance')

    assert_equal 500, response.status
    assert_equal({ 'error' => 'internal' }, JSON.parse(response.body))
  end
end
