# frozen_string_literal: true

module ConsentKit
  # A registered third-party service. Created indirectly via
  # Configuration#service, stored in the Registry, and queried by the
  # helpers, middleware, and CspBuilder.
  #
  # An immutable Data value: once registered, a service cannot drift.
  # The Registry derives a replacement via #with when it needs to fill
  # in contacts from the url.
  #
  # = Attributes
  #
  # name :: Symbol identifier used by ConsentKit::Helpers#render_service.
  # category :: One of the configured categories (e.g. +:analytics+).
  # url :: External resource URL. Optional if +local_asset+ is set.
  # local_asset :: Asset path resolved by the host app's asset helpers.
  # inline :: Lambda or string returning inline script content.
  # scope :: +:global+ (default), +:on_demand+, or <code>{ paths: [...] }</code>.
  #          +:global+ matches every request; +:on_demand+ matches every
  #          request but is only added to CSP on pages that actually
  #          rendered the service; the +Hash+ form restricts the service
  #          to the given path patterns ('+/admin/*+' style globbing).
  # contacts :: List of domains (wildcards allowed) used to build CSP
  #             directives. Auto-populated from +url+ when omitted.
  # resource_type :: +:script+ (default), +:style+, +:font+, +:image+,
  #                  or +:frame+. Drives both which CSP directive the
  #                  service contributes to and which tag (if any)
  #                  helpers emit.
  # purpose :: Free text describing why the service is used.
  # privacy_policy :: URL to the vendor privacy policy.
  # legal_basis :: +:consent+ (default), +:contract+, or
  #                +:legitimate_interest+. Services with +:contract+
  #                legal basis are treated as necessary and rendered
  #                regardless of cookie state.
  Service = Data.define(
    :name,
    :category,
    :url,
    :local_asset,
    :inline,
    :scope,
    :contacts,
    :resource_type,
    :purpose,
    :privacy_policy,
    :legal_basis
  ) do
    # Compiled path-pattern regexes, shared process-wide and keyed by
    # pattern string: Data instances are frozen, so the memo cannot
    # live on the instance, and equal patterns compile to equal
    # regexes anyway. A concurrent first hit at worst recompiles.
    PATH_REGEXES = {} # rubocop:disable Style/MutableConstant -- memoization cache

    # The +|| default+ (rather than plain keyword defaults) also maps
    # an explicitly passed nil to the default, matching how a host
    # config with a nil option should behave.
    def initialize(name:, category:, url: nil, local_asset: nil, inline: nil, scope: nil,
                   contacts: nil, resource_type: nil, purpose: nil, privacy_policy: nil,
                   legal_basis: nil)
      super(
        name:, category:, url:, local_asset:, inline:, purpose:, privacy_policy:,
        scope:          scope || :global,
        contacts:       contacts || [],
        resource_type:  resource_type || :script,
        legal_basis:    legal_basis || :consent
      )
    end

    # True when the service can be rendered without explicit consent:
    # either it belongs to the +:necessary+ category or its legal basis
    # is +:contract+ (e.g. payment processing in a checkout flow).
    def necessary?
      category == :necessary || legal_basis == :contract
    end

    # True when the service is in scope for the given request path. A
    # +:global+ or +:on_demand+ scope matches any path; a +Hash+ scope
    # is matched against its +:paths+ patterns.
    def matches_path?(path)
      case scope
      when :global, :on_demand
        true
      when Hash
        patterns = scope[:paths] || []
        patterns.any? { |p| path.match?(path_regex(p)) }
      else
        false
      end
    end

    private

    # A trailing +/*+ matches the prefix and any descendant path. Other
    # +*+ characters in the pattern are treated as single-segment
    # wildcards: they match any run of characters except +/+, mirroring
    # shell glob semantics. So +/users/*/edit+ matches +/users/42/edit+
    # but not +/users/42/profile/edit+.
    def path_regex(pattern)
      PATH_REGEXES[pattern] ||=
        if pattern.end_with?('/*')
          base = pattern[0..-3]
          %r{\A#{Regexp.escape(base)}(/.*)?\z}
        else
          /\A#{Regexp.escape(pattern).gsub('\*', '[^/]*')}\z/
        end
    end
  end
end
