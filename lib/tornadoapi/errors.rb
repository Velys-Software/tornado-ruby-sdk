# frozen_string_literal: true

module TornadoAPI
  # Base class for every error raised by this library.
  class Error < StandardError; end

  # The HTTP request could not be completed: DNS failure, refused or reset
  # connection, TLS error. Raised after the configured retries.
  class ConnectionError < Error; end

  # The connection, the upload of the request or the wait for the response
  # exceeded the configured timeout. Raised after the configured retries.
  class RequestTimeoutError < ConnectionError; end

  # A 2xx response whose body is not the JSON document the endpoint documents.
  class InvalidResponseError < Error
    attr_reader :status, :body

    def initialize(message, status:, body:)
      @status = status
      @body = body
      super(message)
    end
  end

  # A polling helper (`wait_for_job`, `wait_for_batch`) reached its deadline
  # before the resource reached a final state. The API resource keeps running.
  # `cause` is the error of the last read, when it failed.
  class WaitTimeoutError < Error
    # @return [String] the job or batch ID that was polled
    attr_reader :resource_id
    # @return [Float] the deadline, in seconds
    attr_reader :timeout
    # @return [TornadoAPI::Job, TornadoAPI::Batch, nil] the last state read,
    #   nil when no read succeeded
    attr_reader :last

    def initialize(message, resource_id:, timeout:, last:)
      @resource_id = resource_id
      @timeout = timeout
      @last = last
      super(message)
    end
  end

  # A webhook request failed verification (missing or wrong key, malformed
  # signature header, timestamp outside the accepted window).
  class WebhookVerificationError < Error; end

  # The API answered with a 4xx or 5xx status.
  #
  # The API usually returns `{"error": "..."}` and sometimes a `message` and
  # extra fields. Some rejections have an empty or plain-text body, which is
  # kept as a String in {#body}.
  class APIError < Error
    # @return [Integer] HTTP status code
    attr_reader :status
    # @return [String, nil] the `error` field of the JSON body, verbatim. The
    #   API documents it as either a stable code (`invalid_api_key`,
    #   `rate_limit_exceeded`, ...) or a human-readable sentence.
    attr_reader :code
    # @return [String, nil] human-readable explanation: the `message` field,
    #   else the `error` field, else the plain-text body; nil for an empty body
    attr_reader :error_message
    # @return [Hash, String, nil] parsed JSON object, or the raw text body
    attr_reader :body
    # @return [Hash{String => String}] response headers, lower-case names
    attr_reader :headers
    # @return [Float, nil] seconds to wait before retrying, from the
    #   `Retry-After` header or the `retry_after` JSON field
    attr_reader :retry_after

    def initialize(status:, code: nil, error_message: nil, body: nil, headers: {}, retry_after: nil)
      @status = status
      @code = code
      @error_message = error_message
      @body = body
      @headers = headers
      @retry_after = retry_after
      super(build_message)
    end

    private

    # "HTTP 403 key_paused: This API key has been paused." when the body has
    # a code and a separate message, "HTTP 404: Job not found" otherwise.
    def build_message
      text = "HTTP #{status}"
      text += " #{code}" if code && error_message && !error_message.start_with?(code)
      error_message ? "#{text}: #{error_message}" : text
    end
  end

  # 4xx responses.
  class ClientError < APIError; end
  # 400: malformed request or rejected parameter.
  class BadRequestError < ClientError; end
  # 401: missing, unknown or revoked API key.
  class AuthenticationError < ClientError; end
  # 403: trial expired, key or budget paused, subscription suspended, quota
  # exceeded, IP not allowed. Also returned by Cloudflare ("error code: 1010").
  class PermissionDeniedError < ClientError; end
  # 404: unknown job, batch or show.
  class NotFoundError < ClientError; end
  # 409: conflict, for example a file whose ownership cannot be proven.
  class ConflictError < ClientError; end
  # 413: body larger than 1 MiB, or a playlist/channel above its cap.
  class PayloadTooLargeError < ClientError; end
  # 422: valid JSON with a missing field or a field of the wrong type.
  class UnprocessableEntityError < ClientError; end
  # 429: request rate, server capacity or an account quota reached.
  class RateLimitError < ClientError; end
  # 5xx responses.
  class ServerError < APIError; end

  STATUS_ERRORS = {
    400 => BadRequestError,
    401 => AuthenticationError,
    403 => PermissionDeniedError,
    404 => NotFoundError,
    409 => ConflictError,
    413 => PayloadTooLargeError,
    422 => UnprocessableEntityError,
    429 => RateLimitError
  }.freeze
  private_constant :STATUS_ERRORS

  # @api private
  def self.error_class_for(status)
    STATUS_ERRORS.fetch(status) do
      if status >= 500
        ServerError
      elsif status >= 400
        ClientError
      else
        APIError
      end
    end
  end
end
