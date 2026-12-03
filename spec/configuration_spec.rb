# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::Configuration do
  subject(:config) { described_class.new }

  describe 'defaults' do
    it 'policy_version = "1"' do
      expect(config.policy_version).to eq('1')
    end

    it 'consent_cookie_name = "consent"' do
      expect(config.consent_cookie_name).to eq('consent')
    end

    it 'consent_cookie_max_age = six months' do
      expect(config.consent_cookie_max_age).to eq(6 * 30 * 24 * 60 * 60)
    end

    it 'categories = %i[necessary functional analytics marketing social]' do
      expect(config.categories).to eq(%i[necessary functional analytics marketing social])
    end

    it 'registry is a Registry instance' do
      expect(config.registry).to be_a(ConsentKit::Registry)
    end

    it 'audit_logger is the DefaultAuditLogger' do
      expect(config.audit_logger).to be_a(ConsentKit::DefaultAuditLogger)
    end

    it 'logger is a stdlib Logger' do
      expect(config.logger).to be_a(Logger)
    end

    it 'signing_key and ip_hash_salt are nil' do
      expect(config.signing_key).to be_nil
      expect(config.ip_hash_salt).to be_nil
    end
  end

  describe 'logger=' do
    it 'accepts an injected logger' do
      custom = Logger.new(StringIO.new)
      config.logger = custom
      expect(config.logger).to be(custom)
    end

    it 'flows through to the default audit logger' do
      sink = StringIO.new
      config.logger = Logger.new(sink)
      config.audit_logger.record(event: :probe)
      expect(sink.string).to match(/INFO.*"event":"probe"/)
    end

    it 'is overridden when audit_logger= is set explicitly' do
      custom_audit = instance_double(ConsentKit::DefaultAuditLogger, record: nil)
      config.logger = Logger.new(StringIO.new)
      config.audit_logger = custom_audit
      expect(config.audit_logger).to be(custom_audit)
    end
  end

  describe 'setters' do
    it 'policy_version= accepts a string' do
      config.policy_version = '2026-01-01'
      expect(config.policy_version).to eq('2026-01-01')
    end

    it 'categories= accepts an array' do
      config.categories = %i[necessary analytics]
      expect(config.categories).to eq(%i[necessary analytics])
    end

    it 'audit_logger= replaces the logger' do
      custom = instance_double(ConsentKit::DefaultAuditLogger)
      config.audit_logger = custom
      expect(config.audit_logger).to be(custom)
    end
  end

  describe '#gated_bundles' do
    it 'defaults to {}' do
      expect(config.gated_bundles).to eq({})
    end

    it 'accepts a category -> bundles map' do
      config.gated_bundles = { analytics: %i[ga_widgets] }
      expect(config.gated_bundles).to eq(analytics: %i[ga_widgets])
    end
  end

  describe '#bundle_consent_category' do
    before do
      config.gated_bundles = {
        analytics: %i[ga_widgets admin_analytics],
        marketing: [:fb_pixel]
      }
    end

    it 'returns the gating category for a registered bundle' do
      expect(config.bundle_consent_category(:ga_widgets)).to eq(:analytics)
      expect(config.bundle_consent_category(:fb_pixel)).to eq(:marketing)
    end

    it 'accepts string bundle names' do
      expect(config.bundle_consent_category('admin_analytics')).to eq(:analytics)
    end

    it 'returns nil for unregistered bundles' do
      expect(config.bundle_consent_category(:app)).to be_nil
    end
  end

  describe '#service' do
    it 'registers a Service in the registry' do
      config.service :ga4, category: :analytics, url: 'https://example.com/ga.js'
      service = config.registry.fetch(:ga4)
      expect(service.category).to eq(:analytics)
      expect(service.url).to eq('https://example.com/ga.js')
    end
  end
end
