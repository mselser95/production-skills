# frozen_string_literal: true

# Namespace root. Three zones, one direction of dependency:
#   Svc::Core           pure decisions, imports nothing but the Ruby core library
#   Svc::Orchestration  use cases over ports; may use Core only
#   Svc::Shell          the world (HTTP, env, logs, metrics, tracing, process); may use both
# gates/boundary.rb enforces this by parsing every file under lib/svc/.
module Svc
end
