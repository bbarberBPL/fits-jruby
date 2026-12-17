# frozen_string_literal: true

require 'logger'

module FitsJruby
  # Builds the stdout Logger shared by the server wiring and by SocketServer's
  # fallback for direct construction (e.g. specs), so neither path can diverge
  # or yield a nil logger.
  module Logging
    def self.build(level)
      logger = Logger.new($stdout)
      logger.level = Logger.const_get(level.to_s.upcase)
      logger
    end
  end
end
