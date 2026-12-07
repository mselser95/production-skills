# frozen_string_literal: true

require 'json'
require 'rack'
require_relative '../core/amount'

module Svc
  module Shell
    # The Rack application: a route table, strict input, bounded bodies, bearer-token writes.
    class HttpApp
      MAX_BODY = 4096
      TEXT = { 'content-type' => 'text/plain; charset=utf-8' }.freeze
      JSON_TYPE = { 'content-type' => 'application/json' }.freeze
      DURATION = 'svc_http_request_duration_seconds'
      ROUTES = { '/healthz' => 'healthz', '/readyz' => 'readyz', '/metrics' => 'metrics', '/v1/balance' => 'balance',
                 '/v1/deposit' => 'deposit', '/v1/withdraw' => 'withdraw' }.freeze
      STATUS = { 'applied' => 200, 'duplicate' => 200, 'invalid' => 422, 'rejected' => 409 }.freeze

      def initialize(service:, metrics:, lifecycle:, tracing:, token:)
        @service = service
        @metrics = metrics
        @lifecycle = lifecycle
        @tracing = tracing
        @token = token
      end

      def call(env)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        response = begin
          @tracing.server_span(env, 'svc.http.request') { route(env) }
        rescue StandardError
          json(500, { 'error' => 'internal' })
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        @metrics.observe(DURATION, elapsed, { 'route' => ROUTES.fetch(env.fetch('PATH_INFO'), 'other') })
        response
      end

      private

      def route(env)
        method = env.fetch('REQUEST_METHOD')
        case env.fetch('PATH_INFO')
        when '/healthz' then only(method, 'GET') { [200, TEXT, ["ok\n"]] }
        when '/readyz' then only(method, 'GET') { readiness }
        when '/metrics' then only(method, 'GET') { [200, { 'content-type' => 'text/plain; version=0.0.4' }, [@metrics.render]] }
        when '/v1/balance' then only(method, 'GET') { json(200, { 'balance' => Core::Amount.to_text(@service.balance) }) }
        when '/v1/deposit' then only(method, 'POST') { write(env, :deposit) }
        when '/v1/withdraw' then only(method, 'POST') { write(env, :withdraw) }
        else json(404, { 'error' => 'not_found' })
        end
      end

      def only(method, allowed)
        return json(405, { 'error' => 'method_not_allowed' }).tap { |r| r[1]['allow'] = allowed } unless method == allowed

        yield
      end

      def readiness
        @lifecycle.draining? ? [503, TEXT, ["draining\n"]] : [200, TEXT, ["ready\n"]]
      end

      def write(env, kind)
        return json(401, { 'error' => 'unauthorized' }) unless authorized?(env)

        body = read_body(env)
        return json(413, { 'error' => 'body_too_large' }) if body.nil?

        fields = parse(body)
        return json(400, { 'error' => 'bad_request' }) unless fields

        outcome, balance = @service.public_send(kind, fields.fetch('id'), fields.fetch('amount'))
        json(STATUS.fetch(outcome.to_s), { 'outcome' => outcome.to_s, 'balance' => Core::Amount.to_text(balance) })
      end

      def authorized?(env)
        header = env['HTTP_AUTHORIZATION'].to_s
        header.start_with?('Bearer ') && Rack::Utils.secure_compare(header.delete_prefix('Bearer '), @token)
      end

      def read_body(env)
        input = env.fetch('rack.input')
        length = env['CONTENT_LENGTH']
        return nil if length && length.to_i > MAX_BODY

        data = input.read(MAX_BODY + 1).to_s
        data.bytesize > MAX_BODY ? nil : data
      end

      def parse(body)
        fields = JSON.parse(body)
        return nil unless fields.is_a?(Hash) && fields.keys.sort == %w[amount id] && fields.values.all?(String)

        fields
      rescue JSON::ParserError
        nil
      end

      def json(status, payload)
        [status, JSON_TYPE.dup, ["#{JSON.generate(payload)}\n"]]
      end
    end
  end
end
