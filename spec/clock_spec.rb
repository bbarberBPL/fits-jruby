# frozen_string_literal: true

RSpec.describe FitsJruby::Clock do
  describe '.monotonic' do
    it 'returns the process monotonic clock reading' do
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(123.5)

      expect(described_class.monotonic).to eq(123.5)
    end

    it 'never goes backwards' do
      first = described_class.monotonic
      second = described_class.monotonic

      expect(second).to be >= first
    end
  end
end
