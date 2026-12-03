# frozen_string_literal: true

require 'rack/utils'

module ConsentKit
  module Helpers
    PARSED_COOKIE_ENV = 'consent_kit.parsed_cookie'
    NO_CONSENT        = Object.new.freeze
    NECESSARY_ONLY    = [:necessary].freeze

    # Returns the list of consented category symbols for the current request.
    # The array is frozen: it is cached in the request env and shared with
    # the middleware (which builds the CSP header from it after the app
    # runs), so callers must not mutate it.
    def consented_categories
      payload = parse_consent_cookie
      payload ? payload[:categories] : NECESSARY_ONLY
    end

    # True if the user has consented to the given category.
    # Necessary is always true.
    def consented?(category)
      category = category.to_sym
      return true if category == :necessary

      consented_categories.include?(category)
    end

    # True if a valid consent cookie is present for the current policy_version.
    # A signed cookie that fails verification, or whose embedded version no
    # longer matches Configuration#policy_version, is treated as absent so
    # the banner re-appears.
    def consent_recorded?
      !parse_consent_cookie.nil?
    end

    # UTC Time the user last saved a consent choice, or nil if no
    # choice has been recorded yet. The bundled preferences view
    # uses this to render "Your choice: <date>" in the bottom meta
    # bar; hosts can use it for their own audit / debug surfaces.
    def consent_recorded_at
      payload = parse_consent_cookie
      payload && payload[:recorded_at]
    end

    # Renders all global :script services that are consented and in scope.
    def render_consented_scripts
      render_global_services(:script)
    end

    # Renders all global :style services that are consented and in scope.
    # Place this in <head> alongside your own stylesheet tags.
    def render_consented_styles
      render_global_services(:style)
    end

    # Renders a single service if consent and scope allow it.
    # Use this in templates for :on_demand or path-scoped services.
    #
    # For +:script+ and +:style+ resource types the helper emits the
    # corresponding HTML tag. For +:font+, +:image+, and +:frame+ types
    # the helper returns an empty string but still records the service
    # as "rendered" for CSP purposes — call it on pages that use the
    # resource so the middleware widens the CSP directives accordingly.
    def render_service(name)
      render_service_object(ConsentKit.registry.fetch(name))
    end

    # Renders a Roda :assets bundle, optionally gated by consent.
    #
    # If the bundle is registered under Configuration#gated_bundles for
    # a category the user has not consented to, returns an empty string.
    # Otherwise delegates to Roda's :assets helper.
    #
    #   <%== consented_assets(:css, :app)        %>  # always rendered
    #   <%== consented_assets(:js, :ga_widgets)  %>  # only if :analytics consented
    #
    # The bundle->category mapping lives in ConsentKit configuration so
    # the layout doesn't repeat consent checks per bundle.
    def consented_assets(type, bundle)
      required = ConsentKit.configuration.bundle_consent_category(bundle)
      return '' if required && !consented?(required)

      # +raw_assets+ is the alias the +:consent_kit+ Roda plugin installs
      # when Roda's +:assets+ was loaded first; calling it bypasses the
      # guard. If the host loaded the plugins in the other order (or
      # stubbed +assets+ directly in a test) +raw_assets+ won't exist —
      # fall through to the bare helper so this method still works.
      helper = respond_to?(:raw_assets) ? :raw_assets : :assets
      send(helper, [type, bundle])
    end

    # Renders the consent banner partial. The host app can override by
    # adding views/consent_kit/_banner.erb to its own views directory
    # (the :additional_view_directories plugin makes Roda search there
    # first and fall back to the gem's bundled template).
    def render_consent_banner
      render('consent_kit/_banner')
    end

    # Renders the preferences partial — the card with a close button
    # that render_consent_banner wraps in the consent-preferences
    # popover. Call it directly from a host-mounted standalone page.
    # See render_consent_banner for how to override the template.
    def render_consent_preferences
      render('consent_kit/_preferences')
    end

    # Builds the CSP header value for the current request. The
    # middleware sets the same value on the response automatically;
    # use this helper only if you need to emit CSP yourself — for
    # example as a +<meta http-equiv="Content-Security-Policy">+ tag,
    # or from a host route that bypasses the middleware. Setting both
    # is redundant; pick one source for CSP.
    def consent_csp_header
      CspBuilder.new(
        ConsentKit.registry,
        consented_categories,
        request.path_info,
        nonce:    consent_nonce,
        rendered: request.env[Middleware::RENDERED_ENV]
      ).build
    end

    # The per-request CSP nonce, allocated lazily on first use and read
    # by the middleware after the app runs. Use this when emitting any
    # of your own inline <script> tags so they pass CSP; requests that
    # never call it get no nonce and no widened script-src.
    def consent_nonce
      request.env[Middleware::NONCE_ENV] ||= SecureRandom.base64(16)
    end

    private

    # Decodes (and HMAC-verifies) the consent cookie once per request and
    # caches the result in the request env. The cached value is either
    # NO_CONSENT or a frozen +{ categories:, recorded_at: }+ hash whose
    # +:categories+ are symbols and always include +:necessary+. The
    # middleware reads the same env entry after the app runs, so the
    # signature is not re-verified when building the CSP header.
    def parse_consent_cookie
      env = request.env
      cached = env[PARSED_COOKIE_ENV]
      return nil if cached.equal?(NO_CONSENT)
      return cached if cached

      raw = request.cookies[ConsentKit.configuration.consent_cookie_name]
      decoded = CookieCodec.decode_full(raw)
      unless decoded
        env[PARSED_COOKIE_ENV] = NO_CONSENT
        return nil
      end

      categories = decoded[:categories].map(&:to_sym)
      categories << :necessary unless categories.include?(:necessary)
      env[PARSED_COOKIE_ENV] = {
        categories:  categories.freeze,
        recorded_at: decoded[:recorded_at]
      }.freeze
    end

    def render_global_services(type)
      ConsentKit.registry.global_services
                .select { it.resource_type == type }
                .map { render_service_object(it) }
                .join("\n")
    end

    def render_service_object(service)
      return '' unless service.necessary? || consented?(service.category)
      return '' unless service.matches_path?(request.path_info)

      record_rendered(service.name)

      case service.resource_type
      when :script
        render_script_tag(service)
      when :style
        render_style_tag(service)
      else
        # :font, :image, and :frame are referenced from CSS or content,
        # not emitted as tags. The CSP allowance is what enables them.
        ''
      end
    end

    def record_rendered(name)
      (request.env[Middleware::RENDERED_ENV] ||= Set.new) << name.to_sym
    end

    def render_script_tag(service)
      src = service.local_asset || service.url
      if src
        %(<script src="#{Rack::Utils.escape_html(src)}" async></script>)
      elsif service.inline
        content = service.inline.respond_to?(:call) ? service.inline.call : service.inline
        %(<script nonce="#{Rack::Utils.escape_html(consent_nonce)}">#{content}</script>)
      else
        ''
      end
    end

    def render_style_tag(service)
      href = service.local_asset || service.url
      return '' unless href

      %(<link rel="stylesheet" href="#{Rack::Utils.escape_html(href)}">)
    end
  end
end
