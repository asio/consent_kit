# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::Registry do
  subject(:registry) { described_class.new }

  def make_service(name, **)
    ConsentKit::Service.new(name: name, category: :analytics, **)
  end

  describe '#register' do
    it 'stores the service by name' do
      svc = make_service(:ga4, url: 'https://example.com/ga.js')
      registry.register(svc)
      expect(registry.fetch(:ga4)).to eq(svc.with(contacts: ['example.com']))
    end

    it 'derives contacts from url host when contacts are empty (original stays frozen)' do
      svc = make_service(:ga4, url: 'https://ga.example.com/ga.js')
      registry.register(svc)
      expect(registry.fetch(:ga4).contacts).to eq(['ga.example.com'])
      expect(svc.contacts).to be_empty
    end

    it 'preserves explicit contacts' do
      svc = make_service(:ga4, url: 'https://ga.example.com/ga.js', contacts: ['cdn.example.com'])
      registry.register(svc)
      expect(svc.contacts).to eq(['cdn.example.com'])
    end

    it 'raises ArgumentError when name is missing' do
      svc = ConsentKit::Service.new(name: nil, category: :analytics)
      expect { registry.register(svc) }.to raise_error(ArgumentError, /name required/)
    end

    it 'raises ArgumentError when category is missing' do
      svc = ConsentKit::Service.new(name: :x, category: nil)
      expect { registry.register(svc) }.to raise_error(ArgumentError, /category required/)
    end

    it 'warns through ConsentKit.logger for script services without contacts or url' do
      sink = StringIO.new
      ConsentKit.configuration.logger = Logger.new(sink)
      registry.register(make_service(:bad))
      expect(sink.string).to match(/WARN.*consent_kit.*no contacts and no url/)
    end

    it 'warns through ConsentKit.logger when re-registering with different attributes' do
      sink = StringIO.new
      ConsentKit.configuration.logger = Logger.new(sink)
      registry.register(make_service(:ga4, url: 'https://example.com/ga.js'))
      registry.register(make_service(:ga4, url: 'https://other.example.com/ga.js'))
      expect(sink.string).to match(/WARN.*consent_kit.*re-registering service ga4/)
    end

    it 'does not warn when re-registering the exact same service' do
      sink = StringIO.new
      ConsentKit.configuration.logger = Logger.new(sink)
      svc = make_service(:ga4, url: 'https://example.com/ga.js')
      registry.register(svc)
      registry.register(svc)
      expect(sink.string).not_to include('re-registering')
    end

    it 'does not warn when an inline-lambda service is re-registered identically' do
      # Re-running a configure block builds a fresh Proc each time; Procs
      # never compare equal, so plain Data equality would warn on every
      # idempotent config reload.
      sink = StringIO.new
      ConsentKit.configuration.logger = Logger.new(sink)
      registry.register(make_service(:inline_ga, inline:   -> { 'ga()' },
                                                 contacts: ['ga.example.com']))
      registry.register(make_service(:inline_ga, inline:   -> { 'ga()' },
                                                 contacts: ['ga.example.com']))
      expect(sink.string).not_to include('re-registering')
    end

    it 'still warns when an inline-lambda service changes other attributes' do
      sink = StringIO.new
      ConsentKit.configuration.logger = Logger.new(sink)
      registry.register(make_service(:inline_ga, inline:   -> { 'ga()' },
                                                 contacts: ['ga.example.com']))
      registry.register(make_service(:inline_ga, inline:   -> { 'ga()' },
                                                 contacts: ['other.example.com']))
      expect(sink.string).to include('re-registering service inline_ga')
    end
  end

  describe '#fetch' do
    it 'raises KeyError for unknown name' do
      expect { registry.fetch(:nope) }.to raise_error(KeyError, /Unknown service: nope/)
    end
  end

  describe 'queries' do
    before do
      registry.register(make_service(:ga4, category: :analytics, url: 'https://example.com/ga.js'))
      registry.register(make_service(:hotjar, category: :analytics, url: 'https://example.com/hj.js'))
      registry.register(make_service(:fb, category: :marketing, url: 'https://example.com/fb.js'))
      registry.register(make_service(:scoped, category: :analytics, url: 'https://example.com/s.js',
                                              scope: { paths: ['/contact'] }))
    end

    it '#by_category returns matching services' do
      analytics = registry.by_category(:analytics).map(&:name)
      expect(analytics).to contain_exactly(:ga4, :hotjar, :scoped)
    end

    it '#global_services returns only :global-scoped services' do
      names = registry.global_services.map(&:name)
      expect(names).to contain_exactly(:ga4, :hotjar, :fb)
    end

    it '#services_for_path filters by path' do
      home = registry.services_for_path('/').map(&:name)
      contact = registry.services_for_path('/contact').map(&:name)
      expect(home).to contain_exactly(:ga4, :hotjar, :fb)
      expect(contact).to contain_exactly(:ga4, :hotjar, :fb, :scoped)
    end
  end
end
