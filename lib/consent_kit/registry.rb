# frozen_string_literal: true

require 'uri'

module ConsentKit
  # In-memory store of registered ConsentKit::Service objects, keyed by
  # name. Owned by Configuration and populated through
  # Configuration#service. Enumerable so callers can iterate or use
  # Enumerable helpers directly.
  class Registry
    include Enumerable

    # Resource types that contribute to CSP directives. Services of
    # these types are expected to declare a host (via +url+ or
    # +contacts+); a warning is emitted at registration time when they
    # don't, because such a service can never be allowed by CSP.
    NEEDS_ENDPOINT = %i[script style frame].freeze

    def initialize
      @services = {}
    end

    # Add a ConsentKit::Service to the registry. Raises ArgumentError
    # when +name+ or +category+ is missing. When +contacts+ is empty but
    # a +url+ is provided, the service is replaced (Service is an
    # immutable Data) by a copy with the URL's host as the single
    # contact, so the simple case "register a script by URL" needs no
    # extra wiring. A later registration with the same name replaces
    # the previous entry; a warning is emitted if the replacement
    # differs from what was registered before, since that usually
    # indicates a typo in the configuration.
    def register(service)
      raise ArgumentError, 'service name required' unless service.name
      raise ArgumentError, "category required for #{service.name}" unless service.category

      service = with_derived_contacts(service)

      warn_unreachable(service)
      warn_replacement(@services[service.name], service)

      @services[service.name] = service
    end

    # Looks up a service by name. Raises KeyError listing the known
    # services when the name is not registered.
    def fetch(name)
      @services.fetch(name) do
        raise KeyError, "Unknown service: #{name}. Registered: #{@services.keys.inspect}"
      end
    end

    # Iterates over registered services (values only, not name/service
    # pairs). Required by Enumerable.
    def each(&)
      @services.each_value(&)
    end

    def empty?
      @services.empty?
    end

    # Returns the services in the given category.
    def by_category(category)
      select { it.category == category }
    end

    # Returns services with +:global+ scope, i.e. those that should be
    # considered on every request without an explicit +on_demand+
    # render call.
    def global_services
      select { it.scope == :global }
    end

    # Returns services that are in scope for the given request path,
    # respecting each service's +scope+ rules.
    def services_for_path(path)
      select { it.matches_path?(path) }
    end

    private

    # Fills empty contacts from the url's host, returning a new Service
    # since Data values are frozen.
    def with_derived_contacts(service)
      return service unless service.contacts.empty? && service.url

      host = host_for(service.url)
      host ? service.with(contacts: [host]) : service
    end

    # Warns when a CSP-contributing service declares no endpoint at
    # all, nothing would ever be added to CSP for it.
    def warn_unreachable(service)
      return unless service.contacts.empty? && service.url.nil?
      return unless NEEDS_ENDPOINT.include?(service.resource_type)

      ConsentKit.logger&.warn(
        "[consent_kit] #{service.name} has no contacts and no url. " \
        'Nothing will be added to CSP for this service.'
      )
    end

    # Warns when a name is re-registered with different attributes,
    # that usually indicates a typo in the configuration.
    def warn_replacement(existing, service)
      return unless existing
      return if same_registration?(existing, service)

      ConsentKit.logger&.warn(
        "[consent_kit] re-registering service #{service.name} with " \
        'different attributes. The previous registration will be lost.'
      )
    end

    # Data equality would flag every re-registration of a service whose
    # +inline+ is a lambda: re-running a configure block builds a new Proc
    # each time, and Procs never compare equal. Two Procs are treated as
    # "same" here — their bodies can't be compared, and a changed inline
    # lambda alongside otherwise-identical attributes is far rarer than an
    # idempotent config reload.
    def same_registration?(a, b)
      comparable(a) == comparable(b)
    end

    def comparable(service)
      attrs = service.to_h
      attrs[:inline] = :proc if attrs[:inline].is_a?(Proc)
      attrs
    end

    def host_for(url)
      URI(url).host
    rescue URI::InvalidURIError
      nil
    end
  end
end
