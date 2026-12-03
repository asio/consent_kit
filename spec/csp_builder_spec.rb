# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::CspBuilder do
  let(:registry) { ConsentKit::Registry.new }

  def register(name, **)
    registry.register(
      ConsentKit::Service.new(name: name, category: :analytics, **)
    )
  end

  describe 'baseline directives' do
    it "always emits default-src 'self'" do
      header = described_class.new(registry, [], '/').build
      expect(header).to include("default-src 'self'")
    end

    it 'always includes data: in img-src' do
      header = described_class.new(registry, [], '/').build
      expect(header).to include("img-src 'self' data:")
    end

    it 'emits the static hardening directives in the base header' do
      expect(described_class.base_header)
        .to include("base-uri 'self'", "form-action 'self'", "object-src 'none'")
    end

    it 'emits the static hardening directives in the nonce base header' do
      expect(described_class.base_header('abc123'))
        .to include("base-uri 'self'", "form-action 'self'", "object-src 'none'")
    end

    it 'emits the static hardening directives in the service-built header' do
      register(:ga4, url: 'https://ga.example.com/ga.js')
      header = described_class.new(registry, [:analytics], '/').build
      expect(header)
        .to include("base-uri 'self'", "form-action 'self'", "object-src 'none'")
    end

    it 'keeps the spliced nonce header identical to building from directives' do
      # The splice halves are derived from BASE_DIRECTIVES at load time;
      # this pins the derivation so a regression cannot slip in silently.
      expected = described_class.base_header
                                .sub("script-src 'self'", "script-src 'self' 'nonce-xyz'")
      expect(described_class.base_header('xyz')).to eq(expected)
    end
  end

  describe 'consented services' do
    before do
      register(:ga4, url: 'https://ga.example.com/ga.js')
      register(:hotjar, url: 'https://hj.example.com/hj.js')
    end

    it 'appends script contacts when their category is consented' do
      header = described_class.new(registry, [:analytics], '/').build
      expect(header).to include('ga.example.com')
      expect(header).to include('hj.example.com')
    end

    it 'omits non-consented services' do
      header = described_class.new(registry, [], '/').build
      expect(header).not_to include('ga.example.com')
    end
  end

  describe 'on-demand services' do
    before do
      registry.register(
        ConsentKit::Service.new(name: :widget, category: :analytics,
                                url: 'https://widget.example.com/w.js', scope: :on_demand)
      )
    end

    it 'is excluded when not rendered' do
      header = described_class.new(registry, [:analytics], '/').build
      expect(header).not_to include('widget.example.com')
    end

    it 'is included when rendered set lists the service' do
      header = described_class.new(registry, [:analytics], '/',
                                   rendered: Set[:widget]).build
      expect(header).to include('widget.example.com')
    end
  end

  describe 'nonce' do
    before do
      registry.register(
        ConsentKit::Service.new(name: :inline_ga, category: :analytics,
                                inline: '/* inline content */',
                                contacts: ['inline.example.com'])
      )
    end

    it 'adds nonce to script-src when an active service has inline content' do
      header = described_class.new(registry, [:analytics], '/',
                                   nonce: 'abc123').build
      expect(header).to include("'nonce-abc123'")
    end

    it 'still adds the nonce when there are no inline services (so host apps can use it)' do
      # The host may attach the nonce to its own inline <script> blocks
      # (consent banner UI plumbing, etc.). Restricting the nonce to
      # gem-registered inline services turned those host scripts into
      # CSP violations even when properly nonced.
      empty = ConsentKit::Registry.new
      header = described_class.new(empty, [:analytics], '/', nonce: 'abc123').build
      expect(header).to include("'nonce-abc123'")
    end

    it 'omits the nonce only when none was supplied' do
      empty = ConsentKit::Registry.new
      header = described_class.new(empty, [:analytics], '/', nonce: nil).build
      expect(header).not_to include('nonce-')
    end
  end

  describe 'necessary services bypass consent' do
    before do
      registry.register(
        ConsentKit::Service.new(name: :essential, category: :necessary,
                                url: 'https://essential.example.com/e.js')
      )
    end

    it 'appears in CSP even without consent' do
      header = described_class.new(registry, [], '/').build
      expect(header).to include('essential.example.com')
    end
  end
end
