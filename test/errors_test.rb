# frozen_string_literal: true

require_relative "test_helper"

class ErrorsTest < TornadoTest
  JOB_ID = "550e8400-e29b-41d4-a716-446655440000"
  USAGE = { "client_name" => "x", "usage_count" => 1, "storage_usage_gb" => 0.5 }.freeze

  def test_statuses_map_to_typed_errors_with_code_and_message
    cases = {
      400 => [TornadoAPI::BadRequestError, { "error" => "Invalid video URL" }],
      401 => [TornadoAPI::AuthenticationError, { "error" => "invalid_api_key", "message" => "This API key has been revoked" }],
      403 => [TornadoAPI::PermissionDeniedError, { "error" => "budget_paused", "message" => "Monthly budget reached.",
                                                   "billing_url" => "https://dash.tornadoapi.io/dashboard/billing" }],
      404 => [TornadoAPI::NotFoundError, { "error" => "Job not found" }],
      409 => [TornadoAPI::ConflictError, { "error" => "The stored object is not proven to belong to this job" }],
      413 => [TornadoAPI::PayloadTooLargeError, { "error" => "This playlist has more than 500 videos" }],
      422 => [TornadoAPI::UnprocessableEntityError, "Failed to deserialize the JSON body: missing field `url`"],
      418 => [TornadoAPI::ClientError, { "error" => "teapot" }]
    }
    cases.each do |status, (klass, body)|
      @server.enqueue(status, body)
      error = assert_raises(klass) { client(max_retries: 0).job(JOB_ID) }

      assert_equal status, error.status
      assert_kind_of TornadoAPI::APIError, error
      assert_kind_of TornadoAPI::Error, error
      if body.is_a?(Hash)
        assert_equal body["error"], error.code
        assert_equal body["message"] || body["error"], error.error_message
        assert_equal body, error.body
      else
        assert_nil error.code
        assert_equal body, error.error_message
      end
    end
  end

  def test_message_combines_status_code_and_explanation
    @server.enqueue(403, { "error" => "key_paused", "message" => "This API key has been paused." })

    error = assert_raises(TornadoAPI::PermissionDeniedError) { client.usage }

    assert_equal "HTTP 403 key_paused: This API key has been paused.", error.message
  end

  def test_metadata_details_are_part_of_the_message
    @server.enqueue(400, { "error" => "Failed to extract metadata", "details" => "Video unavailable" })

    error = assert_raises(TornadoAPI::BadRequestError) { client.metadata("https://youtu.be/x") }

    assert_equal "Failed to extract metadata", error.code
    assert_equal "HTTP 400: Failed to extract metadata (Video unavailable)", error.message
  end

  def test_empty_null_and_plain_text_bodies
    @server.enqueue(401, nil)
    @server.enqueue(404, "null", headers: { "Content-Type" => "application/json" })
    @server.enqueue(403, "error code: 1010", headers: { "Content-Type" => "text/plain" })

    unauthorized = assert_raises(TornadoAPI::AuthenticationError) { client.usage }
    not_found = assert_raises(TornadoAPI::NotFoundError) { client.job(JOB_ID) }
    cloudflare = assert_raises(TornadoAPI::PermissionDeniedError) { client.usage }

    assert_nil unauthorized.body
    assert_nil unauthorized.error_message
    assert_equal "HTTP 401", unauthorized.message
    assert_nil not_found.body
    assert_nil not_found.code
    assert_equal "error code: 1010", cloudflare.body
    assert_equal "HTTP 403: error code: 1010", cloudflare.message
  end

  def test_rate_limit_is_retried_after_retry_after_header
    @server.enqueue(429, { "error" => "rate_limit_exceeded", "retry_after" => 1 },
                    headers: { "Retry-After" => "1", "x-ratelimit-limit" => "1000", "x-ratelimit-scope" => "client" })
    @server.enqueue(200, USAGE)
    c = client

    usage = c.usage

    assert_equal 1, usage.usage_count
    assert_equal [1.0], c.sleeps
    assert_equal 2, @server.requests.size
  end

  def test_retry_after_from_json_body_when_header_is_absent
    @server.enqueue(503, { "error" => "Service is draining, try another node", "retry_after" => 2 })
    @server.enqueue(200, USAGE)
    c = client

    c.usage

    assert_equal [2.0], c.sleeps
  end

  def test_retry_after_as_http_date
    date = (Time.now + 5).httpdate
    @server.enqueue(429, { "error" => "Server is at capacity, please retry later" }, headers: { "Retry-After" => date })
    @server.enqueue(200, USAGE)
    c = client

    c.usage

    assert_equal 1, c.sleeps.size
    assert_in_delta 5.0, c.sleeps.first, 1.5
  end

  def test_rate_limit_error_after_last_retry
    4.times do
      @server.enqueue(429, { "error" => "rate_limit_exceeded", "message" => "Too many requests", "retry_after" => 1 },
                      headers: { "Retry-After" => "1", "x-ratelimit-limit" => "1000" })
    end
    c = client(max_retries: 3)

    error = assert_raises(TornadoAPI::RateLimitError) { c.usage }

    assert_equal 4, @server.requests.size
    assert_equal [1.0, 1.0, 1.0], c.sleeps
    assert_equal "rate_limit_exceeded", error.code
    assert_in_delta 1.0, error.retry_after
    assert_equal "1000", error.headers["x-ratelimit-limit"]
  end

  def test_retry_after_longer_than_max_retry_delay_is_not_waited
    @server.enqueue(429, { "error" => "Server is at capacity, please retry later", "queue_depth" => 5000 },
                    headers: { "Retry-After" => "120" })
    c = client(max_retry_delay: 60)

    error = assert_raises(TornadoAPI::RateLimitError) { c.create_job("https://youtu.be/x") }

    assert_in_delta 120.0, error.retry_after
    assert_empty c.sleeps
    assert_equal 1, @server.requests.size
  end

  def test_server_errors_are_retried_with_growing_backoff
    @server.enqueue(500, { "error" => "internal_error" })
    @server.enqueue(502, { "error" => "Bad gateway" })
    @server.enqueue(504, "upstream timeout")
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Pending" })
    c = client(initial_retry_delay: 1, max_retries: 3)

    job = c.job(JOB_ID)

    assert_predicate job, :pending?
    assert_equal 3, c.sleeps.size
    [[0.5, 1.0], [1.0, 2.0], [2.0, 4.0]].each_with_index do |(low, high), index|
      assert_operator c.sleeps[index], :>=, low
      assert_operator c.sleeps[index], :<=, high
    end
  end

  def test_backoff_is_capped_by_max_retry_delay
    3.times { @server.enqueue(503, nil) }
    @server.enqueue(200, USAGE)
    c = client(initial_retry_delay: 10, max_retry_delay: 12)

    c.usage

    assert(c.sleeps.all? { |delay| delay <= 12 })
  end

  def test_server_error_on_job_creation_is_not_retried_by_default
    @server.enqueue(503, { "error" => "billing_status_unavailable" })
    @server.enqueue(201, { "job_id" => JOB_ID })
    c = client

    error = assert_raises(TornadoAPI::ServerError) { c.create_job("https://youtu.be/x") }

    assert_equal 503, error.status
    assert_equal 1, @server.requests.size
    assert_empty c.sleeps
  end

  def test_server_error_on_job_creation_is_retried_when_enabled
    @server.enqueue(502, nil)
    @server.enqueue(201, { "job_id" => JOB_ID })
    c = client(retry_non_idempotent: true)

    assert_equal JOB_ID, c.create_job("https://youtu.be/x").job_id
    assert_equal 2, @server.requests.size
  end

  def test_rate_limit_on_job_creation_is_retried
    @server.enqueue(429, { "error" => "rate_limit_exceeded" }, headers: { "Retry-After" => "1" })
    @server.enqueue(201, { "batch_id" => "b", "total_jobs" => 1, "job_ids" => ["j"] })
    c = client

    assert_equal ["j"], c.create_bulk_jobs(["https://youtu.be/x"]).job_ids
    assert_equal [1.0], c.sleeps
  end

  def test_client_errors_are_not_retried
    @server.enqueue(400, { "error" => "Job cannot be cancelled (already finished)" })
    c = client

    assert_raises(TornadoAPI::BadRequestError) { c.cancel_job(JOB_ID) }
    assert_equal 1, @server.requests.size
    assert_empty c.sleeps
  end

  def test_connection_refused_is_retried_then_raised
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.addr[1]
    closed.close
    c = RecordingClient.new(api_key: API_KEY, base_url: "http://127.0.0.1:#{port}", max_retries: 2)

    error = assert_raises(TornadoAPI::ConnectionError) { c.create_job("https://youtu.be/x") }

    assert_equal 2, c.sleeps.size
    assert_match(/POST \/jobs failed: Errno::ECONNREFUSED/, error.message)
    assert_kind_of Errno::ECONNREFUSED, error.cause
  end

  def test_read_timeout_on_a_read_is_retried
    2.times { @server.enqueue(200, USAGE, delay: 1.0) }
    c = client(timeout: 0.2, max_retries: 1)

    error = assert_raises(TornadoAPI::RequestTimeoutError) { c.usage }

    assert_kind_of TornadoAPI::ConnectionError, error
    assert_match(/GET \/usage timed out/, error.message)
    assert_equal 2, @server.requests.size
  end

  def test_read_timeout_on_job_creation_is_not_retried
    @server.enqueue(201, { "job_id" => JOB_ID }, delay: 1.0)
    c = client(timeout: 0.2, max_retries: 3)

    assert_raises(TornadoAPI::RequestTimeoutError) { c.create_job("https://youtu.be/x") }
    assert_equal 1, @server.requests.size
    assert_empty c.sleeps
  end

  def test_connection_failure_after_the_request_was_sent_is_not_retried_on_job_creation
    @server.handle { |_request| [201, { "job_id" => JOB_ID }] }
    c = client
    c.define_singleton_method(:perform) do |*args, &block|
      super(*args, &block)
      raise Errno::EHOSTUNREACH
    end

    assert_raises(TornadoAPI::ConnectionError) { c.create_job("https://youtu.be/x") }
    assert_equal 1, @server.requests.size
  end

  def test_connection_lost_during_the_tls_handshake_is_retried_on_job_creation
    with_raw_server("") do |port, _received|
      c = RecordingClient.new(api_key: API_KEY, base_url: "https://127.0.0.1:#{port}", max_retries: 2)

      assert_raises(TornadoAPI::ConnectionError) { c.create_job("https://youtu.be/x") }
      assert_equal 2, c.sleeps.size
    end
  end

  def test_unreadable_responses_raise_connection_errors
    ["Content-Encoding: gzip\r\nContent-Length: 4\r\n\r\nabcd", "Content-Length: abc\r\n\r\n{}"].each do |rest|
      with_raw_server("HTTP/1.1 200 OK\r\n#{rest}") do |port, received|
        c = RecordingClient.new(api_key: API_KEY, base_url: "http://127.0.0.1:#{port}", max_retries: 1)

        assert_raises(TornadoAPI::ConnectionError) { c.usage }
        assert_equal 2, received.size
      end
    end
  end

  def test_truncated_response_is_a_lost_connection
    skip "net-http cannot report it before Ruby 3.1" unless Net::HTTP.method_defined?(:ignore_eof=)
    ["", '{"job_id":'].each do |part|
      with_raw_server("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n#{part}") do |port, received|
        c = RecordingClient.new(api_key: API_KEY, base_url: "http://127.0.0.1:#{port}", max_retries: 1)

        assert_raises(TornadoAPI::ConnectionError) { c.create_job("https://youtu.be/x") }
        assert_equal 1, received.size
        assert_raises(TornadoAPI::ConnectionError) { c.usage }
        assert_equal 3, received.size
      end
    end
  end

  def test_empty_success_body_raises_invalid_response
    @server.enqueue(201, nil)

    error = assert_raises(TornadoAPI::InvalidResponseError) { client.create_job("https://youtu.be/x") }

    assert_equal 201, error.status
  end

  def test_https_requests_use_the_https_proxy_and_report_its_refusal
    with_raw_server("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n") do |port, received|
      with_env("https_proxy" => "http://user:p%40ss@127.0.0.1:#{port}") do
        c = RecordingClient.new(api_key: API_KEY, base_url: "https://api.example.test", max_retries: 0)

        error = assert_raises(TornadoAPI::ConnectionError) { c.usage }

        assert_match(/407/, error.message)
        assert_match(/\ACONNECT api\.example\.test:443 /, received.first)
        assert_includes received.first, ["user:p@ss"].pack("m0")
        refute_includes error.message, "p%40ss"
      end
    end
  end

  def test_http_proxy_refusal_is_a_connection_error
    with_raw_server("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n") do |port, received|
      with_env("http_proxy" => "http://127.0.0.1:#{port}") do
        c = RecordingClient.new(api_key: API_KEY, base_url: "https://api.example.test", max_retries: 1)

        assert_raises(TornadoAPI::ConnectionError) { c.create_job("https://youtu.be/x") }
        assert_equal 2, received.size
      end
    end
  end

  def test_unusable_https_proxy_values_are_ignored
    %w[127.0.0.1:1 socks5://127.0.0.1:1].each do |value|
      with_env("https_proxy" => value) do
        c = RecordingClient.new(api_key: API_KEY, base_url: "https://127.0.0.2:1", max_retries: 0)

        error = assert_raises(TornadoAPI::ConnectionError) { c.usage }

        assert_includes error.message, "127.0.0.2"
      end
    end
  end

  def test_non_json_success_body_raises_invalid_response
    @server.enqueue(200, "<html>maintenance</html>", headers: { "Content-Type" => "text/html" })

    error = assert_raises(TornadoAPI::InvalidResponseError) { client.usage }

    assert_equal 200, error.status
    assert_equal "<html>maintenance</html>", error.body
  end

  def test_api_key_never_appears_in_inspect_errors_or_logs
    @server.enqueue(500, { "error" => "internal_error" })
    @server.enqueue(401, { "error" => "invalid_api_key" })
    log = StringIO.new
    c = client(logger: Logger.new(log), max_retries: 1)

    error = assert_raises(TornadoAPI::AuthenticationError) { c.usage }

    output = [c.inspect, c.to_s, error.message, error.inspect, error.body.inspect, error.headers.inspect,
              log.string, PP.pp(c, +"")].join("\n")
    refute_includes output, API_KEY
    assert_includes log.string, "GET /usage -> 500"
    assert_includes log.string, "retry 1/1"
    assert_includes log.string, "GET /usage -> 401"
    assert_includes c.inspect, "[REDACTED]"
  end

  def test_storage_secrets_are_masked_in_inspect
    storage = TornadoAPI::Storage.gcs(project_id: "p", bucket: "b", service_account_json: { "private_key" => "PK" })
    blob = TornadoAPI::Storage.blob(account_name: "acct", container: "c", sas_token: "sv=2024&sig=SIG")

    refute_includes storage.inspect, "PK"
    refute_includes blob.inspect, "SIG"
    assert_includes blob.inspect, "acct"
    assert_equal "{\"private_key\":\"PK\"}", storage.to_h["service_account_json"]
    assert_raises(ArgumentError) { TornadoAPI::Storage.blob(account_name: "a", container: "c") }
  end
  private

  # Sends `response` verbatim to each connection, then closes it.
  def with_raw_server(response)
    server = TCPServer.new("127.0.0.1", 0)
    received = []
    acceptor = Thread.new do
      loop do
        socket = server.accept
        received << socket.readpartial(65_536)
        socket.write(response)
        socket.close
      end
    end
    yield server.addr[1], received
  ensure
    acceptor&.kill
    server&.close
  end

  def with_env(values)
    names = %w[http_proxy https_proxy no_proxy].flat_map { |name| [name, name.upcase] }
    previous = names.to_h { |name| [name, ENV.fetch(name, nil)] }
    names.each { |name| ENV.delete(name) }
    values.each { |name, value| ENV[name] = value }
    yield
  ensure
    previous&.each { |name, value| ENV[name] = value }
  end
end
