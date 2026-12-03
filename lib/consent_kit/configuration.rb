# frozen_string_literal: true

require 'logger'

module ConsentKit
  # Process-wide configuration for ConsentKit. Instantiated lazily by
  # ConsentKit.configuration and typically set up once at boot via
  # ConsentKit.configure.
  #
  # = Attributes
  #
  # registry :: The ConsentKit::Registry of declared services (read-only;
  #             populated via #service).
  # logger :: General-purpose +Logger+-compatible object used for
  #           operational messages (registry validation warnings, cookie
  #           decode failures, etc.) and as the default sink for
  #           +audit_logger+. Default: <tt>Logger.new($stdout)</tt>. Pass
  #           the host app's logger here to merge consent_kit output into
  #           the same stream.
  # audit_logger :: Object responding to +#record(event_hash)+. Defaults
  #                 to ConsentKit::DefaultAuditLogger wrapping +logger+,
  #                 so setting +logger+ alone is enough to redirect audit
  #                 output. Assign a custom object to record events
  #                 elsewhere (e.g. database).
  # categories :: Array of category symbols recognised by the banner /
  #               preferences UI. Defaults to DEFAULT_CATEGORIES.
  # policy_version :: String version stamp embedded in the signed cookie.
  #                   Bump it to invalidate existing consent (e.g. after
  #                   publishing a new privacy policy) so the banner
  #                   re-appears.
  # consent_cookie_name :: Name of the signed consent cookie. Default
  #                        +'consent'+.
  # consent_cookie_max_age :: Lifetime of the consent cookie in seconds.
  #                           Default ~6 months (180 days).
  # ip_hash_salt :: Required secret used by ConsentKit.hash_ip when
  #                 building audit events. Must be set before recording.
  # signing_key :: Required HMAC key used by ConsentKit::CookieCodec.
  # serve_bundled_assets :: When true (default), the Roda plugin serves
  #                         +/stylesheets/consent_kit.css+ from memory via
  #                         a hash-branch route. Set to false (checked per
  #                         request, so any time before or after plugin
  #                         load works) to ship your own file at the
  #                         same URL from the host app's +public/+
  #                         directory.
  # emit_csp :: When true (default), the middleware emits a
  #             +Content-Security-Policy+ header — consent_kit's built-in base
  #             (CspBuilder::BASE_HEADER) plus the consented third-party
  #             domains and per-request nonce. Set it to false when the HOST
  #             APP owns CSP itself (e.g. Roda's +:content_security_policy+
  #             plugin) and its policy already covers everything consent_kit
  #             needs: consent_kit then does no CSP work at all (no header, no
  #             per-request inspection), leaving the app the single emitter.
  #             Only safe when the app's CSP covers any +gated_bundles+
  #             third-party sources — a static app CSP can't add domains per
  #             consent choice.
  # csp_replace :: When true (default), the middleware always sets the
  #                +Content-Security-Policy+ header on responses, even
  #                when downstream middleware or the app has already set
  #                one. Set to false to defer to an existing header when
  #                present (ConsentKit only sets CSP if no other source
  #                did). Host apps must explicitly opt out, because the
  #                gem's promise — "templates only render scripts the
  #                user consented to and CSP matches" — relies on the
  #                middleware's CSP being authoritative.
  # gated_bundles :: Maps consent categories to the Roda +:assets+ bundle
  #                  names that require that category. Bundles not listed
  #                  here render unconditionally. See
  #                  ConsentKit::Helpers#consented_assets.
  #
  #                    c.gated_bundles = {
  #                      analytics: %i[ga_widgets admin_analytics],
  #                      marketing: %i[fb_pixel]
  #                    }
  # privacy_policy_path :: Path to the host app's privacy policy page,
  #                        rendered as a secondary link inside the
  #                        banner ("Privacy policy" next to "Customize").
  #                        Nil by default — when nil, the link is
  #                        omitted from the banner.
  class Configuration
    # Default category symbols offered by the bundled banner and
    # preferences views. +:necessary+ is always granted regardless of
    # user choice and is included here for completeness.
    DEFAULT_CATEGORIES = %i[necessary functional analytics marketing social].freeze

    attr_reader   :registry, :gated_bundles
    attr_accessor :logger,
                  :categories, :policy_version,
                  :consent_cookie_name, :consent_cookie_max_age,
                  :ip_hash_salt, :signing_key,
                  :serve_bundled_assets,
                  :csp_replace,
                  :emit_csp,
                  :privacy_policy_path
    attr_writer   :audit_logger

    def initialize
      @registry               = Registry.new
      @logger                 = ::Logger.new($stdout)
      @audit_logger           = nil
      @categories             = DEFAULT_CATEGORIES.dup
      @policy_version         = '1'
      @consent_cookie_name    = 'consent'
      @consent_cookie_max_age = 6 * 30 * 24 * 60 * 60 # six months
      @ip_hash_salt           = nil
      @signing_key            = nil
      @serve_bundled_assets   = true
      @csp_replace            = true
      @emit_csp               = true
      @privacy_policy_path    = nil
      self.gated_bundles      = {}
    end

    # Assigns the category => bundles mapping and precomputes the
    # inverted bundle => category lookup, since #bundle_consent_category
    # is called per gated bundle on every request.
    def gated_bundles=(mapping)
      @gated_bundles = mapping || {}
      @bundle_categories = {}
      @gated_bundles.each do |category, bundles|
        Array(bundles).each { |b| @bundle_categories[b.to_sym] = category.to_sym }
      end
      @gated_bundles
    end

    # Returns the configured audit logger, lazily building a
    # DefaultAuditLogger wrapped around +logger+ when one was not
    # explicitly assigned. The laziness is what lets host apps set
    # +logger+ inside the +configure+ block and have the default audit
    # logger pick it up.
    def audit_logger
      @audit_logger ||= DefaultAuditLogger.new(@logger)
    end

    # Register a third-party service in the consent registry.
    # See ConsentKit::Service for available keyword options.
    def service(name, **)
      @registry.register(Service.new(name: name, **))
    end

    # Returns the consent category symbol that gates the given Roda
    # +:assets+ bundle, or +nil+ if the bundle is not consent-gated.
    def bundle_consent_category(bundle)
      @bundle_categories[bundle.to_sym]
    end
  end
end
