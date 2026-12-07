# frozen_string_literal: true

# The shipped Puma config, with the rackup file swapped for slow.ru (in-flight shutdown test only). Puma keeps the
# FIRST `rackup` it sees, so ours is set before the shipped config is evaluated.
rackup File.expand_path('slow.ru', __dir__)
path = File.expand_path('../../config/puma.rb', __dir__)
instance_eval(File.read(path), path)
