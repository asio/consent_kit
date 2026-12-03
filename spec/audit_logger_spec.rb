# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::DefaultAuditLogger do
  it 'writes the event as a bare JSON line to the wrapped logger' do
    io = StringIO.new
    logger = Logger.new(io)
    described_class.new(logger).record({ action: :updated, foo: 1 })
    expect(io.string).to match(/: \{"action":"updated","foo":1\}$/)
  end
end

RSpec.describe ConsentKit::AuditEvent do
  before do
    ConsentKit.configure do |c|
      c.policy_version = '7'
      c.ip_hash_salt   = 'pepper'
    end
  end

  let(:request) do
    env = Rack::MockRequest.env_for('/', 'HTTP_USER_AGENT' => 'TestAgent/1.0')
    env['REMOTE_ADDR'] = '1.2.3.4'
    Rack::Request.new(env)
  end

  describe '.build' do
    it 'returns a normalized event hash' do
      event = described_class.build(action: :updated, categories: %i[analytics necessary],
                                    request: request, user_id: 42, consent_id: 'cid-1')
      expect(event[:action]).to eq(:updated)
      expect(event[:categories]).to eq(%w[analytics necessary])
      expect(event[:policy_version]).to eq('7')
      expect(event[:user_id]).to eq(42)
      expect(event[:consent_id]).to eq('cid-1')
      expect(event[:ip_hash]).to match(/\A[a-f0-9]{64}\z/)
      expect(event[:user_agent_hash]).to match(/\A[a-f0-9]{64}\z/)
      expect(event[:timestamp]).to match(/\A\d{4}-\d{2}-\d{2}T/)
    end

    it 'keeps consent_id nil when not supplied (no phantom id in the trail)' do
      event = described_class.build(action: :withdrawn, categories: [], request: request)
      expect(event[:consent_id]).to be_nil
    end

    it 'returns nil ip_hash when salt is not set' do
      ConsentKit.configure { |c| c.ip_hash_salt = nil }
      event = described_class.build(action: :updated, categories: [], request: request)
      expect(event[:ip_hash]).to be_nil
    end

    it 'salts the user_agent_hash with ip_hash_salt' do
      event = described_class.build(action: :updated, categories: [], request: request)
      expected = Digest::SHA256.hexdigest('TestAgent/1.0pepper')
      expect(event[:user_agent_hash]).to eq(expected)
    end

    it 'returns nil user_agent_hash when salt is not set' do
      ConsentKit.configure { |c| c.ip_hash_salt = nil }
      event = described_class.build(action: :updated, categories: [], request: request)
      expect(event[:user_agent_hash]).to be_nil
    end
  end
end
