# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DeviceOwnershipValidator do
  let(:api_client) do
    double('ApiClient',
      id: 'client_123',
      name: 'Test Client',
      authorized_markets: %w[KE UG],
      has_role?: false,
      skip_device_validation?: false
    )
  end

  let(:serial_number) { 'SCBLNX/A/BT/240300126005' }
  let(:validator) { described_class.new(api_client: api_client, serial_number: serial_number) }

  before do
    allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('test'))
    allow(Rails.cache).to receive(:read).and_return(nil)
    allow(Rails.cache).to receive(:write)
    allow(ValidationAuditLog).to receive(:create!)
    allow(RequestStore).to receive(:[]).and_return(nil)
  end

  describe '#validate!' do
    context 'when device exists and is in authorized market' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'active',
          customer_id: 'cust_123'
        })
      end

      it 'returns a valid result' do
        result = validator.validate!

        expect(result[:valid]).to be true
        expect(result[:market]).to eq 'KE'
        expect(result[:source]).to eq 'solarium'
      end

      it 'caches the result' do
        expect(Rails.cache).to receive(:write)
          .with("device_ownership:#{serial_number.upcase}", anything, expires_in: 5.minutes)

        validator.validate!
      end

      it 'logs the validation attempt' do
        expect(ValidationAuditLog).to receive(:create!).with(hash_including(
          serial_number: serial_number.upcase,
          api_client_id: 'client_123',
          validation_result: 'passed'
        ))

        validator.validate!
      end
    end

    context 'when device is in unauthorized market' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'NG',  # Not in client's authorized markets
          status: 'active',
          customer_id: 'cust_123'
        })
      end

      it 'raises UnauthorizedDeviceError' do
        expect { validator.validate! }.to raise_error(
          DeviceOwnershipValidator::UnauthorizedDeviceError,
          /not authorized/
        ) do |error|
          expect(error.reason).to eq 'device_not_in_client_market'
          expect(error.serial_number).to eq serial_number.upcase
        end
      end

      it 'logs the failed validation' do
        expect(ValidationAuditLog).to receive(:create!).with(hash_including(
          validation_result: 'failed',
          failure_reason: 'device_not_in_client_market'
        ))

        expect { validator.validate! }.to raise_error(DeviceOwnershipValidator::UnauthorizedDeviceError)
      end
    end

    context 'when device is marked as stolen' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'stolen',
          customer_id: 'cust_123'
        })
      end

      it 'raises UnauthorizedDeviceError with stolen reason' do
        expect { validator.validate! }.to raise_error(
          DeviceOwnershipValidator::UnauthorizedDeviceError
        ) do |error|
          expect(error.reason).to eq 'device_status_stolen'
        end
      end
    end

    context 'when device is marked as lost' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'lost'
        })
      end

      it 'raises UnauthorizedDeviceError with lost reason' do
        expect { validator.validate! }.to raise_error(
          DeviceOwnershipValidator::UnauthorizedDeviceError
        ) do |error|
          expect(error.reason).to eq 'device_status_lost'
        end
      end
    end

    context 'when device is suspended' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'suspended'
        })
      end

      it 'raises UnauthorizedDeviceError with suspended reason' do
        expect { validator.validate! }.to raise_error(
          DeviceOwnershipValidator::UnauthorizedDeviceError
        ) do |error|
          expect(error.reason).to eq 'device_status_suspended'
        end
      end
    end

    context 'when device is not found in Solarium' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership)
          .and_raise(SolariumClient::NotFoundError.new('Not found'))
      end

      it 'raises DeviceNotFoundError' do
        expect { validator.validate! }.to raise_error(
          DeviceOwnershipValidator::DeviceNotFoundError,
          /not found/
        )
      end
    end

    context 'when Solarium is unavailable' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership)
          .and_raise(SolariumClient::ServerError.new('Connection failed'))
      end

      context 'in strict mode' do
        let(:validator) do
          described_class.new(
            api_client: api_client,
            serial_number: serial_number,
            options: { strict_mode: true }
          )
        end

        it 'raises ValidationServiceError' do
          expect { validator.validate! }.to raise_error(
            DeviceOwnershipValidator::ValidationServiceError
          )
        end
      end

      context 'in non-strict mode' do
        let(:validator) do
          described_class.new(
            api_client: api_client,
            serial_number: serial_number,
            options: { strict_mode: false }
          )
        end

        it 'fails open and returns valid result' do
          result = validator.validate!
          expect(result[:valid]).to be true
        end
      end
    end

    context 'when result is cached' do
      before do
        allow(Rails.cache).to receive(:read).and_return({
          market: 'KE',
          status: 'active',
          customer_id: 'cust_123',
          fetched_at: 1.minute.ago
        })
      end

      it 'returns cached result without calling Solarium' do
        expect(SolariumClient).not_to receive(:get_device_ownership)

        result = validator.validate!

        expect(result[:valid]).to be true
        expect(result[:source]).to eq 'cache'
      end
    end

    context 'when caching is disabled' do
      let(:validator) do
        described_class.new(
          api_client: api_client,
          serial_number: serial_number,
          options: { use_cache: false }
        )
      end

      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'active'
        })
      end

      it 'always calls Solarium' do
        expect(Rails.cache).not_to receive(:read)
        expect(SolariumClient).to receive(:get_device_ownership)

        validator.validate!
      end

      it 'does not cache the result' do
        expect(Rails.cache).not_to receive(:write)

        validator.validate!
      end
    end
  end

  describe '#valid?' do
    context 'when validation passes' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'KE',
          status: 'active'
        })
      end

      it 'returns true' do
        expect(validator.valid?).to be true
      end
    end

    context 'when validation fails' do
      before do
        allow(SolariumClient).to receive(:get_device_ownership).and_return({
          market: 'NG',
          status: 'active'
        })
      end

      it 'returns false' do
        expect(validator.valid?).to be false
      end
    end
  end

  describe 'serial number normalization' do
    let(:serial_number) { '  scblnx/a/bt/240300126005  ' }

    before do
      allow(SolariumClient).to receive(:get_device_ownership).and_return({
        market: 'KE',
        status: 'active'
      })
    end

    it 'normalizes the serial number to uppercase and trimmed' do
      expect(Rails.cache).to receive(:write)
        .with('device_ownership:SCBLNX/A/BT/240300126005', anything, anything)

      validator.validate!
    end
  end

  describe 'latency tracking' do
    before do
      allow(SolariumClient).to receive(:get_device_ownership) do
        sleep(0.1)  # Simulate network delay
        { market: 'KE', status: 'active' }
      end
    end

    it 'includes latency in the result' do
      result = validator.validate!

      expect(result[:latency_ms]).to be >= 100
    end
  end
end
