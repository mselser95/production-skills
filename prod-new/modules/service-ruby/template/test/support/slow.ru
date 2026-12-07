# frozen_string_literal: true

# A rackup file for the in-flight shutdown test only: the real app plus one slow route.
require_relative '../../lib/svc/shell/boot'

built = Svc::Shell::Boot.built
slow = lambda do |_env|
  sleep 2
  [200, { 'content-type' => 'text/plain' }, ["done\n"]]
end
run(->(env) { env['PATH_INFO'] == '/slow' ? slow.call(env) : built.app.call(env) })
