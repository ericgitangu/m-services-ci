# Moto Device Ownership Validation - Reference Implementation

This directory contains the reference implementation for device ownership validation in the Moto token generation service.

## Overview

The device ownership validation feature ensures that API clients can only generate tokens for devices they are authorized to access. This prevents unauthorized token generation and provides audit trails for security compliance.

## Files

| File | Purpose |
|------|---------|
| `device_ownership_validator.rb` | Main validation service class |
| `solarium_client.rb` | HTTP client for Solarium API |
| `validation_audit_log.rb` | MongoDB model for audit logging |
| `tokens_controller_patch.rb` | Controller mixin for validation |
| `device_ownership_validator_spec.rb` | RSpec tests |

## Installation

### 1. Copy files to Moto service

```bash
# From the moto service root
cp /path/to/reference-implementations/moto/*.rb app/services/
cp /path/to/reference-implementations/moto/validation_audit_log.rb app/models/
cp /path/to/reference-implementations/moto/tokens_controller_patch.rb app/controllers/concerns/
```

### 2. Add configuration

Create `config/device_ownership.yml`:

```yaml
default: &default
  validation_enabled: true
  use_cache: true
  log_attempts: true
  cache_ttl_seconds: 300
  bypass_for_support: false

development:
  <<: *default
  validation_enabled: false

test:
  <<: *default
  cache_ttl_seconds: 1

staging:
  <<: *default

production:
  <<: *default
  bypass_for_support: true
```

### 3. Set environment variables

```bash
export SOLARIUM_BASE_URL=https://solarium.api
export SOLARIUM_API_KEY=your_api_key_here
```

### 4. Include in controller

```ruby
class Api::TokensController < ApplicationController
  include DeviceOwnershipValidation

  before_action :authenticate_api_client!
  before_action :validate_device_ownership, only: [:generate, :stateless_generate]

  # ... rest of controller
end
```

### 5. Add authorized_for_market? to ApiClient

```ruby
class ApiClient
  # Add to your API client model
  def authorized_for_market?(market_code)
    authorized_markets.include?(market_code)
  end
end
```

## API Changes

### Before (no validation)

```http
POST /api/tokens/stateless/generate
X-API-Key: your_key

{
  "serial_number": "SCBLNX/A/BT/240300126005",
  "days": 30
}
```

Response:
```json
{
  "token": "1234567890123456"
}
```

### After (with validation)

Response on success:
```json
{
  "token": "1234567890123456",
  "serial_number": "SCBLNX/A/BT/240300126005",
  "days": 30,
  "validated": true,
  "validation_source": "cache"
}
```

Response on validation failure (403):
```json
{
  "error": "device_ownership_validation_failed",
  "message": "API client is not authorized to generate tokens for this device",
  "details": {
    "serial_number": "SCBLNX/A/BT/240300126005",
    "reason": "device_not_in_client_market"
  }
}
```

## Validation Rules

1. **Device must exist** - Serial number must be found in Solarium
2. **Market authorization** - API client must be authorized for the device's market
3. **Device status** - Device must not be stolen, lost, or suspended

## Caching

- Validation results are cached in Redis for 5 minutes
- Cache key format: `device_ownership:{SERIAL_NUMBER}`
- Cache is bypassed when `use_cache: false` is set

## Audit Logging

All validation attempts are logged to MongoDB:

```ruby
ValidationAuditLog.statistics(from: 24.hours.ago)
# => { total: 1000, passed: { count: 950 }, failed: { count: 50 } }

ValidationAuditLog.top_failure_reasons
# => [{ reason: "device_not_in_client_market", count: 30 }]
```

## Testing

```bash
bundle exec rspec spec/services/device_ownership_validator_spec.rb
```

## Rollout

1. **Week 1**: Deploy in monitoring mode (log only, don't block)
2. **Week 2**: Enable for new API clients
3. **Week 3**: Enable for all API clients
