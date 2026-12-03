# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit do
  describe '.configure' do
    it 'yields the configuration' do
      described_class.configure do |c|
        c.policy_version = '99'
      end
      expect(described_class.configuration.policy_version).to eq('99')
    end
  end

  describe '.hash_ip' do
    it 'returns a SHA256 hex digest of ip + salt' do
      described_class.configure { |c| c.ip_hash_salt = 'pepper' }
      digest = described_class.hash_ip('1.2.3.4')
      expect(digest).to match(/\A[a-f0-9]{64}\z/)
      expect(digest).to eq(Digest::SHA256.hexdigest('1.2.3.4pepper'))
    end

    it 'raises when no salt is configured' do
      expect { described_class.hash_ip('1.2.3.4') }
        .to raise_error(/ip_hash_salt is not set/)
    end
  end

  describe '.hash_user_agent' do
    it 'returns a salted SHA256 hex digest of the user agent' do
      described_class.configure { |c| c.ip_hash_salt = 'pepper' }
      digest = described_class.hash_user_agent('Mozilla/5.0')
      expect(digest).to eq(Digest::SHA256.hexdigest('Mozilla/5.0pepper'))
    end

    it 'raises when no salt is configured' do
      expect { described_class.hash_user_agent('Mozilla/5.0') }
        .to raise_error(/ip_hash_salt is not set/)
    end
  end

  describe '.policy_version / .categories / .registry / .audit_logger' do
    it 'delegate to configuration' do
      described_class.configure do |c|
        c.policy_version = '7'
        c.categories = %i[necessary analytics]
      end
      expect(described_class.policy_version).to eq('7')
      expect(described_class.categories).to eq(%i[necessary analytics])
      expect(described_class.registry).to be_a(ConsentKit::Registry)
      expect(described_class.audit_logger).to be_a(ConsentKit::DefaultAuditLogger)
    end
  end
end
