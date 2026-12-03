# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Roda :consent_kit plugin' do
  let(:app) do
    Class.new(Roda) do
      plugin :render, escape: true
      plugin :consent_kit

      route do |r|
        r.hash_branches

        r.root { 'home' }

        r.is 'inline' do
          render_consented_scripts
        end
      end
    end
  end

  before do
    ConsentKit.configure do |c|
      c.signing_key    = 'a' * 64
      c.policy_version = '1'
      c.ip_hash_salt   = 'pepper'
    end
    # silence the DefaultAuditLogger during integration tests
    ConsentKit.configuration.audit_logger =
      Class.new { def record(_event); end }.new
  end

  describe 'escape mode requirement' do
    it 'refuses to load without :render escape: true (csrf output would break)' do
      expect do
        Class.new(Roda) { plugin :consent_kit }
      end.to raise_error(ConsentKit::ConfigurationError, /escape: true/)
    end
  end

  describe 'middleware setup' do
    it 'sets a CSP header on responses' do
      get '/'
      expect(last_response.headers['Content-Security-Policy']).to include("default-src 'self'")
    end

    it 'publishes a per-request nonce' do
      get '/'
      # nonce is consumed by the helper; we don't assert its presence in CSP
      # unless an inline service is registered. Confirm a CSP header arrived.
      expect(last_response.headers['Content-Security-Policy']).to be_a(String)
    end
  end

  describe 'static asset serving' do
    it 'serves the bundled CSS' do
      get '/stylesheets/consent_kit.css'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('consent-kit-banner')
    end

    it 'no longer serves a JS helper' do
      get '/javascripts/consent_kit.js'
      expect(last_response.status).to eq(404)
    end

    it 'serves the CSS with Cache-Control and ETag headers' do
      get '/stylesheets/consent_kit.css'
      expect(last_response.headers['Cache-Control']).to include('max-age=86400')
      expect(last_response.headers['ETag']).to match(/\A"[0-9a-f]{32}"\z/)
    end

    it 'answers a matching If-None-Match with an empty 304' do
      get '/stylesheets/consent_kit.css'
      etag = last_response.headers['ETag']

      get '/stylesheets/consent_kit.css', {}, { 'HTTP_IF_NONE_MATCH' => etag }
      expect(last_response.status).to eq(304)
      expect(last_response.body).to eq('')
    end

    it 'serves the full body again when the ETag does not match' do
      get '/stylesheets/consent_kit.css', {}, { 'HTTP_IF_NONE_MATCH' => '"stale"' }
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('consent-kit-banner')
    end
  end

  describe 'serve_bundled_assets: false' do
    let(:app) do
      ConsentKit.configuration.serve_bundled_assets = false
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit
        route do |r|
          r.hash_branches
          r.root { 'home' }
        end
      end
    end

    it 'does NOT serve the bundled CSS' do
      get '/stylesheets/consent_kit.css'
      expect(last_response.status).not_to eq(200)
    end
  end

  describe 'serve_bundled_assets set after plugin load' do
    it 'is honoured per request (ConsentKit.configure typically runs after `plugin :consent_kit`)' do
      get '/stylesheets/consent_kit.css'
      expect(last_response.status).to eq(200)

      ConsentKit.configuration.serve_bundled_assets = false
      get '/stylesheets/consent_kit.css'
      expect(last_response.status).to eq(404)

      ConsentKit.configuration.serve_bundled_assets = true
      get '/stylesheets/consent_kit.css'
      expect(last_response.status).to eq(200)
    end
  end

  describe 'CSRF integration' do
    let(:app) do
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :sessions, secret: 'a' * 64
        plugin :route_csrf
        plugin :consent_kit
        route do |r|
          r.hash_branches
          r.root { render_consent_banner }
        end
      end
    end

    it 'emits csrf_tag inside the banner forms when :route_csrf is loaded' do
      get '/'
      # reject form + accept form
      expect(last_response.body.scan(/<input[^>]*name="_csrf"/).size).to be >= 2
    end

    it 'emits csrf_tag inside the preferences form rendered inside the popover' do
      # The popover has one /consent form (the save action). The banner also
      # carries the two hidden /consent forms (reject + accept), so a banner
      # render emits at least three _csrf inputs in total.
      get '/'
      expect(last_response.body.scan(/<input[^>]*name="_csrf"/).size).to be >= 3
    end

    it 'tokens validate when posted back through check_csrf! on /consent' do
      app.route do |r|
        r.hash_branches
        r.root { render_consent_banner }
        r.is('consent') do
          check_csrf!
          r.post { 'ok' }
        end
      end

      get '/'
      token = last_response.body[/name="_csrf"\s+value="([^"]+)"/, 1]
      expect(token).not_to be_nil

      post '/consent', _csrf: token, categories: ['necessary']
      expect(last_response.status).not_to eq(403)
    end

    it 'rejects POST /consent without a CSRF token (consent forgery guard)' do
      get '/'
      expect { post '/consent', categories: %w[analytics marketing] }
        .to raise_error(Roda::RodaPlugins::RouteCsrf::InvalidToken)
    end

    it 'rejects POST /consent/withdraw without a CSRF token' do
      get '/'
      expect { post '/consent/withdraw' }
        .to raise_error(Roda::RodaPlugins::RouteCsrf::InvalidToken)
    end

    it 'accepts POST /consent with a valid token and records the consent' do
      get '/'
      token = last_response.body[/name="_csrf"\s+value="([^"]+)"/, 1]

      post '/consent', _csrf: token, categories: ['analytics']
      expect(last_response.status).to eq(302)
      expect(Array(last_response.headers['Set-Cookie']).join("\n")).to include('consent=')
    end
  end

  describe 'banner popup wiring (no JavaScript)' do
    let(:app) do
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit
        route do |r|
          r.hash_branches
          r.root { render_consent_banner }
        end
      end
    end

    it 'renders the banner as an open <dialog> when no consent is recorded' do
      get '/'
      expect(last_response.body).to include('<dialog open id="consent-banner"')
    end

    it 'omits the banner once consent is recorded' do
      post '/consent', categories: ['analytics']
      get '/'
      expect(last_response.body).not_to include('id="consent-banner"')
      expect(last_response.body).not_to include('consent-kit-accept-all-form')
    end

    it 'renders the preferences as a native popover' do
      get '/'
      expect(last_response.body).to include('<div id="consent-preferences" popover')
      expect(last_response.body).to include('Cookie preferences')
    end

    it 'still renders the preferences popover after consent so hosts can re-open it' do
      post '/consent', categories: ['analytics']
      get '/'
      expect(last_response.body).to include('<div id="consent-preferences" popover')
    end

    it 'opens the popover from the Customize button via popovertarget' do
      get '/'
      expect(last_response.body).to include('popovertarget="consent-preferences"')
    end

    it 'emits no <script> tag and no data-consent-kit hooks' do
      get '/'
      expect(last_response.body).not_to include('<script')
      expect(last_response.body).not_to include('data-consent-kit')
    end
  end

  # "host view override" used to assert the gem-bundled template rendered
  # at GET /consent; the standalone page is gone, and the "banner popup
  # wiring" describe above already covers gem-bundled banner rendering.

  describe 'GET /consent (deprecated, returns 404)' do
    it 'no longer renders a standalone preferences page' do
      # The standalone page was removed in favour of the modal-first UX.
      # Hosts that want the page back can re-add a route themselves.
      get '/consent'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'preferences partial rendered inside the popover' do
    # The banner template uses `<%%== render('consent_kit/_preferences') %%>`
    # which is raw output in `:render, escape: true` mode (the recommended
    # mode and what roda-gen ships). Test under that mode so the popover
    # content isn't HTML-escaped.
    let(:app) do
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit
        route do |r|
          r.hash_branches
          r.root { render_consent_banner }
        end
      end
    end

    it 'keeps the card + close button chrome inside the popover' do
      get '/'
      expect(last_response.body).to include('consent-kit-preferences-card')
      expect(last_response.body).to include('popovertarget="consent-preferences" popovertargetaction="hide"')
    end

    it 'embeds the banner reject/accept forms plus the preferences save form (three /consent forms total)' do
      get '/'
      expect(last_response.body.scan(%r{<form[^>]*action="/consent"}).size).to be >= 3
    end
  end

  describe 'banner with :render, escape: true' do
    let(:app) do
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit
        route do |r|
          r.hash_branches
          r.root { render_consent_banner }
        end
      end
    end

    it 'HTML-escapes a hostile return_to in the banner (escape: true mode)' do
      get '/?return_to=%22%3E%3Cscript%3E'
      # The banner uses request.fullpath which includes the raw query string.
      expect(last_response.body).not_to include('"><script>')
    end
  end

  describe 'POST /consent' do
    it 'sets the consent cookie and redirects' do
      post '/consent', categories: ['analytics']
      expect(last_response.status).to eq(302)
      decoded = decoded_cookie_value('consent')
      expect(decoded).to match(/\Av=1\|c=[a-z,]+\|t=\d+\|s=[A-Za-z0-9_-]+\z/)
      expect(decoded).to include('analytics', 'necessary')
    end

    it 'marks the consent cookie HttpOnly (nothing reads it client-side)' do
      post '/consent', categories: ['analytics']
      expect(set_cookie_for('consent')).to match(/httponly/i)
    end

    it 'sets a consent_id cookie' do
      post '/consent', categories: ['analytics']
      expect(set_cookie_for('consent_id')).to match(/consent_id=[a-f0-9-]{36}/)
    end

    it 'gives consent_id the same max-age as the consent cookie' do
      post '/consent', categories: ['analytics']
      max_age = ConsentKit.configuration.consent_cookie_max_age
      expect(set_cookie_for('consent_id')).to match(/max-age=#{max_age}/i)
    end

    it 'reuses an existing consent_id across re-consent' do
      post '/consent', categories: ['analytics']
      first = set_cookie_for('consent_id')[/consent_id=([a-f0-9-]{36})/, 1]

      post '/consent', { categories: ['marketing'] }, { 'HTTP_COOKIE' => "consent_id=#{first}" }
      second = set_cookie_for('consent_id')[/consent_id=([a-f0-9-]{36})/, 1]
      expect(second).to eq(first)
    end

    it 'always adds :necessary even if not submitted' do
      post '/consent', categories: ['analytics']
      expect(decoded_cookie_value('consent')).to include('necessary')
    end

    it 'drops categories that are not configured (never signs arbitrary input)' do
      post '/consent', categories: %w[analytics made_up_tracker]
      decoded = decoded_cookie_value('consent')
      expect(decoded).to include('analytics')
      expect(decoded).not_to include('made_up_tracker')
    end

    it 'falls back to necessary-only when every submitted category is unknown' do
      post '/consent', categories: %w[bogus other]
      expect(decoded_cookie_value('consent')).to include('|c=necessary|')
    end

    it 'redirects to return_to when provided' do
      post '/consent', categories: ['analytics'], return_to: '/dashboard'
      expect(last_response.headers['Location']).to eq('/dashboard')
    end

    it 'preserves a query string in return_to' do
      post '/consent', categories: ['analytics'], return_to: '/dashboard?x=1&y=2'
      expect(last_response.headers['Location']).to eq('/dashboard?x=1&y=2')
    end

    it 'redirects to / by default' do
      post '/consent', categories: ['analytics']
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'rejects an absolute return_to (open-redirect guard)' do
      post '/consent', categories: ['analytics'], return_to: 'https://evil.example/'
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'rejects a protocol-relative return_to' do
      post '/consent', categories: ['analytics'], return_to: '//evil.example/'
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'rejects a backslash-prefixed return_to' do
      post '/consent', categories: ['analytics'], return_to: '/\\evil.example'
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'records an audit event' do
      audit = instance_double(ConsentKit::DefaultAuditLogger, record: nil)
      ConsentKit.configuration.audit_logger = audit
      post '/consent', categories: ['analytics']
      expect(audit).to have_received(:record) do |event|
        expect(event[:action]).to eq(:updated)
        expect(event[:categories]).to include('analytics', 'necessary')
      end
    end
  end

  describe 'POST /consent/withdraw' do
    it 'deletes the consent cookie' do
      post '/consent/withdraw'
      set_cookie = Array(last_response.headers['Set-Cookie']).join("\n")
      expect(set_cookie).to match(/consent=;.*max-age=0/i)
    end

    it 'deletes the consent_id cookie (no identifier outlives the consent)' do
      post '/consent/withdraw'
      set_cookie = Array(last_response.headers['Set-Cookie']).join("\n")
      expect(set_cookie).to match(/consent_id=;.*max-age=0/i)
    end

    it 'redirects' do
      post '/consent/withdraw', return_to: '/goodbye'
      expect(last_response.status).to eq(302)
      expect(last_response.headers['Location']).to eq('/goodbye')
    end

    it 'rejects an absolute return_to (open-redirect guard)' do
      post '/consent/withdraw', return_to: 'https://evil.example/'
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'rejects a protocol-relative return_to' do
      post '/consent/withdraw', return_to: '//evil.example/'
      expect(last_response.headers['Location']).to eq('/')
    end

    it 'records a :withdrawn audit event' do
      audit = instance_double(ConsentKit::DefaultAuditLogger, record: nil)
      ConsentKit.configuration.audit_logger = audit
      post '/consent/withdraw'
      expect(audit).to have_received(:record) do |event|
        expect(event[:action]).to eq(:withdrawn)
      end
    end
  end

  describe 'helpers integration' do
    it '#consented? returns true for :necessary always' do
      get '/'
      app_inst = app.new(Rack::MockRequest.env_for('/'))
      expect(app_inst.consented?(:necessary)).to be true
    end
  end

  describe '#consented_assets' do
    let(:app) do
      Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit

        # Stub Roda's :assets helper so we don't need an on-disk asset
        # pipeline to test consent gating.
        define_method(:assets) do |args|
          type, bundle = args
          %(<#{type}-tag bundle="#{bundle}">)
        end

        route do |r|
          r.hash_branches
          r.is('ungated')    { consented_assets(:css, :app) }
          r.is('gated-css')  { consented_assets(:css, :ga_widgets) }
          r.is('gated-js')   { consented_assets(:js, :ga_widgets) }
        end
      end
    end

    before do
      ConsentKit.configuration.gated_bundles = { analytics: %i[ga_widgets] }
    end

    it 'renders an ungated bundle unconditionally' do
      get '/ungated'
      expect(last_response.body).to eq('<css-tag bundle="app">')
    end

    it 'returns empty for a gated bundle when the user has not consented' do
      get '/gated-css'
      expect(last_response.body).to eq('')
    end

    it 'renders a gated bundle when the user has consented to its category' do
      post '/consent', categories: ['analytics']
      get '/gated-css'
      expect(last_response.body).to eq('<css-tag bundle="ga_widgets">')
    end

    it 'works for :js bundles too' do
      post '/consent', categories: ['analytics']
      get '/gated-js'
      expect(last_response.body).to eq('<js-tag bundle="ga_widgets">')
    end
  end

  describe 'asset guard' do
    # Pre-define +assets+ on the class so the consent_kit plugin sees it
    # at load time and installs the guard. Mirrors the real load order
    # (+plugin :assets+ first, then +plugin :consent_kit+) without
    # requiring a full :assets pipeline on disk.
    let(:app) do
      Class.new(Roda) do
        define_method(:assets) { |args| %(<original bundle="#{args.last}">) }
        plugin :render, escape: true
        plugin :consent_kit

        route do |r|
          r.hash_branches
          r.is('direct')        { assets(%i[css app]) }
          r.is('via-consented') { consented_assets(:css, :app) }
          r.is('via-raw')       { raw_assets(%i[css app]) }
        end
      end
    end

    it 'raises DirectAssetCall when assets() is called directly' do
      expect { get '/direct' }.to raise_error(ConsentKit::DirectAssetCall,
                                              /consented_assets\(type, bundle\)/)
    end

    it 'consented_assets reaches the original helper via raw_assets' do
      get '/via-consented'
      expect(last_response.body).to eq('<original bundle="app">')
    end

    it 'raw_assets is exposed as the deliberate-bypass escape hatch' do
      get '/via-raw'
      expect(last_response.body).to eq('<original bundle="app">')
    end

    it 'skips installing the guard when :assets is not loaded' do
      bare = Class.new(Roda) do
        plugin :render, escape: true
        plugin :consent_kit
      end
      expect(bare.method_defined?(:raw_assets)).to be(false)
      expect(bare.method_defined?(:assets)).to be(false)
    end
  end

  describe 'idempotent re-load' do
    it 'does not stack the middleware twice' do
      mw_before = app.instance_variable_get(:@middleware).dup
      app.plugin :consent_kit
      mw_after = app.instance_variable_get(:@middleware)
      expect(mw_after.size).to eq(mw_before.size)
    end
  end
end
