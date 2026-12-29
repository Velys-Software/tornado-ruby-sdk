# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "time"
require "timeout"
require "uri"
require "zlib"

module TornadoAPI
  # Client for the Tornado API.
  #
  # Each call opens its own HTTP connection, so one client can be shared
  # between threads.
  #
  # @example
  #   client = TornadoAPI::Client.new(api_key: ENV.fetch("TORNADO_API_KEY"))
  #   created = client.create_job("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
  #   job = client.wait_for_job(created.job_id, timeout: 600)
  #   puts job.s3_url if job.completed?
  class Client
    DEFAULT_BASE_URL = "https://api.tornadoapi.io"
    USER_AGENT = "tornado-sdk-ruby/#{VERSION}"

    # Options of `POST /jobs`, with the JSON type the API documents.
    JOB_OPTIONS = {
      format: :string,
      video_codec: :string,
      audio_codec: :string,
      audio_bitrate: :string,
      video_quality: :integer,
      filename: :string,
      folder: :string,
      webhook_url: :string,
      audio_only: :boolean,
      download_subtitles: :boolean,
      download_thumbnail: :boolean,
      quality_preset: :string,
      max_resolution: :string,
      clip_start: :string,
      clip_end: :string,
      clips: :clips,
      live_recording: :boolean,
      live_from_start: :boolean,
      max_duration: :integer,
      wait_for_video: :boolean,
      enable_progress_webhook: :boolean,
      storage: :storage,
      storage_provider: :string,
      paused: :boolean,
      cookies: :string
    }.freeze

    # Shared options of `POST /jobs/bulk`.
    BULK_OPTIONS = {
      folder: :string,
      format: :string,
      video_codec: :string,
      audio_codec: :string,
      audio_bitrate: :string,
      video_quality: :integer,
      audio_only: :boolean,
      download_subtitles: :boolean,
      download_thumbnail: :boolean,
      quality_preset: :string,
      max_resolution: :string,
      clip_start: :string,
      clip_end: :string,
      live_recording: :boolean,
      live_from_start: :boolean,
      max_duration: :integer,
      wait_for_video: :boolean,
      webhook_url: :string
    }.freeze

    # Failures of the exchange itself. Net::ProtocolError is a proxy refusing
    # the tunnel; the last three are unreadable responses.
    NETWORK_ERRORS = [
      SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError,
      Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error
    ].freeze
    private_constant :NETWORK_ERRORS

    # Seconds left to a read started just before the end of a wait.
    SHORTEST_LAST_READ = 0.5
    private_constant :SHORTEST_LAST_READ

    REQUEST_CLASSES = {
      get: Net::HTTP::Get,
      post: Net::HTTP::Post,
      patch: Net::HTTP::Patch,
      delete: Net::HTTP::Delete
    }.freeze
    private_constant :REQUEST_CLASSES

    LOST_CREATION = ". The API confirmed the request: the job or batch was created but its ID was lost. " \
                    "Look for it with `jobs` before sending the request again"
    private_constant :LOST_CREATION

    attr_reader :base_url, :timeout, :open_timeout, :max_retries,
                :initial_retry_delay, :max_retry_delay

    # @param api_key [String] API key, sent in the `x-api-key` header.
    #   Defaults to the `TORNADO_API_KEY` environment variable.
    # @param base_url [String]
    # @param timeout [Numeric] seconds allowed to send the request and to
    #   wait for each read of the response
    # @param open_timeout [Numeric] seconds allowed to open the connection
    # @param max_retries [Integer] retries after the first attempt, on 429,
    #   5xx and network failures (see README, "Retries")
    # @param initial_retry_delay [Numeric] first backoff delay, doubled at
    #   each retry, with jitter
    # @param max_retry_delay [Numeric] longest wait between two attempts. A
    #   `Retry-After` above this value is not waited for: the error is raised.
    # @param retry_non_idempotent [Boolean] also retry the calls that create
    #   jobs (`create_job`, `create_bulk_jobs`, `retry_job`) after a 5xx or a
    #   connection lost mid-request. Off by default: such a failure can follow
    #   a job creation, and the API documents no idempotency key. A creation
    #   confirmed by a 2xx status is never sent again.
    # @param logger [Logger, nil] receives one line per request and retry, and
    #   the warnings (written to stderr without a logger). Headers and bodies
    #   are never logged.
    def initialize(api_key: nil, base_url: DEFAULT_BASE_URL, timeout: 30, open_timeout: 10,
                   max_retries: 3, initial_retry_delay: 0.5, max_retry_delay: 60,
                   retry_non_idempotent: false, logger: nil)
      api_key ||= ENV.fetch("TORNADO_API_KEY", nil)
      if !api_key.is_a?(String) || api_key.strip.empty?
        raise ArgumentError, "api_key is required (pass api_key: or set TORNADO_API_KEY)"
      end
      raise ArgumentError, "api_key contains invalid characters" if api_key.match?(/[ \x00-\x1f\x7f]/)

      @api_key = api_key
      @base_url = validate_base_url(base_url)
      @timeout = positive_number(timeout, "timeout")
      @open_timeout = positive_number(open_timeout, "open_timeout")
      @max_retries = non_negative_integer(max_retries, "max_retries")
      @initial_retry_delay = positive_number(initial_retry_delay, "initial_retry_delay")
      @max_retry_delay = positive_number(max_retry_delay, "max_retry_delay")
      @retry_non_idempotent = retry_non_idempotent ? true : false
      @logger = logger
      @ignored_proxies = []
    end

    # The API key is never shown.
    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect} api_key=[REDACTED] " \
        "timeout=#{@timeout} max_retries=#{@max_retries}>"
    end
    alias to_s inspect

    # ------------------------------------------------------------------
    # Jobs
    # ------------------------------------------------------------------

    # Creates a download job (`POST /jobs`).
    #
    # A YouTube playlist (`list=PL...`, `UU...`, `OL...`), a YouTube channel or a
    # Spotify show URL creates a batch of jobs instead of one job: check
    # {JobCreation#batch?}.
    #
    # Listing a large playlist, channel or show can take minutes: give those
    # calls a longer `timeout`. After a timeout or a 5xx the batch can still be
    # created: look for it with {#jobs} before sending the URL again.
    #
    # @param url [String] video, playlist, channel or show URL
    # @param timeout [Numeric, nil] replaces the client `timeout` for this call
    # @param options [Hash] documented options: `format`, `video_codec`,
    #   `audio_codec`, `audio_bitrate`, `video_quality`, `filename`, `folder`,
    #   `webhook_url`, `audio_only`, `download_subtitles`,
    #   `download_thumbnail`, `quality_preset`, `max_resolution`,
    #   `clip_start`, `clip_end`, `clips` (Array of
    #   `{clip_start:, clip_end:}`), `live_recording`, `live_from_start`,
    #   `max_duration`, `wait_for_video`, `enable_progress_webhook`, `storage`
    #   ({Storage} or Hash), `storage_provider`, `paused`, `cookies`.
    #   Options left nil are not sent.
    # @return [JobCreation]
    def create_job(url, timeout: nil, **options)
      timeout = timeout.nil? ? @timeout : positive_number(timeout, "timeout")
      body = { "url" => require_string(url, "url") }.merge(encode_options(options, JOB_OPTIONS))
      JobCreation.new(request(:post, "/jobs", body: body, replay_safe: false, timeout: timeout))
    end

    # Reads a job (`GET /jobs/{id}`).
    #
    # @param id [String] job ID
    # @return [Job]
    def job(id)
      Job.new(request(:get, "/jobs/#{path_segment(id)}"))
    end

    # Lists jobs, newest first (`GET /jobs`).
    #
    # @param limit [Integer, nil] page size; the API caps it at 100
    # @param offset [Integer, nil]
    # @param status [String, Symbol, nil] `pending`, `processing`,
    #   `completed`, `failed`, `warning`, `skipped`, `cancelled` or
    #   `cancelled_by_admin` (case-insensitive)
    # @return [JobPage]
    def jobs(limit: nil, offset: nil, status: nil)
      query = {}
      query["limit"] = integer_value(limit, "limit") unless limit.nil?
      query["offset"] = integer_value(offset, "offset") unless offset.nil?
      query["status"] = status.to_s unless status.nil?
      JobPage.new(request(:get, "/jobs", query: query))
    end

    # Iterates over every job by following `offset`, one page per request.
    # Jobs created while iterating shift the pages: a job read twice is yielded
    # once. With `status`, every page is read before the first job is yielded,
    # so the block can cancel or retry the jobs it receives.
    #
    # @param status [String, Symbol, nil] same filter as {#jobs}
    # @param page_size [Integer]
    # @yieldparam job [Job]
    # @return [Enumerator<Job>] when no block is given
    def each_job(status: nil, page_size: 100, &block)
      return enum_for(:each_job, status: status, page_size: page_size) unless block

      page_size = integer_value(page_size, "page_size")
      raise ArgumentError, "page_size must be positive" unless page_size.positive?

      listing = enum_for(:each_listed_job, status, page_size)
      # A job leaving the filter would shift the pages not read yet.
      listing = listing.to_a if status
      listing.each(&block)
      nil
    end

    # Cancels a queued or in-flight job (`DELETE /jobs/{id}`). When the answer
    # of a first attempt was lost and the next one is refused, the job is read:
    # a job already `Cancelled` is a success.
    #
    # @return [Cancellation] `status` is `cancelled` or `cancelling`
    def cancel_job(id)
      answer = request(:delete, "/jobs/#{path_segment(id)}") do |refusal, _first_failure|
        raise refusal unless cancelled_job?(id)

        { "message" => "Job already cancelled by an earlier attempt", "job_id" => id, "status" => "cancelled" }
      end
      Cancellation.new(answer)
    end

    # Creates a new job from a `Failed`, `Warning` or `Cancelled` job
    # (`POST /jobs/{id}/retry`).
    #
    # @return [RetriedJob] `job_id` is the new job
    def retry_job(id)
      RetriedJob.new(request(:post, "/jobs/#{path_segment(id)}/retry", replay_safe: false))
    end

    # Deletes the delivered file, or every clip file, of a job
    # (`DELETE /jobs/{id}/file`). For a job delivered with inline storage,
    # pass the same storage again.
    #
    # @param storage [Storage, Hash, nil]
    # @return [FileDeletion]
    def delete_job_file(id, storage: nil)
      body = storage.nil? ? nil : { "storage" => encode_storage(storage) }
      answer = request(:delete, "/jobs/#{path_segment(id)}/file", body: body) do |refusal, first_failure|
        # "No file to delete" can be the work of the attempt that failed.
        raise first_failure, cause: refusal
      end
      FileDeletion.new(answer)
    end

    # Polls a job until it reaches a final status (`Completed`, `Failed`,
    # `Warning`, `Skipped`, `Cancelled`, `CancelledByAdmin`) and returns it.
    # A failed job is returned, not raised: check its status.
    #
    # @param id [String] job ID
    # @param timeout [Numeric] seconds before {WaitTimeoutError}
    # @param interval [Numeric] seconds between two reads
    # @yieldparam job [Job] each state read, for progress display
    # @return [Job]
    # @raise [WaitTimeoutError] the job is still running at the deadline
    def wait_for_job(id, timeout: 600, interval: 3, &block)
      poll_until(id, timeout, interval, "Job", block) do |deadline|
        Job.new(request(:get, "/jobs/#{path_segment(id)}", deadline: deadline))
      end
    end

    # ------------------------------------------------------------------
    # Bulk and batches
    # ------------------------------------------------------------------

    # Creates up to 100 jobs in one request (`POST /jobs/bulk`).
    #
    # @param items [Array<String, Hash>] URLs, or `{url:, filename:}` hashes
    # @param options [Hash] shared options: `folder`, `format`,
    #   `video_codec`, `audio_codec`, `audio_bitrate`, `video_quality`,
    #   `audio_only`, `download_subtitles`, `download_thumbnail`,
    #   `quality_preset`, `max_resolution`, `clip_start`, `clip_end`,
    #   `live_recording`, `live_from_start`, `max_duration`,
    #   `wait_for_video`, `webhook_url`
    # @return [BulkCreation]
    def create_bulk_jobs(items, **options)
      raise ArgumentError, "items must be an Array" unless items.is_a?(Array)

      body = { "jobs" => items.map { |item| encode_bulk_item(item) } }
      body.merge!(encode_options(options, BULK_OPTIONS))
      BulkCreation.new(request(:post, "/jobs/bulk", body: body, replay_safe: false))
    end

    # Reads a playlist, channel or Spotify show batch (`GET /batch/{id}`).
    #
    # @return [Batch]
    def batch(id)
      Batch.new(request(:get, "/batch/#{path_segment(id)}"))
    end

    # Renames jobs of a paused batch (`PATCH /batch/{id}/jobs`).
    #
    # @param renames [Hash{String => String}, Array<Hash>] job ID to new
    #   filename, or `[{job_id:, filename:}]`
    # @return [BatchRename] `errors` lists the renames that failed
    def rename_batch_jobs(id, renames)
      body = { "renames" => encode_renames(renames) }
      BatchRename.new(request(:patch, "/batch/#{path_segment(id)}/jobs", body: body))
    end

    # Starts a paused batch (`POST /batch/{id}/start`).
    #
    # @return [BatchStart]
    def start_batch(id)
      BatchStart.new(request(:post, "/batch/#{path_segment(id)}/start"))
    end

    # Polls a batch until it is `completed` or `finished`, or until every
    # episode is done, and returns it.
    #
    # @param timeout [Numeric] seconds before {WaitTimeoutError}
    # @param interval [Numeric] seconds between two reads
    # @yieldparam batch [Batch] each state read
    # @return [Batch]
    # @raise [WaitTimeoutError]
    def wait_for_batch(id, timeout: 3600, interval: 10, &block)
      poll_until(id, timeout, interval, "Batch", block) do |deadline|
        Batch.new(request(:get, "/batch/#{path_segment(id)}", deadline: deadline))
      end
    end

    # ------------------------------------------------------------------
    # Metadata and usage
    # ------------------------------------------------------------------

    # Extracts the metadata of a video without downloading it
    # (`POST /metadata`).
    #
    # @return [Metadata]
    def metadata(url)
      Metadata.new(request(:post, "/metadata", body: { "url" => require_string(url, "url") }))
    end

    # Classifies a YouTube URL as a Short, a video or a live (`POST /is-short`).
    #
    # @return [ShortCheck]
    def is_short(url)
      ShortCheck.new(request(:post, "/is-short", body: { "url" => require_string(url, "url") }))
    end

    # Tells whether a Spotify show has at least one video episode
    # (`GET /spotify/show/{id}/hasVideo`).
    #
    # @param show_id [String] base62 show ID from the show URL
    # @return [SpotifyShowVideo]
    def spotify_show_has_video(show_id)
      SpotifyShowVideo.new(request(:get, "/spotify/show/#{path_segment(show_id)}/hasVideo"))
    end

    # Reads the usage counters of the API key (`GET /usage`).
    #
    # @return [Usage]
    def usage
      Usage.new(request(:get, "/usage"))
    end

    private

    def each_listed_job(status, page_size)
      offset = 0
      seen = {}
      loop do
        page = jobs(limit: page_size, offset: offset, status: status)
        items = page.jobs || []
        items.each do |item|
          next if item.id && seen.key?(item.id)

          seen[item.id] = true
          yield item
        end
        offset += items.size
        # `total` is 0 when the API could not count the jobs.
        break if items.empty? || (page.total.to_i.positive? && offset >= page.total)
      end
    end

    def cancelled_job?(id)
      job(id).cancelled?
    rescue Error
      false
    end

    # ------------------------------------------------------------------
    # Transport
    # ------------------------------------------------------------------

    # @param replay_safe [Boolean] false for the calls that create jobs, where
    #   sending the request twice is harmful; governs retries after 5xx and
    #   mid-request failures.
    # @param deadline [Float, nil] {#monotonic_now} after which nothing is
    #   retried; also limits each attempt
    # @yieldparam refusal [BadRequestError] 400 received although an earlier
    #   attempt may have reached the API and done the work
    # @yieldparam first_failure [Error] failure of that earlier attempt
    # @yieldreturn [Hash] the answer to use instead of raising the 400
    def request(method, path, query: nil, body: nil, replay_safe: true, timeout: @timeout, deadline: nil)
      uri = build_uri(path, query)
      label = "#{method.to_s.upcase} #{uri.path}"
      retry_unsafe = replay_safe || @retry_non_idempotent
      attempt = 0
      first_failure = nil

      loop do
        started = monotonic_now
        sent = created = false
        begin
          # `timeout` bounds each read: only Timeout bounds the whole attempt.
          response = Timeout.timeout(attempt_limit(deadline)) do
            perform(method, uri, body, timeout) do |head|
              sent = true
              created = !replay_safe && head.is_a?(Net::HTTPSuccess)
            end
          end
        rescue *NETWORK_ERRORS => e
          failure = network_error(e, label, created)
          raise failure if created || attempt >= @max_retries || (sent && !retry_unsafe)

          first_failure ||= failure if sent
          attempt = wait_before_retry(label, attempt, e.class.name, deadline: deadline) || raise(failure)
          next
        end

        status = response.code.to_i
        log(:info) { "#{label} -> #{status} (#{((monotonic_now - started) * 1000).round} ms)" }
        return parse_success(response, status, created) if status.between?(200, 299)

        error = build_api_error(response, status)
        return yield(error, first_failure) if status == 400 && first_failure && block_given?

        delay = retry_delay_for(error, attempt, retry_unsafe)
        raise error if delay.nil?

        first_failure ||= error if status >= 500
        attempt = wait_before_retry(label, attempt, "HTTP #{status}", delay, deadline: deadline) || raise(error)
      end
    end

    # Yields once connected, just before the request is sent, then yields the
    # Net::HTTPResponse once its status and headers are read, before its body.
    def perform(method, uri, body, timeout)
      http = Net::HTTP.new(uri.hostname, uri.port, *proxy_settings(uri))
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = @open_timeout
      http.read_timeout = timeout
      http.write_timeout = timeout
      # Retries are handled here, with backoff and per-endpoint rules.
      http.max_retries = 0
      # A cut response would otherwise pass for a complete one (Ruby 3.1+).
      http.ignore_eof = false if http.respond_to?(:ignore_eof=)
      http.start do |connection|
        yield
        connection.request(build_request(method, uri, body)) { |head| yield head }
      end
    end

    # Proxy arguments of Net::HTTP.new, which on its own reads only
    # `http_proxy`, fails on a value without scheme and turns the `+` of a
    # password into a space.
    def proxy_settings(uri)
      env = ENV.to_h
      %w[http_proxy HTTP_PROXY CGI_HTTP_PROXY https_proxy HTTPS_PROXY].each do |name|
        value = env[name].to_s
        env[name] = "http://#{value}" unless value.empty? || value.b.match?(%r{\A\w[\w+.-]*://})
      end
      [uri.scheme, "http"].uniq.each do |scheme|
        proxy = find_http_proxy(uri, scheme, env)
        next unless proxy

        credentials = [proxy.user, proxy.password].map do |part|
          part && URI.decode_www_form_component(part.gsub("+", "%2B"))
        end
        return [proxy.hostname, proxy.port, *credentials]
      end
      # An explicit nil keeps Net::HTTP from reading the environment itself.
      [nil]
    end

    def find_http_proxy(uri, scheme, env)
      target = uri.dup
      target.scheme = scheme
      proxy = target.find_proxy(env)
      return proxy if proxy.nil? || (proxy.scheme == "http" && !proxy.hostname.to_s.empty?)

      warn_ignored_proxy(scheme)
    rescue URI::InvalidURIError
      warn_ignored_proxy(scheme)
    end

    # Once per client. The value is not shown: it can hold a password.
    def warn_ignored_proxy(scheme)
      return if @ignored_proxies.include?(scheme)

      @ignored_proxies << scheme
      message = "#{scheme}_proxy is ignored: the value must be http://host:port or host:port"
      @logger ? log(:warn) { message } : warn("[tornadoapi] #{message}")
      nil
    end

    def build_request(method, uri, body)
      request = REQUEST_CLASSES.fetch(method).new(uri.request_uri)
      request["x-api-key"] = @api_key
      request["User-Agent"] = USER_AGENT
      request["Accept"] = "application/json"
      if body.nil?
        request.extend(NoDefaultContentType)
      else
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(body)
      end
      request
    end

    # Older net-http versions (seen on Ruby 3.0) label a POST sent without
    # body as `application/x-www-form-urlencoded`. The API documents these
    # calls (retry, batch start) with no body and no Content-Type.
    module NoDefaultContentType
      private

      def supply_default_content_type; end
    end
    private_constant :NoDefaultContentType

    def build_uri(path, query)
      url = "#{@base_url}#{path}"
      query = query&.reject { |_, value| value.nil? }
      url = "#{url}?#{URI.encode_www_form(query)}" if query && !query.empty?
      URI.parse(url)
    end

    def parse_success(response, status, created)
      text = response_text(response)
      return {} if status == 204

      parsed = parse_json(text)
      return parsed if parsed.is_a?(Hash)

      message = "Expected a JSON object in the HTTP #{status} response"
      message += LOST_CREATION if created
      raise InvalidResponseError.new(message, status: status, body: text[0, 500])
    end

    def build_api_error(response, status)
      text = response_text(response)
      parsed = parse_json(text)
      body = if parsed.is_a?(Hash)
               parsed
             elsif text.strip.empty? || text.strip == "null"
               nil
             else
               text
             end
      code = body.is_a?(Hash) && body["error"].is_a?(String) ? body["error"] : nil
      TornadoAPI.error_class_for(status).new(
        status: status,
        code: code,
        error_message: error_message_from(body),
        body: body,
        headers: response.each_header.to_h,
        retry_after: retry_after_from(response["retry-after"], body)
      )
    end

    def error_message_from(body)
      case body
      when Hash
        message = [body["message"], body["error"]].find { |value| value.is_a?(String) && !value.empty? }
        details = body["details"]
        message = "#{message} (#{details})" if message && details.is_a?(String) && !details.empty?
        message
      when String
        body.strip[0, 500]
      end
    end

    def retry_after_from(header, body)
      value = header.to_s.strip
      unless value.empty?
        return Float(value) if value.match?(/\A\d+(\.\d+)?\z/)

        begin
          return [Time.httpdate(value) - Time.now, 0.0].max
        rescue ArgumentError
          nil
        end
      end
      seconds = body["retry_after"] if body.is_a?(Hash)
      seconds.is_a?(Numeric) && seconds >= 0 ? seconds.to_f : nil
    end

    # @return [Float, nil] seconds to wait, or nil when the error is final
    def retry_delay_for(error, attempt, retry_unsafe)
      return nil if attempt >= @max_retries
      return nil unless error.status == 429 || (error.status >= 500 && retry_unsafe)

      if error.retry_after
        return nil if error.retry_after > @max_retry_delay

        return error.retry_after
      end
      backoff_delay(attempt)
    end

    def backoff_delay(attempt)
      base = [@initial_retry_delay * (2**attempt), @max_retry_delay].min
      base * (0.5 + (Random.rand * 0.5))
    end

    def attempt_limit(deadline)
      # Timeout fails on enormous values: about 30 years at most.
      (deadline - monotonic_now).clamp(SHORTEST_LAST_READ, 1_000_000_000) if deadline
    end

    # @return [Integer, nil] the next attempt, or nil when the deadline comes first
    def wait_before_retry(label, attempt, reason, delay = backoff_delay(attempt), deadline: nil)
      remaining = deadline - monotonic_now if deadline
      if remaining && remaining <= delay
        sleep_for(remaining) if remaining.positive?
        return nil
      end

      log(:warn) do
        format("%<label>s failed (%<reason>s), retry %<n>d/%<max>d in %<delay>.2f s",
               label: label, reason: reason, n: attempt + 1, max: @max_retries, delay: delay)
      end
      sleep_for(delay)
      attempt + 1
    end

    def network_error(error, label, created)
      note = LOST_CREATION if created
      if error.is_a?(Timeout::Error) || error.is_a?(Errno::ETIMEDOUT)
        RequestTimeoutError.new("#{label} timed out (#{error.class})#{note}")
      else
        ConnectionError.new("#{label} failed: #{error.class}: #{error.message}#{note}")
      end
    end

    def response_text(response)
      response.body.to_s.dup.force_encoding(Encoding::UTF_8).scrub
    end

    def parse_json(text)
      JSON.parse(text)
    rescue JSON::ParserError
      nil
    end

    def poll_until(id, timeout, interval, kind, block)
      timeout = positive_number(timeout, "timeout")
      interval = positive_number(interval, "interval")
      deadline = monotonic_now + timeout
      resource = nil
      loop do
        begin
          resource = yield deadline
        rescue ConnectionError, RateLimitError, ServerError
          raise if monotonic_now < deadline

          raise wait_timeout_error(id, timeout, kind, resource)
        end
        block&.call(resource)
        return resource if resource.final?

        remaining = deadline - monotonic_now
        raise wait_timeout_error(id, timeout, kind, resource) if remaining <= 0

        sleep_for([interval, remaining].min)
      end
    end

    def wait_timeout_error(id, timeout, kind, last)
      state = last ? "is still #{last.status.inspect}" : "could not be read"
      WaitTimeoutError.new("#{kind} #{id} #{state} after #{timeout} s", resource_id: id, timeout: timeout, last: last)
    end

    def sleep_for(seconds)
      sleep(seconds)
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def log(level, &block)
      @logger&.public_send(level) { "[tornadoapi] #{block.call}" }
    end

    # ------------------------------------------------------------------
    # Request encoding
    # ------------------------------------------------------------------

    def encode_options(options, spec)
      unknown = options.keys - spec.keys
      unless unknown.empty?
        raise ArgumentError, "unknown option(s): #{unknown.map(&:inspect).join(', ')}"
      end

      options.each_with_object({}) do |(name, value), out|
        next if value.nil?

        out[name.to_s] = encode_value(name, value, spec.fetch(name))
      end
    end

    def encode_value(name, value, type)
      case type
      when :string then string_value(value, name)
      when :integer then integer_value(value, name)
      when :boolean
        raise ArgumentError, "#{name} must be true or false" unless [true, false].include?(value)

        value
      when :storage then encode_storage(value)
      when :clips then encode_clips(value)
      end
    end

    def string_value(value, name)
      case value
      when String then value
      when Symbol, Integer then value.to_s
      else raise ArgumentError, "#{name} must be a String"
      end
    end

    def integer_value(value, name)
      return value if value.is_a?(Integer)
      return Integer(value, 10) if value.is_a?(String) && value.match?(/\A-?\d+\z/)

      raise ArgumentError, "#{name} must be an Integer"
    end

    def encode_storage(storage)
      case storage
      when Storage then storage.to_h
      when Hash then Model.deep_stringify(storage)
      else raise ArgumentError, "storage must be a TornadoAPI::Storage or a Hash"
      end
    end

    def encode_clips(clips)
      raise ArgumentError, "clips must be an Array of {clip_start:, clip_end:}" unless clips.is_a?(Array)

      clips.map do |clip|
        clip = clip.is_a?(Hash) ? Model.deep_stringify(clip) : nil
        unless clip && clip.keys.sort == %w[clip_end clip_start]
          raise ArgumentError, "each clip must be a Hash with exactly clip_start and clip_end"
        end

        { "clip_start" => string_value(clip["clip_start"], "clip_start"),
          "clip_end" => string_value(clip["clip_end"], "clip_end") }
      end
    end

    def encode_bulk_item(item)
      case item
      when String then { "url" => require_string(item, "url") }
      when Hash
        item = Model.deep_stringify(item)
        unknown = item.keys - %w[url filename]
        raise ArgumentError, "bulk items accept only url and filename, got #{unknown.join(', ')}" unless unknown.empty?

        encoded = { "url" => require_string(item["url"], "url") }
        encoded["filename"] = string_value(item["filename"], "filename") unless item["filename"].nil?
        encoded
      else
        raise ArgumentError, "bulk items must be URL Strings or {url:, filename:} Hashes"
      end
    end

    def encode_renames(renames)
      pairs = case renames
              when Hash then renames.map { |job_id, filename| { "job_id" => job_id, "filename" => filename } }
              when Array then renames.map { |item| item.is_a?(Hash) ? Model.deep_stringify(item) : item }
              else raise ArgumentError, "renames must be a Hash or an Array of {job_id:, filename:}"
              end
      pairs.map do |pair|
        raise ArgumentError, "each rename must be {job_id:, filename:}" unless pair.is_a?(Hash)

        { "job_id" => require_string(pair["job_id"], "job_id"),
          "filename" => require_string(pair["filename"], "filename") }
      end
    end

    def require_string(value, name)
      return value if value.is_a?(String) && !value.strip.empty?

      raise ArgumentError, "#{name} must be a non-empty String"
    end

    def path_segment(value)
      value = require_string(value, "id")
      raise ArgumentError, "id is not a valid identifier" if %w[. ..].include?(value)

      URI.encode_www_form_component(value).gsub("+", "%20")
    end

    def validate_base_url(url)
      uri = URI.parse(url.to_s)
      unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?
        raise ArgumentError, "base_url must be an http(s) URL"
      end

      url.to_s.chomp("/")
    rescue URI::InvalidURIError
      raise ArgumentError, "base_url must be an http(s) URL"
    end

    def positive_number(value, name)
      raise ArgumentError, "#{name} must be a positive number" unless value.is_a?(Numeric) && value.positive?

      value
    end

    def non_negative_integer(value, name)
      raise ArgumentError, "#{name} must be an Integer >= 0" unless value.is_a?(Integer) && value >= 0

      value
    end
  end
end
