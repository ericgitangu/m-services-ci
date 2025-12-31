# frozen_string_literal: true

# Validation Audit Log Model
# Tracks all device ownership validation attempts for security auditing
#
# This model uses MongoDB via Mongoid for flexible schema and high write throughput

class ValidationAuditLog
  include Mongoid::Document
  include Mongoid::Timestamps::Created

  # Collection name
  store_in collection: 'validation_audit_logs'

  # Core fields
  field :serial_number, type: String
  field :api_client_id, type: String
  field :api_client_name, type: String
  field :validation_result, type: String  # passed, failed, bypassed
  field :failure_reason, type: String
  field :validation_source, type: String  # cache, solarium, bypass

  # Device context
  field :market, type: String
  field :device_status, type: String

  # Request context
  field :ip_address, type: String
  field :user_agent, type: String
  field :request_id, type: String
  field :request_timestamp, type: DateTime
  field :latency_ms, type: Integer

  # Additional metadata
  field :metadata, type: Hash, default: {}

  # Indexes for querying
  index({ serial_number: 1, request_timestamp: -1 })
  index({ api_client_id: 1, request_timestamp: -1 })
  index({ validation_result: 1, request_timestamp: -1 })
  index({ market: 1, request_timestamp: -1 })
  index({ request_timestamp: -1 }, { expire_after_seconds: 90.days.to_i })  # TTL index

  # Validations
  validates :serial_number, presence: true
  validates :api_client_id, presence: true
  validates :validation_result, presence: true, inclusion: { in: %w[passed failed bypassed] }

  # Scopes
  scope :passed, -> { where(validation_result: 'passed') }
  scope :failed, -> { where(validation_result: 'failed') }
  scope :for_device, ->(serial) { where(serial_number: serial) }
  scope :for_client, ->(client_id) { where(api_client_id: client_id) }
  scope :for_market, ->(market) { where(market: market) }
  scope :recent, -> { where(:request_timestamp.gte => 24.hours.ago) }
  scope :today, -> { where(:request_timestamp.gte => Time.current.beginning_of_day) }

  # Class methods for reporting
  class << self
    # Get validation statistics for a time period
    # @param from [DateTime] Start time
    # @param to [DateTime] End time
    # @return [Hash] Statistics
    def statistics(from: 24.hours.ago, to: Time.current)
      pipeline = [
        { '$match' => { 'request_timestamp' => { '$gte' => from, '$lte' => to } } },
        {
          '$group' => {
            '_id' => '$validation_result',
            'count' => { '$sum' => 1 },
            'avg_latency' => { '$avg' => '$latency_ms' }
          }
        }
      ]

      results = collection.aggregate(pipeline).to_a

      {
        total: results.sum { |r| r['count'] },
        passed: find_stat(results, 'passed'),
        failed: find_stat(results, 'failed'),
        bypassed: find_stat(results, 'bypassed'),
        from: from,
        to: to
      }
    end

    # Get top failure reasons
    # @param limit [Integer] Number of results
    # @return [Array<Hash>] Top failure reasons with counts
    def top_failure_reasons(limit: 10, from: 24.hours.ago)
      pipeline = [
        { '$match' => {
          'validation_result' => 'failed',
          'request_timestamp' => { '$gte' => from }
        } },
        {
          '$group' => {
            '_id' => '$failure_reason',
            'count' => { '$sum' => 1 }
          }
        },
        { '$sort' => { 'count' => -1 } },
        { '$limit' => limit }
      ]

      collection.aggregate(pipeline).map do |r|
        { reason: r['_id'], count: r['count'] }
      end
    end

    # Get validation attempts by market
    # @return [Array<Hash>] Market statistics
    def by_market(from: 24.hours.ago)
      pipeline = [
        { '$match' => { 'request_timestamp' => { '$gte' => from } } },
        {
          '$group' => {
            '_id' => { 'market' => '$market', 'result' => '$validation_result' },
            'count' => { '$sum' => 1 }
          }
        }
      ]

      results = collection.aggregate(pipeline).to_a

      results.group_by { |r| r['_id']['market'] }.map do |market, stats|
        {
          market: market,
          passed: stats.find { |s| s['_id']['result'] == 'passed' }&.dig('count') || 0,
          failed: stats.find { |s| s['_id']['result'] == 'failed' }&.dig('count') || 0
        }
      end
    end

    # Check if a device has suspicious validation patterns
    # @param serial_number [String] Device serial
    # @return [Hash] Suspicion indicators
    def suspicious_activity?(serial_number, window: 1.hour)
      recent = for_device(serial_number).where(:request_timestamp.gte => window.ago)

      total = recent.count
      unique_clients = recent.distinct(:api_client_id).count
      unique_ips = recent.distinct(:ip_address).count
      failure_rate = recent.failed.count.to_f / [total, 1].max

      {
        suspicious: unique_clients > 3 || unique_ips > 5 || failure_rate > 0.5,
        total_attempts: total,
        unique_clients: unique_clients,
        unique_ips: unique_ips,
        failure_rate: failure_rate.round(2)
      }
    end

    private

    def find_stat(results, key)
      stat = results.find { |r| r['_id'] == key }
      {
        count: stat&.dig('count') || 0,
        avg_latency_ms: stat&.dig('avg_latency')&.round(2)
      }
    end
  end

  # Instance methods
  def passed?
    validation_result == 'passed'
  end

  def failed?
    validation_result == 'failed'
  end

  def as_json(options = {})
    super(options.merge(
      only: %i[
        serial_number api_client_id api_client_name
        validation_result failure_reason validation_source
        market device_status ip_address latency_ms request_timestamp
      ]
    ))
  end
end
