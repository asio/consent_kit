# frozen_string_literal: true

module ConsentKit
  # Builds a Content-Security-Policy header per request based on which
  # services are in scope and consented for the current path. Groups
  # contacts by resource_type so each CSP directive only allows the
  # domains relevant to it.
  #
  # A service is "active" for CSP purposes when:
  #   - the user has consented to its category (or it is necessary), AND
  #   - either its scope matches the current path (:global / path patterns),
  #     or it appears in `rendered` (an :on_demand service that a template
  #     actually rendered this request).
  #
  # When a per-request nonce is published (env['consent_kit.nonce'],
  # exposed to templates as +consent_nonce+), it is unconditionally
  # added to +script-src+ so the host app can attach it to inline
  # <script> tags. Restricting the nonce to "only services with
  # inline content" turned ad-hoc host inline scripts (e.g. consent
  # banner UI plumbing) into CSP violations even when properly nonced.
  class CspBuilder
    EMPTY_SET = Set.new.freeze
    # Directives that never vary with consent state. +base-uri+ stops an
    # injected <base> tag from redirecting every relative script URL,
    # +form-action+ keeps forms (including the consent forms themselves)
    # posting same-origin, and +object-src 'none'+ disables plugin
    # embeds; all three are static hardening with no consent dimension.
    TAIL_DIRECTIVES = [
      "base-uri 'self'",
      "form-action 'self'",
      "object-src 'none'"
    ].freeze
    # Single source of truth for the consent-varying directives: the
    # base sources every request gets, and which resource_type group
    # widens the directive with consented contacts (nil never widens).
    # BASE_DIRECTIVES and the per-request build both derive from this,
    # so the static and dynamic paths cannot drift apart.
    BASE_SOURCES = {
      'default-src' => { sources: ["'self'"],          type: nil },
      'script-src'  => { sources: ["'self'"],          type: :script },
      'style-src'   => { sources: ["'self'"],          type: :style },
      'font-src'    => { sources: ["'self'"],          type: :font },
      'img-src'     => { sources: ["'self'", 'data:'], type: :image },
      'connect-src' => { sources: ["'self'"],          type: :script },
      'frame-src'   => { sources: ["'self'"],          type: :frame }
    }.freeze
    BASE_DIRECTIVES = (BASE_SOURCES.map { |name, spec| "#{name} #{spec[:sources].join(' ')}" } +
                       TAIL_DIRECTIVES).freeze
    BASE_HEADER = BASE_DIRECTIVES.join('; ').freeze

    # base_header(nonce) splices the per-request nonce into script-src by
    # string concatenation instead of rebuilding all directives per
    # request. The two halves are derived from BASE_DIRECTIVES, split
    # right after the script-src entry, so they can never drift from it.
    script_src_at = BASE_DIRECTIVES.index { it.start_with?('script-src ') }
    BASE_HEADER_NONCE_PREFIX = "#{BASE_DIRECTIVES[..script_src_at].join('; ')} 'nonce-".freeze
    BASE_HEADER_NONCE_SUFFIX = "'; #{BASE_DIRECTIVES[(script_src_at + 1)..].join('; ')}".freeze

    def self.base_header(nonce = nil)
      return BASE_HEADER if nonce.nil? || nonce.empty?

      "#{BASE_HEADER_NONCE_PREFIX}#{nonce}#{BASE_HEADER_NONCE_SUFFIX}"
    end

    def initialize(registry, consented_categories, path, nonce: nil, rendered: nil)
      @registry = registry
      @consented = normalize_categories(consented_categories)
      @path = path
      @nonce = nonce
      @rendered = rendered ? Array(rendered).to_set(&:to_sym) : EMPTY_SET
    end

    def build
      return self.class.base_header(@nonce) if @registry.empty?

      active = active_services
      return self.class.base_header(@nonce) if active.empty?

      by_type = active.group_by(&:resource_type)
      consent_directives(by_type).join('; ')
    end

    private

    # The full directive list for the given services grouped by
    # resource_type: each BASE_SOURCES entry widened with the group's
    # contacts, the nonce on script-src, then the static tail.
    def consent_directives(by_type)
      dynamic = BASE_SOURCES.map do |name, spec|
        extras = []
        extras << "'nonce-#{@nonce}'" if @nonce && name == 'script-src'
        extras << contact_sources(by_type[spec[:type]]) if spec[:type]
        join_directive(name, *spec[:sources], *extras)
      end

      dynamic + TAIL_DIRECTIVES
    end

    def normalize_categories(categories)
      categories = Array(categories)
      return categories if categories.all?(Symbol)

      categories.map(&:to_sym)
    end

    def active_services
      @registry.services_for_path(@path).select do |service|
        next false unless service.necessary? || @consented.include?(service.category)
        next true unless service.scope == :on_demand

        @rendered.include?(service.name)
      end
    end

    # The space-separated unique contact domains of the given services,
    # ready to append to a CSP directive.
    def contact_sources(services)
      return '' if services.nil? || services.empty?

      services.flat_map(&:contacts).uniq.join(' ')
    end

    def join_directive(name, *parts)
      values = parts.reject { |p| p.nil? || p.to_s.empty? }
      "#{name} #{values.join(' ')}"
    end
  end
end
