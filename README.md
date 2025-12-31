# M-Services CI/CD Templates

Centralized GitLab CI/CD templates for all m-services (moto, mega, momoep, m2m, mese).

## Overview

This repository provides shared CI/CD templates for the Ruby on Rails m-services that integrate with Solarium/PowerHub. Templates are designed for the 8-market deployment matrix.

## Markets Supported

| Market | Code | Currency | Provider | Status |
|--------|------|----------|----------|--------|
| Uganda | UG | UGX | MTN MoMo | Production |
| Benin | BJ | XOF | MTN MoMo | Production |
| Ivory Coast | CI | XOF | MTN MoMo | Production |
| Mozambique | MZ | MZN | Vodacom M-Pesa | Production |
| Nigeria | NG | NGN | MTN MoMo | Production |
| Zambia | ZM | ZMW | MTN MoMo | Production |
| Kenya | KE | KES | Safaricom M-Pesa | Production |
| **Rwanda** | **RW** | **RWF** | **MTN MoMo** | **Launching Jan 3-5, 2026** |

## Templates

| Template | Purpose |
|----------|---------|
| `stages.yml` | Pipeline stage definitions |
| `rails-base.yml` | Ruby/Rails common setup, caching, RSpec |
| `security.yml` | Brakeman, bundler-audit, secret detection |
| `build.yml` | Kaniko Docker image builds |
| `deploy.yml` | Helm K8s deployments with canary support |
| `e2e.yml` | End-to-end and integration tests |
| `quality-metrics.yml` | Release quality scoring (0-100) |
| `market-matrix.yml` | 8-market configuration matrix |

## Usage

Include templates in your service's `.gitlab-ci.yml`:

```yaml
include:
  - project: 'infrastructure/m-services-ci'
    file:
      - 'templates/stages.yml'
      - 'templates/rails-base.yml'
      - 'templates/security.yml'
      - 'templates/build.yml'
      - 'templates/deploy.yml'
      - 'templates/quality-metrics.yml'

# Override variables as needed
variables:
  RUBY_VERSION: "3.2.2"
  QUALITY_THRESHOLD: "75"

# Define jobs using templates
rspec:
  extends: [.rails_base, .rails_test_services]
  stage: test
  script:
    - bundle exec rails db:create db:schema:load
    - bundle exec rspec --format RspecJunitFormatter --out rspec.xml

brakeman:
  extends: .brakeman

bundler_audit:
  extends: .bundler_audit

docker_build:
  extends: .kaniko_build

deploy_staging:
  extends: .deploy_staging

quality_gate:
  extends: .quality_score
```

## Quality Scoring

Formula:
```
Score = 100 - (Fatal × 15) - (Error × 3) - (Warn × 0.5) - (BugEscapes × 5) + Bonus
```

| Score | Grade |
|-------|-------|
| 90-100 | A |
| 80-89 | B |
| 70-79 | C |
| 60-69 | D |
| <60 | F |

## Service-Specific Examples

See the `examples/` directory for per-service configurations:
- `examples/moto.gitlab-ci.yml` - Token generation service
- `examples/mega.gitlab-ci.yml` - SMS gateway service
- `examples/momoep.gitlab-ci.yml` - MoMo payments service
- `examples/m2m.gitlab-ci.yml` - Device communication service
- `examples/mese.gitlab-ci.yml` - USSD session service

## Contributing

1. Create feature branch
2. Update templates
3. Test with one service first
4. Create MR for review
