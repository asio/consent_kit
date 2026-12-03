# frozen_string_literal: true

require 'logger'

module ConsentKit
  # Default audit logger writes structured JSON lines via Ruby's stdlib
  # Logger. Receives whichever logger is set on Configuration#logger
  # (defaults to +Logger.new($stdout)+, captured by systemd's journald in
  # production). Replace with a database-backed or external-storage
  # logger for compliance workloads:
  #
  #   ConsentKit.configure do |c|
  #     c.audit_logger = MyDatabaseAuditLogger.new
  #   end
  class DefaultAuditLogger
    def initialize(logger = ::Logger.new($stdout))
      @logger = logger
    end

    # Writes a single audit event as a bare JSON line, no prefix, so
    # the receiving end can parse the message as-is. Replace the logger
    # to record events elsewhere; any object responding to
    # +#info(String)+ will do.
    def record(event)
      @logger.info(event.to_json)
    end
  end

  # Builds a normalized audit event hash from a Rack request. The shape
  # is shared by both the +:updated+ and +:withdrawn+ actions emitted
  # by the Roda plugin so downstream pipelines can rely on it.
  #
  # IP and User-Agent are hashed rather than logged in the clear: see
  # ConsentKit.hash_ip for the privacy rationale.
  module AuditEvent
    module_function

    # Returns a hash describing a consent event with the given +action+
    # and +categories+, plus stable hashes of the requestor's IP and
    # User-Agent. +consent_id+ is passed through as-is, nil stays nil,
    # a minted UUID here would put an id in the trail that correlates
    # to no consent cookie (e.g. a withdrawal without a consent_id
    # cookie). Callers that want a fresh id mint it themselves, as the
    # Roda plugin's save route does.
    def build(action:, categories:, request:, user_id: nil, consent_id: nil)
      {
        action:,
        categories:      Array(categories).map(&:to_s),
        policy_version:  ConsentKit.policy_version,
        timestamp:       Time.now.utc.iso8601,
        ip_hash:         safe_ip_hash(request),
        user_agent_hash: safe_user_agent_hash(request),
        user_id:,
        consent_id:
      }
    end

    # Hashes the request IP, swallowing any error (most commonly the
    # missing-salt configuration error) so audit recording cannot
    # itself crash a request. The event still gets logged, just
    # without an IP hash.
    def safe_ip_hash(request)
      ConsentKit.hash_ip(request.ip)
    rescue StandardError
      nil
    end

    # Hashes the request User-Agent. Same error-swallowing rationale
    # as #safe_ip_hash: a missing salt nils the field but does not
    # prevent the rest of the audit event from being recorded.
    def safe_user_agent_hash(request)
      ConsentKit.hash_user_agent(request.user_agent.to_s)
    rescue StandardError
      nil
    end
  end
end
