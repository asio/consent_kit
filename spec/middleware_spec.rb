# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::Middleware do
  let(:downstream) do
    lambda do |_env|
      [200, { 'Content-Type' => 'text/html' }, ['ok']]
    end
  end

  let(:app) { described_class.new(downstream) }

  before do
    ConsentKit.configure do |c|
      c.signing_key = 'k' * 64
      c.policy_version = '1'
    end
  end

  def call(path, cookie: nil)
    env = Rack::MockRequest.env_for(path)
    env['HTTP_COOKIE'] = cookie if cookie
    app.call(env)
  end

  # The middleware writes the casing that matches the Rack major
  # version, read both so the specs pass under Rack 2 and 3
  def csp(headers)
    headers['content-security-policy'] || headers['Content-Security-Policy']
  end

  it 'sets a CSP header with default-src self' do
    _s, headers, _b = call('/')
    expect(csp(headers)).to include("default-src 'self'")
  end

  it 'does not allocate a nonce before downstream uses one' do
    captured = :unset
    capturing_app = lambda do |env|
      captured = env[ConsentKit::Middleware::NONCE_ENV]
      [200, {}, []]
    end
    _s, headers, _b = described_class.new(capturing_app)
                                     .call(Rack::MockRequest.env_for('/'))

    expect(captured).to be_nil
    expect(csp(headers)).not_to include('nonce-')
  end

  it 'adds a downstream-requested nonce to CSP' do
    capturing_app = lambda do |env|
      env[ConsentKit::Middleware::NONCE_ENV] = 'abc123'
      [200, {}, []]
    end

    _s, headers, _b = described_class.new(capturing_app)
                                     .call(Rack::MockRequest.env_for('/'))
    expect(csp(headers)).to include("'nonce-abc123'")
  end

  it 'reads consented categories from a valid signed cookie' do
    ConsentKit.configuration.registry.register(
      ConsentKit::Service.new(name: :ga, category: :analytics,
                              url: 'https://ga.example.com/ga.js')
    )

    encoded = ConsentKit::CookieCodec.encode(%w[necessary analytics])
    _s, headers, _b = call('/', cookie: "consent=#{encoded}")
    expect(csp(headers)).to include('ga.example.com')
  end

  it 'treats an invalid cookie as no-consent' do
    ConsentKit.configuration.registry.register(
      ConsentKit::Service.new(name: :ga, category: :analytics,
                              url: 'https://ga.example.com/ga.js')
    )
    _s, headers, _b = call('/', cookie: 'consent=garbage')
    expect(csp(headers)).not_to include('ga.example.com')
  end

  describe 'reusing the helpers cookie-parse cache' do
    before do
      ConsentKit.configuration.registry.register(
        ConsentKit::Service.new(name: :ga, category: :analytics,
                                url: 'https://ga.example.com/ga.js')
      )
    end

    it 'does not decode the cookie again when the app already parsed it' do
      encoded = ConsentKit::CookieCodec.encode(%w[necessary analytics])
      parsing_app = lambda do |env|
        env[ConsentKit::Helpers::PARSED_COOKIE_ENV] =
          { categories: %i[necessary analytics].freeze, recorded_at: nil }.freeze
        [200, {}, ['ok']]
      end

      allow(ConsentKit::CookieCodec).to receive(:decode)

      env = Rack::MockRequest.env_for('/')
      env['HTTP_COOKIE'] = "consent=#{encoded}"
      _s, headers, _b = described_class.new(parsing_app).call(env)
      expect(csp(headers)).to include('ga.example.com')
      expect(ConsentKit::CookieCodec).not_to have_received(:decode)
    end

    it 'honours a cached no-consent verdict without re-decoding' do
      encoded = ConsentKit::CookieCodec.encode(%w[necessary analytics])
      parsing_app = lambda do |env|
        env[ConsentKit::Helpers::PARSED_COOKIE_ENV] = ConsentKit::Helpers::NO_CONSENT
        [200, {}, ['ok']]
      end

      allow(ConsentKit::CookieCodec).to receive(:decode)

      env = Rack::MockRequest.env_for('/')
      env['HTTP_COOKIE'] = "consent=#{encoded}"
      _s, headers, _b = described_class.new(parsing_app).call(env)
      expect(csp(headers)).not_to include('ga.example.com')
      expect(ConsentKit::CookieCodec).not_to have_received(:decode)
    end

    it 'still decodes the cookie itself when the app never parsed it' do
      encoded = ConsentKit::CookieCodec.encode(%w[necessary analytics])
      _s, headers, _b = call('/', cookie: "consent=#{encoded}")
      expect(csp(headers)).to include('ga.example.com')
    end
  end

  describe 'downstream CSP handling' do
    let(:downstream_with_csp) do
      lambda do |_env|
        [200, { 'Content-Security-Policy' => "default-src 'none'" }, ['ok']]
      end
    end

    it 'overwrites a downstream CSP by default (csp_replace = true)' do
      app = described_class.new(downstream_with_csp)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(csp(headers)).to include("default-src 'self'")
    end

    it 'preserves a downstream CSP when csp_replace is false' do
      ConsentKit.configuration.csp_replace = false
      app = described_class.new(downstream_with_csp)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(csp(headers)).to eq("default-src 'none'")
    end

    it 'still sets CSP when csp_replace is false and downstream did not' do
      ConsentKit.configuration.csp_replace = false
      app = described_class.new(downstream)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(csp(headers)).to include("default-src 'self'")
    end

    it 'detects a lowercased CSP key (Rack 3) when deciding whether to overwrite' do
      ConsentKit.configuration.csp_replace = false
      lowercased = lambda do |_env|
        [200, { 'content-security-policy' => "default-src 'none'" }, ['ok']]
      end
      app = described_class.new(lowercased)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(headers['Content-Security-Policy']).to be_nil
      expect(headers['content-security-policy']).to eq("default-src 'none'")
    end

    it 'never leaves two CSP headers behind when replacing (one casing only)' do
      app = described_class.new(downstream_with_csp)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      casings = headers.keys.select { |k| k.casecmp('content-security-policy').zero? }
      expect(casings.length).to eq(1)
      expect(headers[casings.first]).to include("default-src 'self'")
    end

    it 'writes the header casing that matches the Rack major version' do
      _s, headers, _b = described_class.new(downstream).call(Rack::MockRequest.env_for('/'))
      expected = if Gem::Version.new(Rack.release) >= Gem::Version.new('3')
                   'content-security-policy'
                 else
                   'Content-Security-Policy'
                 end
      expect(headers).to have_key(expected)
    end
  end

  describe 'emit_csp = false (host app owns CSP)' do
    it 'sets no CSP header when the downstream did not' do
      ConsentKit.configuration.emit_csp = false
      app = described_class.new(downstream)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(csp(headers)).to be_nil
    end

    it "leaves the app's own CSP header untouched" do
      ConsentKit.configuration.emit_csp = false
      app_with_csp = lambda do |_env|
        [200, { 'Content-Security-Policy' => "default-src 'self'; script-src 'self'" }, ['ok']]
      end
      app = described_class.new(app_with_csp)
      _s, headers, _b = app.call(Rack::MockRequest.env_for('/'))
      expect(csp(headers)).to eq("default-src 'self'; script-src 'self'")
    end
  end
end
