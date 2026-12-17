# frozen_string_literal: true

module FitsJruby
  # Single source for the monotonic clock used for deadlines, durations and
  # uptime. Monotonic (not wall-clock) so NTP steps cannot shorten or extend a
  # timeout.
  module Clock
    def self.monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
