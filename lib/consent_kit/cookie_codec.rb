# frozen_string_literal: true

require 'openssl'

module ConsentKit
  # Encodes / decodes the consent cookie.
  #
  # Format: v=<policy_version>|c=<categories_csv>|t=<epoch>|s=<base64 hmac>
  #
  # The +t=+ field carries the unix-epoch second when the consent was
  # recorded.
  #
  # The signature is HMAC-SHA256(signing_key, "v=...|c=...|t=...") and
  # is compared with OpenSSL.fixed_length_secure_compare. A bad
  # signature, a malformed payload, or a version that no longer matches
  # Configuration#policy_version causes decode to return nil, which
  # callers treat as "no consent recorded."
  module CookieCodec
    module_function

    # Builds a signed cookie value carrying the given category list,
    # policy version, and recording timestamp (defaults to Time.now).
    # Raises ArgumentError if any category name or the policy version
    # contains the cookie payload delimiter +|+ (categories also reject
    # +,+). Raises when the signing key is not configured.
    def encode(categories, version: ConsentKit.policy_version, key: ConsentKit.configuration.signing_key,
               recorded_at: Time.now)
      require_key!(key)
      version = version.to_s
      raise ArgumentError, "policy_version #{version.inspect} must not contain '|'" if version.include?('|')

      cats = Array(categories).map(&:to_s).uniq
      cats.each do |cat|
        if cat.include?('|') || cat.include?(',')
          raise ArgumentError, "category #{cat.inspect} must not contain '|' or ','"
        end
      end
      ts = recorded_at.to_i
      payload = "v=#{version}|c=#{cats.join(',')}|t=#{ts}"
      "#{payload}|s=#{sign(payload, key)}"
    end

    # Verifies a cookie value and returns the embedded category list
    # (as strings) when valid for the current policy version. Returns
    # nil for any failure mode — empty, malformed, wrong version, bad
    # signature — so callers only need to distinguish "consented" from
    # "no consent recorded." Use +decode_full+ when you also need the
    # recorded-at timestamp.
    def decode(raw, expected_version: ConsentKit.policy_version, key: ConsentKit.configuration.signing_key)
      payload = decode_full(raw, expected_version: expected_version, key: key)
      payload && payload[:categories]
    end

    # Like +decode+ but returns a Hash with +:categories+ and
    # +:recorded_at+ (UTC Time). Returns nil on any failure.
    def decode_full(raw, expected_version: ConsentKit.policy_version, key: ConsentKit.configuration.signing_key)
      return nil if raw.to_s.empty? || key.to_s.empty?

      ver, cats, ts_raw, sig = split_fields(raw)
      return nil if sig.nil?
      return nil unless ver == expected_version.to_s
      return nil unless valid_signature?(sig, sign("v=#{ver}|c=#{cats}|t=#{ts_raw}", key))

      {
        categories:  cats.split(',').map(&:strip).reject(&:empty?),
        recorded_at: Time.at(ts_raw.to_i).utc
      }
    end

    # Splits a raw cookie into [version, categories, timestamp,
    # signature], or nil when the shape is not v=|c=|t=|s=. Any missing
    # prefix nils the whole result, so callers only check one field.
    def split_fields(raw)
      parts = raw.split('|')
      return nil unless parts.length == 4

      ver    = strip_prefix(parts[0], 'v=')
      cats   = strip_prefix(parts[1], 'c=')
      ts_raw = strip_prefix(parts[2], 't=')
      sig    = strip_prefix(parts[3], 's=')
      return nil if [ver, cats, ts_raw, sig].include?(nil)

      [ver, cats, ts_raw, sig]
    end

    # Constant-time comparison. fixed_length_secure_compare raises
    # ArgumentError on length mismatch, a wrong-length signature is just
    # an invalid signature. Rescued here and not around all of
    # decode_full, so an ArgumentError from anything else still surfaces.
    def valid_signature?(given, expected)
      OpenSSL.fixed_length_secure_compare(given, expected)
    rescue ArgumentError
      false
    end

    # Returns the URL-safe unpadded Base64 of the payload's HMAC-SHA256
    # under +key+, via pack/tr so the base64 gem is not a dependency.
    # Internal helper, exposed for testability.
    def sign(payload, key)
      digest = OpenSSL::HMAC.digest('SHA256', key, payload)
      [digest].pack('m0').tr('+/', '-_').delete('=')
    end

    # Raises with a helpful message if the signing key is missing.
    def require_key!(key)
      raise ConfigurationError, 'ConsentKit signing_key is not set' if key.nil? || key.empty?
    end

    # Returns the portion of +str+ after +prefix+, or nil when +str+
    # does not start with that prefix.
    def strip_prefix(str, prefix)
      return nil unless str.start_with?(prefix)

      str[prefix.length..]
    end
  end
end
