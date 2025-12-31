# frozen_string_literal: true

# Solarium API Client for Moto Service
# Handles communication with Solarium for device ownership and other queries
#
# Configuration:
#   Set SOLARIUM_BASE_URL and SOLARIUM_API_KEY environment variables

require 'httparty'

class SolariumClient
  include HTTParty

  base_uri ENV.fetch('SOLARIUM_BASE_URL', 'https://solarium.api')
  default_timeout 10

  class ApiError < StandardError
    attr_reader :status_code, :response_body

    def initialize(message, status_code: nil, response_body: nil)
      @status_code = status_code
      @response_body = response_body
      super(message)
    end
  end

  class NotFoundError < ApiError; end
  class AuthenticationError < ApiError; end
  class RateLimitError < ApiError; end
  class ServerError < ApiError; end

  class << self
    # Get device ownership information from Solarium
    # @param serial_number [String] Device serial number
    # @return [Hash] Device ownership data
    # @raise [NotFoundError] if device not found
    # @raise [ApiError] for other API errors
    def get_device_ownership(serial_number)
      path = "/api/devices/#{CGI.escape(serial_number)}/ownership"

      response = with_retry do
        get(path, headers: auth_headers)
      end

      handle_response(response)
    end

    # Validate a payment reference
    # @param reference [String] Customer reference/account number
    # @param options [Hash] Additional validation options
    # @return [Hash] Validation result
    def validate_payment(reference:, currency:, provider_key:, amount_subunit: nil, **options)
      path = '/api/payment/validate'

      body = {
        reference: reference,
        currency: currency,
        provider_key: provider_key,
        amount_subunit: amount_subunit,
        additional_fields: options[:additional_fields] || ['customer_name']
      }.compact

      response = with_retry do
        post(path, body: body.to_json, headers: auth_headers)
      end

      handle_response(response)
    end

    # Get device details
    # @param serial_number [String] Device serial number
    # @return [Hash] Device details
    def get_device(serial_number)
      path = "/api/devices/#{CGI.escape(serial_number)}"

      response = with_retry do
        get(path, headers: auth_headers)
      end

      handle_response(response)
    end

    # Check Solarium health
    # @return [Boolean] true if healthy
    def healthy?
      response = get('/health', headers: { 'Accept' => 'application/json' })
      response.code == 200
    rescue StandardError
      false
    end

    private

    def auth_headers
      {
        'X-API-Key' => api_key,
        'Content-Type' => 'application/json',
        'Accept' => 'application/json',
        'User-Agent' => user_agent
      }
    end

    def api_key
      @api_key ||= ENV.fetch('SOLARIUM_API_KEY') do
        raise AuthenticationError, 'SOLARIUM_API_KEY not configured'
      end
    end

    def user_agent
      "MotoService/1.0 (Ruby/#{RUBY_VERSION})"
    end

    def with_retry(max_attempts: 3, delay: 0.5)
      attempts = 0

      begin
        attempts += 1
        yield
      rescue Net::ReadTimeout, Net::OpenTimeout, Errno::ECONNREFUSED => e
        if attempts < max_attempts
          Rails.logger.warn { "[SolariumClient] Retry #{attempts}/#{max_attempts}: #{e.message}" }
          sleep(delay * attempts)
          retry
        end
        raise ServerError.new("Connection failed after #{max_attempts} attempts: #{e.message}")
      end
    end

    def handle_response(response)
      case response.code
      when 200, 201
        parse_json(response.body)
      when 400
        error_data = parse_json(response.body)
        raise ApiError.new(
          error_data['message'] || 'Bad request',
          status_code: 400,
          response_body: response.body
        )
      when 401, 403
        raise AuthenticationError.new(
          'Authentication failed',
          status_code: response.code
        )
      when 404
        raise NotFoundError.new(
          'Resource not found',
          status_code: 404
        )
      when 409
        error_data = parse_json(response.body)
        raise ApiError.new(
          error_data['message'] || 'Conflict',
          status_code: 409,
          response_body: response.body
        )
      when 412
        error_data = parse_json(response.body)
        raise ApiError.new(
          error_data['message'] || 'Precondition failed',
          status_code: 412,
          response_body: response.body
        )
      when 429
        raise RateLimitError.new(
          'Rate limit exceeded',
          status_code: 429
        )
      when 500..599
        raise ServerError.new(
          "Server error: #{response.code}",
          status_code: response.code,
          response_body: response.body
        )
      else
        raise ApiError.new(
          "Unexpected response: #{response.code}",
          status_code: response.code,
          response_body: response.body
        )
      end
    end

    def parse_json(body)
      return {} if body.nil? || body.empty?
      JSON.parse(body, symbolize_names: true)
    rescue JSON::ParserError => e
      Rails.logger.error { "[SolariumClient] JSON parse error: #{e.message}" }
      { raw_body: body }
    end
  end
end
