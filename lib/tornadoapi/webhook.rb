# frozen_string_literal: true

require "json"
require "openssl"

module TornadoAPI
  # A webhook payload.
  #
  # Two families exist. Per-job callbacks (`webhook_url`) carry `type`
  # (`job_processing`, `job_completed`, `job_failed`, `job_warning`,
  # `job_skipped`, `batch_completed`, `progress`) and the job fields at the
  # top level. Organization endpoints carry `event` (`job.completed`,
  # `job.failed`), `delivery_id`, `at` and the job fields inside `data`.
  class WebhookEvent < Model
    # Per-job callbacks
    attribute :type
    attribute :job_id
    attribute :status
    attribute :url
    attribute :message
    attribute :key
    attribute :s3_url
    attribute :folder
    attribute :title
    attribute :description
    attribute :release_date
    attribute :subtitle_key
    attribute :subtitle_url
    attribute :thumbnail_key
    attribute :thumbnail_url
    attribute :clip_files, ClipFile, list: true
    attribute :content_notice, ContentNotice
    attribute :reencoding_notice
    attribute :error
    attribute :failure_kind
    attribute :failure, Failure
    attribute :reason
    attribute :stage
    attribute :progress_percent
    attribute :batch_id
    attribute :show_url
    attribute :total_episodes
    attribute :completed_episodes
    attribute :failed_episodes
    attribute :skipped_episodes
    # Organization endpoints
    attribute :event
    attribute :delivery_id
    attribute :at
    attribute :data

    # @return [String, nil] `type` for per-job callbacks, `event` for
    #   organization endpoints
    def name
      type || event
    end

    # @return [Boolean] whether the payload comes from an organization endpoint
    def organization_event?
      !event.nil?
    end
  end

  # Helpers to receive Tornado webhooks.
  #
  # Organization endpoints created with **Simple key** verification send the
  # key in the `X-Tornado-Webhook-Key` header: check it with {.valid_key?}.
  #
  # The HMAC signature header (`X-Tornado-Signature: t=<unix-seconds>,v1=<hex>`)
  # can be parsed with {.parse_signature_header} and its timestamp checked
  # with {.verify_timestamp!}. The public documentation does not state the
  # hash function or the signed string, so this library does not compute the
  # HMAC itself.
  module Webhook
    # Header carrying the Simple key of an organization endpoint.
    KEY_HEADER = "X-Tornado-Webhook-Key"
    # Header carrying the HMAC signature of a per-job callback.
    SIGNATURE_HEADER = "X-Tornado-Signature"
    # Same headers as seen in a Rack env.
    RACK_KEY_HEADER = "HTTP_X_TORNADO_WEBHOOK_KEY"
    RACK_SIGNATURE_HEADER = "HTTP_X_TORNADO_SIGNATURE"

    # Parsed `X-Tornado-Signature` header.
    #
    # @!attribute timestamp [Integer] Unix seconds (`t=`)
    # @!attribute signatures [Array<String>] lower-case hex values (`v1=`)
    Signature = Struct.new(:timestamp, :signatures) do
      # @return [Time]
      def time
        Time.at(timestamp)
      end
    end

    module_function

    # Simple key verification: compares the received `X-Tornado-Webhook-Key`
    # with the key saved at endpoint creation, in constant time.
    #
    # @param received_key [String, nil] header value
    # @param expected_key [String] saved key
    # @return [Boolean] false when either value is missing or they differ
    def valid_key?(received_key, expected_key)
      return false unless expected_key.is_a?(String) && !expected_key.empty?
      return false unless received_key.is_a?(String) && !received_key.empty?

      OpenSSL.secure_compare(received_key, expected_key)
    end

    # Like {.valid_key?} but raises.
    #
    # @return [true]
    # @raise [WebhookVerificationError]
    def verify_key!(received_key, expected_key)
      return true if valid_key?(received_key, expected_key)

      raise WebhookVerificationError, "missing or invalid #{KEY_HEADER} header"
    end

    # Parses `t=<unix-seconds>,v1=<hex-hmac>`. Several `v1` values are kept.
    #
    # @param header [String, nil] `X-Tornado-Signature` value
    # @return [Signature]
    # @raise [WebhookVerificationError] missing or malformed header
    def parse_signature_header(header)
      raise WebhookVerificationError, "missing #{SIGNATURE_HEADER} header" if header.nil? || header.strip.empty?

      timestamp = nil
      signatures = []
      header.split(",").each do |part|
        name, value = part.strip.split("=", 2)
        next if value.nil? || value.empty?

        case name
        when "t"
          raise WebhookVerificationError, "malformed #{SIGNATURE_HEADER} timestamp" unless value.match?(/\A\d+\z/)

          timestamp = Integer(value, 10)
        when "v1"
          signatures << value.downcase if value.match?(/\A\h+\z/)
        end
      end
      raise WebhookVerificationError, "#{SIGNATURE_HEADER} header has no t= value" if timestamp.nil?
      raise WebhookVerificationError, "#{SIGNATURE_HEADER} header has no v1= value" if signatures.empty?

      Signature.new(timestamp, signatures.freeze)
    end

    # Rejects a signature timestamp outside the replay window.
    #
    # @param signature [Signature, Integer] parsed header or Unix seconds
    # @param tolerance [Numeric] accepted distance from `now`, in seconds
    # @param now [Time]
    # @return [true]
    # @raise [WebhookVerificationError]
    def verify_timestamp!(signature, tolerance: 300, now: Time.now)
      timestamp = signature.is_a?(Signature) ? signature.timestamp : signature
      raise ArgumentError, "timestamp must be an Integer" unless timestamp.is_a?(Integer)

      return true if (now.to_i - timestamp).abs <= tolerance

      raise WebhookVerificationError, "webhook timestamp is outside the #{tolerance} s tolerance"
    end

    # Parses a webhook body.
    #
    # @param payload [String, Hash] raw request body, or an already parsed Hash
    # @return [WebhookEvent]
    # @raise [WebhookVerificationError] the body is not a JSON object
    def parse_event(payload)
      data = payload.is_a?(Hash) ? payload : JSON.parse(payload.to_s)
      raise WebhookVerificationError, "webhook body is not a JSON object" unless data.is_a?(Hash)

      WebhookEvent.new(data)
    rescue JSON::ParserError
      raise WebhookVerificationError, "webhook body is not valid JSON"
    end

    # Checks the Simple key, then parses the body.
    #
    # @param payload [String] raw request body
    # @param received_key [String, nil] `X-Tornado-Webhook-Key` value
    # @param expected_key [String] saved key
    # @return [WebhookEvent]
    # @raise [WebhookVerificationError]
    def verify_and_parse(payload, received_key:, expected_key:)
      verify_key!(received_key, expected_key)
      parse_event(payload)
    end
  end
end
