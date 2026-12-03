# frozen_string_literal: true

require 'consent_kit'
class Roda
  module RodaPlugins
    # The consent_kit plugin wires ConsentKit's CSP/nonce middleware, the
    # +/consent+ preferences and save routes, the bundled banner and
    # preferences views, the bundled CSS, and the audit logger into a
    # Roda application. The consent flow needs no JavaScript.  It is designed for cookie-consent flows on
    # multilingual sites: a signed consent cookie carries the user's choice,
    # the middleware sets the Content-Security-Policy header per request
    # based on consented services, and helpers render registered scripts and
    # styles only after consent.
    #
    # = Usage
    #
    # The plugin is loaded normally and configured through the +ConsentKit+
    # module:
    #
    #   class App < Roda
    #     plugin :consent_kit
    #   end
    #
    #   ConsentKit.configure do |c|
    #     c.policy_version = '2026-01-01'
    #     c.signing_key    = ENV.fetch('CONSENT_SIGNING_KEY')
    #     c.ip_hash_salt   = ENV.fetch('CONSENT_IP_HASH_SALT')
    #     c.service :ga4,
    #               category: :analytics,
    #               url: 'https://www.googletagmanager.com/gtag/js?id=GA-XXX'
    #   end
    #
    # After loading, the app:
    #
    # * Has +ConsentKit::Middleware+ inserted into its Rack middleware stack.
    #   The middleware publishes a per-request CSP nonce at
    #   +env['consent_kit.nonce']+ before invoking the app, then reads
    #   +env['consent_kit.rendered']+ after the app runs to build the final
    #   +Content-Security-Policy+ header that allows the services that
    #   templates actually rendered.
    # * Mounts a hash-branch route that serves the bundled
    #   +/stylesheets/consent_kit.css+ directly from memory.
    # * Mounts two routes via the +:hash_branches+ plugin:
    #   * +POST /consent+ writes the signed consent cookie, records an audit
    #     event, and redirects to the supplied +return_to+ path (or +/+).
    #   * +POST /consent/withdraw+ deletes the consent and +consent_id+
    #     cookies, records an audit event, and redirects.
    #
    #   Both routes call +check_csrf!+ when the host app loads Roda's
    #   +:route_csrf+ plugin; the bundled forms emit matching
    #   +csrf_tag('/consent')+ tokens. Load +:route_csrf+ (and
    #   +:sessions+) BEFORE +:consent_kit+ so consent choices cannot be
    #   forged by cross-site form posts.
    # +GET /consent+ is not mounted: the preferences UI is a native HTML
    # popover rendered by +render_consent_banner+. Re-open it with
    # +<button type="button" popovertarget="consent-preferences">+ anywhere
    # (typically a footer link). Hosts that still want a standalone page
    # can wire their own +r.get('consent') { view('consent_kit/preferences') }+.
    # * Adds the bundled +locales/*.yml+ files to +I18n.load_path+ (when
    #   +i18n+ is loaded) so the banner and preferences translate
    #   automatically.
    # * Mixes +ConsentKit::Helpers+ into the routing scope, exposing
    #   +render_consent_banner+, +render_consent_preferences+,
    #   +render_consented_scripts+, +render_consented_styles+,
    #   +render_service+, +consented?+, +consent_recorded?+,
    #   +consent_csp_header+, and +consent_nonce+.
    #
    # = Dependencies
    #
    # Loads the +:render+, +:hash_branches+, and +:cookies+ plugins.
    #
    # = Methods
    #
    # This plugin adds the following instance methods (mixed in from
    # +ConsentKit::Helpers+):
    #
    # consented?(category) :: Whether the user has consented to a category.
    # consented_categories :: Symbols for all consented categories.
    # consent_recorded? :: Whether a valid signed consent cookie is present.
    # consent_csp_header :: Per-request CSP header value.
    # consent_nonce :: Per-request CSP nonce for inline scripts.
    # render_consented_scripts :: All consented global :script services.
    # render_consented_styles :: All consented global :style services.
    # render_service(name) :: A single service if consent and scope allow.
    # render_consent_banner :: The bundled banner partial. Emits the open
    #                          banner only while no consent is recorded,
    #                          and always emits the preferences popover.
    # render_consent_preferences :: The granular preferences partial
    #                               rendered inside the popover. Open it
    #                               from anywhere via a button with
    #                               +popovertarget="consent-preferences"+.
    # consent_recorded_at :: Time the user last saved a choice, or nil.
    module ConsentKit
      GEM_ROOT = File.expand_path('../../..', __dir__).freeze
      GEM_VIEWS = File.join(GEM_ROOT, 'views').freeze
      GEM_PUBLIC = File.join(GEM_ROOT, 'public').freeze
      GEM_LOCALES_GLOB = File.join(GEM_ROOT, 'locales', '*.yml').freeze
      CONSENT_CSS = File.binread(
        File.join(GEM_PUBLIC, 'stylesheets/consent_kit.css')
      ).freeze
      CONSENT_CSS_ETAG = %("#{Digest::SHA256.hexdigest(CONSENT_CSS)[0, 32]}").freeze
      # The bundled file only changes with a gem release and the URL is
      # not fingerprinted, so a short max-age plus ETag revalidation keeps
      # clients fresh without refetching the bytes on every page view.
      ASSET_CACHE_CONTROL = 'public, max-age=86400'

      def self.load_dependencies(app)
        app.plugin :render
        app.plugin :hash_branches
        app.plugin :cookies
        app.plugin :additional_view_directories, []

        install_asset_guard(app)
      end

      # If Roda's +:assets+ plugin is already loaded, alias its +assets+
      # helper to +raw_assets+ and replace the original with a stub that
      # raises +ConsentKit::DirectAssetCall+. Every asset URL then has to
      # go through +consented_assets+ (which calls +raw_assets+ after
      # checking +Configuration#gated_bundles+), or through +raw_assets+
      # directly when a deliberate bypass is needed.
      #
      # Load order matters: declare +plugin :consent_kit+ AFTER
      # +plugin :assets+ to install the guard. If +:assets+ isn't loaded
      # when this plugin loads, the guard is silently skipped and
      # +consented_assets+ falls back to the bare +assets+ helper.
      def self.install_asset_guard(app)
        return unless app.method_defined?(:assets)

        app.alias_method(:raw_assets, :assets)
        message = 'assets() bypasses ConsentKit — use consented_assets(type, bundle) ' \
                  '(or raw_assets if the bypass is intentional)'
        app.define_method(:assets) do |*, **|
          raise ::ConsentKit::DirectAssetCall, message
        end
      end

      # The bundled views output csrf_tag and nested partials through
      # Erubi's <%== %>, which is only raw when :render runs with
      # escape: true. Under escape: false the same tag escapes, the
      # CSRF inputs render as text and the consent forms silently
      # break, so refuse to load rather than half-work.
      def self.require_escape_mode!(app)
        return if app.opts[:render]&.[](:escape)

        raise ::ConsentKit::ConfigurationError,
              'consent_kit requires Roda\'s :render plugin with escape: true — ' \
              'load `plugin :render, escape: true` before `plugin :consent_kit`'
      end

      def self.configure(app)
        return if app.opts[:consent_kit]

        app.opts[:consent_kit] = true
        require_escape_mode!(app)

        # Register the gem's bundled views as a fallback. The host app's
        # `views/` is searched first by the :render plugin, so dropping
        # any of `views/consent_kit/{_banner,_preferences,preferences}.erb`
        # in the host overrides the bundled template. The plugin also
        # adds the gem path to :render's allowed_paths automatically.
        existing_view_dirs = Array(app.opts[:additional_view_directories])
        app.plugin :additional_view_directories, (existing_view_dirs + [GEM_VIEWS]).uniq

        app.use ::ConsentKit::Middleware

        # The bundled CSS is served from /stylesheets/consent_kit.css
        # unless the host opts out, e.g. to ship their own file at the
        # same URL. Serving it through a hash branch avoids another Rack
        # middleware on every request.
        #
        # The branch is registered unconditionally and consults
        # +serve_bundled_assets+ per request: the documented setup runs
        # +ConsentKit.configure+ AFTER +plugin :consent_kit+, so a
        # load-time check would silently ignore the host's opt-out. A nil
        # body from the matched route renders as an empty 404.
        app.hash_branch('stylesheets') do |r|
          r.get('consent_kit.css') do
            serve_consent_css(r) if ::ConsentKit.configuration.serve_bundled_assets
          end
        end

        # Top-level ::I18n; bare `I18n` would resolve to `Roda::I18n` (from
        # roda-i18n) via Ruby constant lookup inside RodaPlugins::ConsentKit.
        # i18n is a hard dependency required by consent_kit.rb, so no guard.
        ::I18n.load_path |= Dir[GEM_LOCALES_GLOB]

        app.hash_branch('consent') do |r|
          r.post(true) { record_consent(r) }
          r.post('withdraw') { withdraw_consent(r) }
        end
      end

      module InstanceMethods
        include ::ConsentKit::Helpers

        private

        # Serves the boot-frozen bundled CSS with caching headers,
        # answering conditional requests with an empty 304 so repeat
        # page views don't refetch the bytes.
        def serve_consent_css(r)
          response['Cache-Control'] = ASSET_CACHE_CONTROL
          response['ETag'] = CONSENT_CSS_ETAG

          if r.env['HTTP_IF_NONE_MATCH'] == CONSENT_CSS_ETAG
            response.status = 304
            ''
          else
            response['Content-Type'] = 'text/css'
            CONSENT_CSS
          end
        end

        # Save the consent cookie, write an audit event, and redirect.
        def record_consent(r)
          verify_consent_csrf!

          # Only sign categories the host actually configured. The form
          # payload is attacker-controlled; without this filter the server
          # would HMAC-vouch for arbitrary strings it never offered.
          allowed    = ::ConsentKit.categories.map(&:to_s)
          categories = Array(r.params['categories']).map(&:to_s) & allowed
          categories << 'necessary' unless categories.include?('necessary')

          consent_id = r.cookies['consent_id'] || SecureRandom.uuid
          write_consent_cookies(r, categories, consent_id)

          ::ConsentKit.audit_logger.record(
            ::ConsentKit::AuditEvent.build(
              action:     :updated,
              categories:,
              request:    r,
              user_id:    respond_to?(:current_user) ? current_user&.id : nil,
              consent_id:
            )
          )

          r.redirect(safe_return_to(r.params['return_to']))
        end

        # Sets the signed consent cookie and the consent_id correlation
        # cookie with a shared lifetime. Both HttpOnly, nothing reads
        # them client-side.
        def write_consent_cookies(r, categories, consent_id)
          max_age = ::ConsentKit.configuration.consent_cookie_max_age

          response.set_cookie(
            ::ConsentKit.configuration.consent_cookie_name,
            value:     ::ConsentKit::CookieCodec.encode(categories),
            path:      '/',
            max_age:,
            httponly:  true,
            secure:    r.ssl?,
            same_site: :lax
          )

          response.set_cookie(
            'consent_id',
            value:     consent_id,
            path:      '/',
            max_age:,
            httponly:  true,
            secure:    r.ssl?,
            same_site: :lax
          )
        end

        # Delete the consent cookie and write a withdrawal audit event.
        # The +consent_id+ identifier cookie is deleted too: an identifier
        # minted to track a consent must not outlive the consent's
        # withdrawal. Its value is still captured in the audit event below
        # (read from the request) so the withdrawal remains attributable.
        def withdraw_consent(r)
          verify_consent_csrf!

          response.delete_cookie(::ConsentKit.configuration.consent_cookie_name, path: '/')
          response.delete_cookie('consent_id', path: '/')

          ::ConsentKit.audit_logger.record(
            ::ConsentKit::AuditEvent.build(
              action:     :withdrawn,
              categories: [],
              request:    r,
              consent_id: r.cookies['consent_id']
            )
          )

          r.redirect(safe_return_to(r.params['return_to']))
        end

        # Enforces CSRF on the consent POST routes when Roda's
        # +:route_csrf+ plugin is loaded (the bundled views already emit
        # matching +csrf_tag('/consent')+ tokens). Without this check a
        # cross-site form could silently overwrite a victim's consent —
        # e.g. force "accept all" — which is exactly the class of consent
        # forgery this gem exists to prevent. Hosts without +:route_csrf+
        # are unaffected (no-op), but loading it is strongly recommended.
        def verify_consent_csrf!
          check_csrf! if respond_to?(:check_csrf!)
        end

        # Returns +value+ only when it is a same-origin relative path
        # (a non-empty string starting with a single +/+ that isn't
        # +//...+ or +/\...+), otherwise +/+. Guards the +return_to+
        # parameter on the POST redirects: without it a crafted form such
        # as +return_to=https://evil.example+ or
        # +return_to=javascript:alert(1)+ would bounce the user off-site
        # (or worse) right after they save consent — HTML-escaping alone
        # does not neutralise a +javascript:+ URI.
        def safe_return_to(value)
          return '/' unless value.is_a?(String) && !value.empty?
          return '/' unless value.start_with?('/')
          return '/' if value.start_with?('//', '/\\')

          value
        end
      end
    end

    register_plugin(:consent_kit, ConsentKit)
  end
end
