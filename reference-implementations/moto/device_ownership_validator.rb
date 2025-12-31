# frozen_string_literal: true

# Device Ownership Validation Service for Moto
# Validates that API clients are authorized to generate tokens for specific devices
#
# Usage:
#   validator = DeviceOwnershipValidator.new(
#     api_client: current_api_client,
#     serial_number: params[:serial_number]
#   )
#   result = validator.validate!
#
# Raises:
#   UnauthorizedDeviceError - when validation fails
#   DeviceNotFoundError - when device doesn't exist
#   ValidationServiceError - when Solarium is unavailable

class DeviceOwnershipValidator
  CACHE_TTL = 5.minutes.freeze
  CACHE_KEY_PREFIX = 'device_ownership:'

  class UnauthorizedDeviceError < StandardError
    attr_reader :reason, :serial_number

    def initialize(message, reason: nil, serial_number: nil)
      @reason = reason
      @serial_number = serial_number
      super(message)
    end
  end

  class DeviceNotFoundError < StandardError; end
  class ValidationServiceError < StandardError; end

  def initialize(api_client:, serial_number:, options: {})
    @api_client = api_client
    @serial_number = normalize_serial(serial_number)
    @options = default_options.merge(options)
    @start_time = Time.current
  end

  # Validate device ownership and return result
  # @return [Hash] validation result with :valid, :source, :data keys
  # @raise [UnauthorizedDeviceError] if validation fails
  # @raise [DeviceNotFoundError] if device not found
  def validate!
    return bypass_result if bypass_validation?

    result = perform_validation
    log_validation_attempt(result)

    unless result[:valid]
      raise UnauthorizedDeviceError.new(
        "API client is not authorized for device #{@serial_number}",
        reason: result[:reason],
        serial_number: @serial_number
      )
    end

    result
  end

  # Check if validation would pass without raising
  # @return [Boolean]
  def valid?
    validate!
    true
  rescue UnauthorizedDeviceError, DeviceNotFoundError
    false
  end

  private

  def default_options
    {
      use_cache: true,
      log_attempts: true,
      strict_mode: Rails.env.production?
    }
  end

  def perform_validation
    cached_result = fetch_from_cache if @options[:use_cache]
    return cached_result if cached_result

    solarium_result = fetch_from_solarium
    cache_result(solarium_result) if @options[:use_cache]

    build_validation_result(solarium_result, source: 'solarium')
  end

  def fetch_from_cache
    cached = Rails.cache.read(cache_key)
    return nil unless cached

    Rails.logger.debug { "[DeviceOwnershipValidator] Cache hit for #{@serial_number}" }
    build_validation_result(cached, source: 'cache')
  end

  def fetch_from_solarium
    Rails.logger.info { "[DeviceOwnershipValidator] Fetching from Solarium: #{@serial_number}" }

    response = SolariumClient.get_device_ownership(@serial_number)

    {
      serial_number: @serial_number,
      market: response[:market] || response['market'],
      status: response[:status] || response['status'],
      customer_id: response[:customer_id] || response['customer_id'],
      device_type: response[:device_type] || response['device_type'],
      fetched_at: Time.current
    }
  rescue SolariumClient::NotFoundError
    raise DeviceNotFoundError, "Device #{@serial_number} not found in Solarium"
  rescue SolariumClient::ApiError => e
    handle_solarium_error(e)
  end

  def cache_result(data)
    Rails.cache.write(cache_key, data, expires_in: CACHE_TTL)
  end

  def build_validation_result(device_data, source:)
    valid, reason = check_authorization(device_data)

    {
      valid: valid,
      reason: reason,
      source: source,
      serial_number: @serial_number,
      market: device_data[:market],
      device_status: device_data[:status],
      customer_id: device_data[:customer_id],
      validated_at: Time.current,
      latency_ms: ((Time.current - @start_time) * 1000).round
    }
  end

  def check_authorization(device_data)
    # Check device status
    if blocked_status?(device_data[:status])
      return [false, "device_status_#{device_data[:status]}"]
    end

    # Check market authorization
    unless @api_client.authorized_for_market?(device_data[:market])
      return [false, 'device_not_in_client_market']
    end

    # Check specific device authorization (if applicable)
    if @api_client.respond_to?(:device_whitelist) && @api_client.device_whitelist.present?
      unless @api_client.device_whitelist.include?(@serial_number)
        return [false, 'device_not_in_whitelist']
      end
    end

    [true, nil]
  end

  def blocked_status?(status)
    %w[stolen lost suspended decommissioned].include?(status&.downcase)
  end

  def bypass_validation?
    return false if @options[:strict_mode]
    return true if Rails.env.development? && !validation_enabled?
    return true if @api_client.has_role?(:support) && support_bypass_enabled?
    false
  end

  def bypass_result
    Rails.logger.warn { "[DeviceOwnershipValidator] Bypassing validation for #{@serial_number}" }

    {
      valid: true,
      source: 'bypass',
      serial_number: @serial_number,
      reason: 'validation_bypassed',
      validated_at: Time.current
    }
  end

  def handle_solarium_error(error)
    Rails.logger.error { "[DeviceOwnershipValidator] Solarium error: #{error.message}" }

    if @options[:strict_mode]
      raise ValidationServiceError, "Cannot validate device: #{error.message}"
    else
      # Fail open in non-strict mode - log and allow
      Rails.logger.warn { "[DeviceOwnershipValidator] Failing open due to Solarium error" }
      {
        serial_number: @serial_number,
        market: nil,
        status: 'unknown',
        error: error.message
      }
    end
  end

  def log_validation_attempt(result)
    return unless @options[:log_attempts]

    ValidationAuditLog.create!(
      serial_number: @serial_number,
      api_client_id: @api_client.id,
      api_client_name: @api_client.name,
      validation_result: result[:valid] ? 'passed' : 'failed',
      failure_reason: result[:reason],
      validation_source: result[:source],
      market: result[:market],
      device_status: result[:device_status],
      ip_address: RequestStore[:client_ip],
      user_agent: RequestStore[:user_agent],
      request_id: RequestStore[:request_id],
      latency_ms: result[:latency_ms],
      request_timestamp: @start_time
    )
  rescue StandardError => e
    Rails.logger.error { "[DeviceOwnershipValidator] Failed to log audit: #{e.message}" }
  end

  def cache_key
    "#{CACHE_KEY_PREFIX}#{@serial_number}"
  end

  def normalize_serial(serial)
    serial.to_s.strip.upcase
  end

  def validation_enabled?
    config.fetch(:validation_enabled, true)
  end

  def support_bypass_enabled?
    config.fetch(:bypass_for_support, false)
  end

  def config
    @config ||= Rails.application.config_for(:device_ownership).with_indifferent_access
  rescue StandardError
    {}
  end
end
