# frozen_string_literal: true

require 'digest'
require 'securerandom'
require 'json'
require 'time'
require 'i18n'

require 'consent_kit/version'
require 'consent_kit/service'
require 'consent_kit/registry'
require 'consent_kit/configuration'
require 'consent_kit/audit_logger'
require 'consent_kit/cookie_codec'
require 'consent_kit/csp_builder'
require 'consent_kit/helpers'
require 'consent_kit/middleware'

# Top-level namespace for the consent_kit gem. Exposes a process-wide
# +Configuration+ singleton, the service +Registry+, the audit logger, and
# a few convenience accessors that helpers and middleware delegate to.
#
# Most apps interact with this module exactly once at boot:
#
#   ConsentKit.configure do |c|
#     c.policy_version = '2026-01-01'
#     c.signing_key    = ENV.fetch('CONSENT_SIGNING_KEY')
#     c.ip_hash_salt   = ENV.fetch('CONSENT_IP_HASH_SALT')
#     c.service :ga4, category: :analytics,
#               url: 'https://www.googletagmanager.com/gtag/js?id=GA-XXX'
#   end
module ConsentKit
  class << self
    # Yields the global Configuration to the given block and returns it.
    # Called with no block, simply returns the configuration.
    def configure
      yield configuration if block_given?
      configuration
    end

    # The process-wide Configuration singleton. Lazily instantiated.
    def configuration
      @configuration ||= Configuration.new
    end

    # Shortcut for ConsentKit.configuration.registry.
    def registry
      configuration.registry
    end

    # Shortcut for ConsentKit.configuration.audit_logger.
    def audit_logger
      configuration.audit_logger
    end

    # Shortcut for ConsentKit.configuration.logger.
    def logger
      configuration.logger
    end

    # Returns a stable, salted SHA-256 hash of the given IP address suitable
    # for audit records. Raises if Configuration#ip_hash_salt is not set:
    # logging un-salted (or un-hashed) IPs would defeat the privacy goal,
    # so we fail loud rather than silently weaken the audit trail.
    def hash_ip(ip)
      salted_digest(ip)
    end

    # Returns a stable, salted SHA-256 hash of the given User-Agent
    # string. Uses the same +ip_hash_salt+ as #hash_ip so that audit
    # records share a single secret. Unsalted UA hashes are reversible
    # from a list of known browsers in seconds, so we apply the same
    # salt-or-fail discipline as #hash_ip.
    def hash_user_agent(user_agent)
      salted_digest(user_agent)
    end

    # Shortcut for ConsentKit.configuration.policy_version.
    def policy_version
      configuration.policy_version
    end

    # Shortcut for ConsentKit.configuration.categories.
    def categories
      configuration.categories
    end

    private

    def salted_digest(value)
      salt = configuration.ip_hash_salt
      raise ConfigurationError, 'ConsentKit ip_hash_salt is not set' if salt.nil? || salt.empty?

      Digest::SHA256.hexdigest("#{value}#{salt}")
    end
  end

  # Base class for all consent_kit errors, so hosts can rescue the
  # gem's failures with one class.
  class Error < StandardError; end

  # Raised when a required secret (signing_key, ip_hash_salt) is not
  # configured. Failing loud beats silently weakening the cookie
  # signature or the audit trail.
  class ConfigurationError < Error; end

  # Raised when a Roda route or view calls the bare +assets+ helper directly
  # while the +:consent_kit+ plugin is loaded. The plugin replaces Roda's
  # +:assets+ helper with a stub that raises this error, so every asset URL
  # has to go through +consented_assets+ (the only path that consults
  # Configuration#gated_bundles before delegating). The original helper is
  # available as +raw_assets+ when a deliberate bypass is needed.
  class DirectAssetCall < Error; end
end
