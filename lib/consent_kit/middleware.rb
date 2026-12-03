# frozen_string_literal: true

require 'rack/version'

module ConsentKit
  # Sets the Content-Security-Policy header on every response based on
  # the current consent state and registered services for the request path.
  # Skips CSP entirely when Configuration#emit_csp is false — for host apps
  # that own CSP themselves (e.g. Roda's :content_security_policy plugin).
  #
  # Helpers publish env['consent_kit.nonce'] lazily only when a view
  # requests a nonce for inline <script> tags. Requests with no inline
  # scripts do not allocate randomness or widen script-src with a nonce.
  # After the app runs, the middleware reads env['consent_kit.rendered']
  # (a Set of service names that templates actually rendered) so that
  # :on_demand services only widen CSP on pages that use them.
  class Middleware
    NONCE_ENV            = 'consent_kit.nonce'
    RENDERED_ENV         = 'consent_kit.rendered'
    NECESSARY_CATEGORIES = [:necessary].freeze

    # Rack 3 requires lowercase header names; Rack 2 keeps the canonical
    # casing. Writing the wrong casing into a plain header hash under
    # Rack 3 fails Rack::Lint, and alongside an app-set lowercase CSP it
    # would emit two CSP headers, which browsers intersect. Both casings
    # are deleted before the write so only one header ever goes out.
    RACK_3         = Gem::Version.new(Rack.release) >= Gem::Version.new('3')
    CSP_HEADER     = (RACK_3 ? 'content-security-policy' : 'Content-Security-Policy').freeze
    CSP_HEADER_ALT = (RACK_3 ? 'Content-Security-Policy' : 'content-security-policy').freeze

    def initialize(app)
      @app = app
    end

    def call(env)
      status, headers, body = @app.call(env)
      config = ConsentKit.configuration

      if config.emit_csp && (config.csp_replace || existing_csp(headers).nil?)
        registry = config.registry
        nonce = env[NONCE_ENV]

        value = if registry.empty?
                  CspBuilder.base_header(nonce)
                else
                  CspBuilder.new(
                    registry,
                    categories(env, config.consent_cookie_name),
                    env['PATH_INFO'],
                    nonce:,
                    rendered: env[RENDERED_ENV]
                  ).build
                end

        headers.delete(CSP_HEADER_ALT)
        headers[CSP_HEADER] = value
      end

      [status, headers, body]
    end

    private

    # The helpers cache their decode of the consent cookie in the request
    # env (see Helpers#parse_consent_cookie), so on any request where a
    # view checked consent the HMAC has already been verified once —
    # reuse that instead of decoding again. The decode fallback only runs
    # when the app never touched the cookie.
    def categories(env, cookie_name)
      cached = env[Helpers::PARSED_COOKIE_ENV]
      return NECESSARY_CATEGORIES if cached.equal?(Helpers::NO_CONSENT)
      return cached[:categories] if cached

      return NECESSARY_CATEGORIES unless env['HTTP_COOKIE']&.include?(cookie_name)

      request = Rack::Request.new(env)
      decoded = CookieCodec.decode(request.cookies[cookie_name])
      return NECESSARY_CATEGORIES unless decoded

      categories = decoded.map(&:to_sym)
      categories << :necessary unless categories.include?(:necessary)
      categories
    end

    # The downstream app or another middleware may have set a CSP under
    # either casing (a plain hash is not case-insensitive). Look up both
    # when deciding whether a CSP already exists.
    def existing_csp(headers)
      headers[CSP_HEADER] || headers[CSP_HEADER_ALT]
    end
  end
end
