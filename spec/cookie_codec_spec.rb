# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::CookieCodec do
  let(:key) { 'a' * 64 }

  before do
    ConsentKit.configure do |c|
      c.signing_key = key
      c.policy_version = '1'
    end
  end

  describe '.encode' do
    it 'returns a v=/c=/t=/s= formatted string' do
      encoded = described_class.encode(%i[necessary analytics])
      expect(encoded).to match(/\Av=1\|c=necessary,analytics\|t=\d+\|s=[A-Za-z0-9_-]+\z/)
    end

    it 'embeds the supplied recorded_at as a unix epoch in the t= field' do
      ts = Time.utc(2026, 6, 14, 12, 0, 0)
      encoded = described_class.encode([:necessary], recorded_at: ts)
      expect(encoded).to include("|t=#{ts.to_i}|")
    end

    it 'raises when signing_key is missing' do
      ConsentKit.configure { |c| c.signing_key = nil }
      expect { described_class.encode([:necessary]) }
        .to raise_error(/signing_key is not set/)
    end

    it 'deduplicates categories' do
      encoded = described_class.encode(%i[necessary necessary analytics])
      expect(encoded).to include('c=necessary,analytics|')
    end

    it 'raises when a category contains the , delimiter' do
      expect { described_class.encode(['bad,name']) }
        .to raise_error(ArgumentError, /must not contain/)
    end

    it 'raises when a category contains the | delimiter' do
      expect { described_class.encode(['bad|name']) }
        .to raise_error(ArgumentError, /must not contain/)
    end

    it 'raises when the policy version contains the | delimiter' do
      expect { described_class.encode(['necessary'], version: '2026|1') }
        .to raise_error(ArgumentError, /policy_version.*must not contain/)
    end
  end

  describe '.decode' do
    let(:valid) { described_class.encode(%i[necessary analytics]) }

    it 'returns the categories for a valid cookie' do
      expect(described_class.decode(valid)).to eq(%w[necessary analytics])
    end

    it 'returns nil for nil/empty input' do
      expect(described_class.decode(nil)).to be_nil
      expect(described_class.decode('')).to be_nil
    end

    it 'returns nil for malformed input' do
      expect(described_class.decode('not-a-cookie')).to be_nil
      expect(described_class.decode('v=1|c=necessary')).to be_nil
    end

    it 'returns nil when signature is invalid' do
      tampered = valid.sub(/s=.+\z/, 's=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
      expect(described_class.decode(tampered)).to be_nil
    end

    it 'returns nil when categories were tampered with' do
      tampered = valid.sub('c=necessary,analytics', 'c=necessary,marketing')
      expect(described_class.decode(tampered)).to be_nil
    end

    it 'returns nil when policy_version no longer matches' do
      encoded = described_class.encode(%i[necessary analytics])
      ConsentKit.configure { |c| c.policy_version = '2' }
      expect(described_class.decode(encoded)).to be_nil
    end

    it 'rejects a 3-part cookie without the t= field, even correctly signed' do
      payload = 'v=1|c=necessary,analytics'
      three_part = "#{payload}|s=#{described_class.sign(payload, key)}"
      expect(described_class.decode(three_part)).to be_nil
    end
  end

  describe '.decode_full' do
    let(:ts) { Time.utc(2026, 6, 14, 12, 0, 0) }
    let(:encoded) { described_class.encode(%i[necessary analytics], recorded_at: ts) }

    it 'returns a hash with :categories and :recorded_at (UTC Time)' do
      payload = described_class.decode_full(encoded)
      expect(payload[:categories]).to eq(%w[necessary analytics])
      expect(payload[:recorded_at]).to eq(ts)
      expect(payload[:recorded_at].utc?).to be true
    end

    it 'returns nil for invalid input (same failure surface as decode)' do
      expect(described_class.decode_full(nil)).to be_nil
      expect(described_class.decode_full('garbage')).to be_nil
    end
  end
end
