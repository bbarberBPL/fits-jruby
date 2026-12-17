# frozen_string_literal: true

RSpec.describe FitsJruby::Logging do
  describe '.build' do
    it 'returns a Logger writing to stdout' do
      logger = described_class.build(:info)

      expect(logger).to be_a(Logger)
      expect(logger.instance_variable_get(:@logdev).dev).to eq($stdout)
    end

    {
      debug: Logger::DEBUG,
      info: Logger::INFO,
      warn: Logger::WARN,
      error: Logger::ERROR
    }.each do |name, level|
      it "maps #{name.inspect} to Logger level #{level}" do
        expect(described_class.build(name).level).to eq(level)
      end
    end

    it 'accepts a string level in any case' do
      expect(described_class.build('WARN').level).to eq(Logger::WARN)
    end
  end
end
