# frozen_string_literal: true

# Patch for TokensController to add device ownership validation
# Apply this to the existing Moto tokens controller
#
# Usage:
#   class Api::TokensController < ApplicationController
#     include DeviceOwnershipValidation
#     before_action :validate_device_ownership, only: [:generate, :stateless_generate]
#   end

module DeviceOwnershipValidation
  extend ActiveSupport::Concern

  included do
    rescue_from DeviceOwnershipValidator::UnauthorizedDeviceError, with: :handle_unauthorized_device
    rescue_from DeviceOwnershipValidator::DeviceNotFoundError, with: :handle_device_not_found
    rescue_from DeviceOwnershipValidator::ValidationServiceError, with: :handle_validation_service_error
  end

  private

  # Validate device ownership before token generation
  def validate_device_ownership
    return if skip_validation?

    serial = extract_serial_number
    return render_missing_serial if serial.blank?

    validator = DeviceOwnershipValidator.new(
      api_client: current_api_client,
      serial_number: serial,
      options: validation_options
    )

    @ownership_validation = validator.validate!

    Rails.logger.info do
      "[TokensController] Ownership validated for #{serial}: #{@ownership_validation[:source]}"
    end
  rescue StandardError => e
    Rails.logger.error { "[TokensController] Validation error: #{e.class} - #{e.message}" }
    raise
  end

  def extract_serial_number
    params[:serial_number] ||
      params[:device_serial] ||
      params.dig(:token, :serial_number)
  end

  def skip_validation?
    # Skip validation based on configuration
    !validation_config[:validation_enabled] ||
      current_api_client&.skip_device_validation?
  end

  def validation_options
    {
      use_cache: validation_config[:use_cache] != false,
      log_attempts: validation_config[:log_attempts] != false,
      strict_mode: Rails.env.production?
    }
  end

  def validation_config
    @validation_config ||= begin
      Rails.application.config_for(:device_ownership).with_indifferent_access
    rescue StandardError
      { validation_enabled: true, use_cache: true, log_attempts: true }
    end
  end

  # Error handlers

  def handle_unauthorized_device(error)
    Rails.logger.warn do
      "[TokensController] Unauthorized device access: #{error.serial_number} - #{error.reason}"
    end

    render json: {
      error: 'device_ownership_validation_failed',
      message: 'API client is not authorized to generate tokens for this device',
      details: {
        serial_number: error.serial_number,
        reason: error.reason
      }
    }, status: :forbidden
  end

  def handle_device_not_found(error)
    Rails.logger.info { "[TokensController] Device not found: #{error.message}" }

    render json: {
      error: 'device_not_found',
      message: 'Device with the specified serial number was not found'
    }, status: :not_found
  end

  def handle_validation_service_error(error)
    Rails.logger.error { "[TokensController] Validation service error: #{error.message}" }

    render json: {
      error: 'validation_service_unavailable',
      message: 'Unable to validate device ownership. Please try again later.'
    }, status: :service_unavailable
  end

  def render_missing_serial
    render json: {
      error: 'missing_serial_number',
      message: 'Serial number is required'
    }, status: :bad_request
  end
end

# Example updated controller structure:
#
# class Api::TokensController < ApplicationController
#   include DeviceOwnershipValidation
#
#   before_action :authenticate_api_client!
#   before_action :validate_device_ownership, only: [:generate, :stateless_generate]
#
#   # POST /api/tokens/stateless/generate
#   def stateless_generate
#     serial = params[:serial_number]
#     days = params[:days].to_i
#     hours = params[:hours].to_i
#
#     token = TokenGenerator.stateless_generate(
#       serial_number: serial,
#       days: days,
#       hours: hours
#     )
#
#     render json: {
#       token: token.code,
#       serial_number: serial,
#       days: days,
#       hours: hours,
#       expires_at: token.expires_at,
#       validated: @ownership_validation&.dig(:valid),
#       validation_source: @ownership_validation&.dig(:source)
#     }
#   end
#
#   # POST /api/tokens/generate
#   def generate
#     # Stateful token generation logic
#   end
# end
