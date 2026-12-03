# frozen_string_literal: true

require 'rspec'
require 'rack/test'
require 'roda'
require 'i18n'
require 'uri'
require_relative '../lib/consent_kit'
require_relative '../lib/roda/plugins/consent_kit'

module CookieHelpers
  # Returns the Set-Cookie line for the named cookie, or nil. Rack 3 returns
  # Set-Cookie as an Array; older Rack returns a newline-joined String.
  def set_cookie_for(name) # rubocop:disable Naming/AccessorMethodName -- reads the Set-Cookie header, not a writer
    raw = last_response.headers['Set-Cookie']
    cookies = raw.is_a?(Array) ? raw : raw.to_s.split("\n")
    cookies.find { |c| c.start_with?("#{name}=") }
  end

  # URL-decoded value portion of a Set-Cookie line.
  def decoded_cookie_value(name)
    line = set_cookie_for(name)
    return nil unless line

    URI.decode_www_form_component(line.split(';').first.split('=', 2).last)
  end
end

RSpec.configure do |config|
  config.include Rack::Test::Methods
  config.include CookieHelpers

  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.disable_monkey_patching!
  config.warnings = false
  config.order = :random

  config.before do
    ConsentKit.instance_variable_set(:@configuration, nil)
  end
end
