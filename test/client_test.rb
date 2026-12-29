# frozen_string_literal: true

require_relative "test_helper"

class ClientTest < TornadoTest
  VIDEO = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
  JOB_ID = "550e8400-e29b-41d4-a716-446655440000"

  def test_sends_api_key_user_agent_and_json_headers
    @server.enqueue(201, { "job_id" => JOB_ID })

    result = client.create_job(VIDEO)

    assert_equal JOB_ID, result.job_id
    refute_predicate result, :batch?
    assert_equal [JOB_ID], result.job_ids
    request = @server.last_request
    assert_equal "POST", request.method
    assert_equal "/jobs", request.path
    assert_equal API_KEY, request.headers["x-api-key"]
    assert_equal "tornado-sdk-ruby/#{TornadoAPI::VERSION}", request.headers["user-agent"]
    assert_equal "application/json", request.headers["content-type"]
    assert_equal "application/json", request.headers["accept"]
    assert_equal({ "url" => VIDEO }, request.json)
  end

  def test_create_job_sends_only_given_options_with_documented_types
    @server.enqueue(201, { "job_id" => JOB_ID })

    client.create_job(VIDEO, format: :mp4, max_resolution: 720, clip_start: 90, clip_end: "00:03:00",
                             video_quality: 20, audio_only: false, download_subtitles: true,
                             webhook_url: "https://example.com/hook", storage_provider: "gcs",
                             filename: nil, max_duration: "3600")

    assert_equal(
      {
        "url" => VIDEO, "format" => "mp4", "max_resolution" => "720", "clip_start" => "90",
        "clip_end" => "00:03:00", "video_quality" => 20, "audio_only" => false,
        "download_subtitles" => true, "webhook_url" => "https://example.com/hook",
        "storage_provider" => "gcs", "max_duration" => 3600
      },
      @server.last_request.json
    )
  end

  def test_create_job_with_clips_inline_storage_and_cookies
    @server.enqueue(201, { "job_id" => JOB_ID })
    storage = TornadoAPI::Storage.s3(endpoint: "https://s3.us-east-1.amazonaws.com", bucket: "my-videos",
                                     region: "us-east-1", access_key: "AKIAEXAMPLE", secret_key: "s3cr3t",
                                     folder_prefix: "downloads/")

    client.create_job(VIDEO, clips: [{ clip_start: "0:10", clip_end: 20 }, { "clip_start" => "1:00", "clip_end" => "1:30" }],
                             storage: storage, cookies: "# Netscape HTTP Cookie File\n")

    body = @server.last_request.json
    assert_equal [{ "clip_start" => "0:10", "clip_end" => "20" }, { "clip_start" => "1:00", "clip_end" => "1:30" }],
                 body["clips"]
    assert_equal({ "provider" => "s3", "endpoint" => "https://s3.us-east-1.amazonaws.com", "bucket" => "my-videos",
                   "region" => "us-east-1", "access_key" => "AKIAEXAMPLE", "secret_key" => "s3cr3t",
                   "folder_prefix" => "downloads/" }, body["storage"])
    assert_equal "# Netscape HTTP Cookie File\n", body["cookies"]
  end

  def test_create_job_timeout_applies_to_that_call_only
    2.times { @server.enqueue(201, { "job_id" => JOB_ID }, delay: 0.6) }
    c = client(timeout: 0.2)

    assert_equal JOB_ID, c.create_job(VIDEO, timeout: 5).job_id
    assert_equal({ "url" => VIDEO }, @server.last_request.json)
    assert_raises(TornadoAPI::RequestTimeoutError) { c.create_job(VIDEO) }
    assert_raises(ArgumentError) { c.create_job(VIDEO, timeout: 0) }
    assert_equal 2, @server.requests.size
  end

  def test_create_job_accepts_storage_as_hash
    @server.enqueue(201, { "job_id" => JOB_ID })

    client.create_job(VIDEO, storage: { provider: "oss", endpoint: "https://oss.example", bucket: "b",
                                        access_key_id: "id", access_key_secret: "secret" })

    assert_equal "oss", @server.last_request.json["storage"]["provider"]
  end

  def test_create_job_rejects_invalid_arguments_without_sending
    c = client
    assert_raises(ArgumentError) { c.create_job(VIDEO, fromat: "mp4") }
    assert_raises(ArgumentError) { c.create_job(VIDEO, audio_only: "yes") }
    assert_raises(ArgumentError) { c.create_job(VIDEO, video_quality: 23.5) }
    assert_raises(ArgumentError) { c.create_job(VIDEO, clips: [{ clip_start: "1" }]) }
    assert_raises(ArgumentError) { c.create_job(VIDEO, storage: "s3") }
    assert_raises(ArgumentError) { c.create_job("") }
    assert_raises(ArgumentError) { c.create_job(nil) }
    assert_empty @server.requests
  end

  def test_create_job_for_spotify_show_returns_batch
    @server.enqueue(201, {
                      "batch_id" => "b1", "total_episodes" => 2, "paused" => true,
                      "episodes" => [{ "job_id" => "e1", "url" => "https://open.spotify.com/episode/abc",
                                       "title" => "Episode 1" },
                                     { "job_id" => "e2", "url" => "https://open.spotify.com/episode/def",
                                       "title" => "Episode 2" }],
                      "episode_jobs" => %w[e1 e2]
                    })

    result = client.create_job("https://open.spotify.com/show/7iQXmUT7XGuZSzAMjoNWlX", paused: true)

    assert_predicate result, :batch?
    assert_nil result.job_id
    assert_equal true, result.paused
    assert_equal %w[e1 e2], result.job_ids
    assert_instance_of TornadoAPI::Episode, result.episodes.first
    assert_equal "Episode 2", result.episodes.last.title
    assert_equal true, @server.last_request.json["paused"]
  end

  def test_create_job_for_channel_returns_video_jobs
    @server.enqueue(201, { "batch_id" => "b2", "total_videos" => 3, "video_jobs" => %w[v1 v2 v3],
                           "channel_id" => "UCx", "playlist_id" => "UUx" })

    result = client.create_job("https://www.youtube.com/@veritasium")

    assert_predicate result, :batch?
    assert_equal 3, result.total_videos
    assert_equal %w[v1 v2 v3], result.job_ids
    assert_equal "UUx", result.playlist_id
  end

  def test_job_reads_documented_fields_and_keeps_unknown_ones
    @server.enqueue(200, {
                      "id" => JOB_ID, "url" => VIDEO, "status" => "Warning", "step" => "Warning",
                      "error" => "This video is private.", "error_type" => "warning", "failure_kind" => "geo_blocked",
                      "failure" => { "kind" => "geo_blocked", "allowed_countries" => %w[US CA],
                                     "detected_by" => "precheck" },
                      "created_at" => 1_705_507_200_000, "brand_new_field" => 42
                    })

    job = client.job(JOB_ID)

    assert_equal "/jobs/#{JOB_ID}", @server.last_request.path
    assert_equal "GET", @server.last_request.method
    assert_nil @server.last_request.headers["content-type"]
    assert_equal TornadoAPI::JobStatus::WARNING, job.status
    assert_predicate job, :warning?
    assert_predicate job, :final?
    assert_equal "geo_blocked", job.failure_kind
    assert_equal %w[US CA], job.failure.allowed_countries
    assert_equal "precheck", job.failure.detected_by
    assert_equal 1_705_507_200_000, job.created_at
    assert_equal 42, job["brand_new_field"]
    assert_equal 42, job[:brand_new_field]
    assert_nil job.s3_url
  end

  def test_job_with_clip_files
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Completed", "s3_url" => "https://files.example/a",
                           "clip_files" => [{ "clip_start" => "0", "clip_end" => "10", "s3_key" => "videos/a.mp4",
                                              "s3_url" => "https://files.example/a", "file_size" => 10 }] })

    job = client.job(JOB_ID)

    assert_predicate job, :completed?
    assert_instance_of TornadoAPI::ClipFile, job.clip_files.first
    assert_equal "videos/a.mp4", job.clip_files.first.s3_key
  end

  def test_ids_are_escaped_in_paths
    @server.enqueue(200, { "id" => "x", "status" => "Pending" })

    client.job("a/b c")

    assert_equal "/jobs/a%2Fb%20c", @server.last_request.path
    assert_raises(ArgumentError) { client.job("..") }
    assert_raises(ArgumentError) { client.job(" ") }
  end

  def test_jobs_sends_pagination_and_status_filter
    @server.enqueue(200, { "jobs" => [{ "id" => "j1", "status" => "Completed", "s3_key" => "videos/a.mp4" },
                                      { "id" => "j2", "status" => "Processing" }],
                           "total" => 142, "limit" => 2, "offset" => 10 })

    page = client.jobs(limit: 2, offset: 10, status: :completed)

    assert_equal({ "limit" => "2", "offset" => "10", "status" => "completed" }, @server.last_request.params)
    assert_equal 142, page.total
    assert_equal %w[j1 j2], page.map(&:id)
    assert_equal "videos/a.mp4", page.jobs.first.s3_key
    assert_instance_of TornadoAPI::Job, page.first
  end

  def test_jobs_without_parameters_sends_no_query
    @server.enqueue(200, { "jobs" => [], "total" => 0, "limit" => 20, "offset" => 0 })

    client.jobs

    assert_nil @server.last_request.query
  end

  def test_each_job_follows_offsets_until_total
    @server.enqueue(200, { "jobs" => [{ "id" => "1" }, { "id" => "2" }], "total" => 5, "limit" => 2, "offset" => 0 })
    @server.enqueue(200, { "jobs" => [{ "id" => "3" }, { "id" => "4" }], "total" => 5, "limit" => 2, "offset" => 2 })
    @server.enqueue(200, { "jobs" => [{ "id" => "5" }], "total" => 5, "limit" => 2, "offset" => 4 })

    ids = client.each_job(status: "failed", page_size: 2).map(&:id)

    assert_equal %w[1 2 3 4 5], ids
    assert_equal(%w[0 2 4], @server.requests.map { |r| r.params["offset"] })
    assert(@server.requests.all? { |r| r.params["status"] == "failed" && r.params["limit"] == "2" })
  end

  def test_each_job_stops_on_empty_page
    @server.enqueue(200, { "jobs" => [{ "id" => "1" }], "limit" => 1, "offset" => 0 })
    @server.enqueue(200, { "jobs" => [], "limit" => 1, "offset" => 1 })

    assert_equal ["1"], client.each_job(page_size: 1).map(&:id)
    assert_equal 2, @server.requests.size
  end

  def test_each_job_continues_when_the_total_is_unavailable
    @server.enqueue(200, { "jobs" => [{ "id" => "1" }, { "id" => "2" }], "total" => 0, "limit" => 2, "offset" => 0 })
    @server.enqueue(200, { "jobs" => [{ "id" => "3" }], "total" => 3, "limit" => 2, "offset" => 2 })

    assert_equal %w[1 2 3], client.each_job(page_size: 2).map(&:id)
  end

  def test_each_job_yields_a_job_once_when_new_jobs_shift_the_pages
    jobs = %w[4 3 2 1].map { |id| { "id" => id, "status" => "Failed" } }
    @server.handle do |request|
      if request.method == "POST"
        jobs.unshift({ "id" => "new-#{jobs.size}", "status" => "Pending" })
        next [201, { "job_id" => jobs.first["id"] }]
      end
      offset = request.params["offset"].to_i
      next [400, { "error" => "endless listing" }] if offset > 20

      [200, { "jobs" => jobs[offset, 2] || [], "total" => jobs.size, "limit" => 2, "offset" => offset }]
    end
    c = client

    c.each_job(page_size: 2) { |job| c.retry_job(job.id) if job.failed? }

    retried = @server.requests.select { |r| r.method == "POST" }.map(&:path)
    assert_equal %w[/jobs/4/retry /jobs/3/retry /jobs/2/retry /jobs/1/retry], retried
  end

  def test_each_job_with_a_status_lets_the_block_change_that_status
    jobs = Array.new(5) { |n| { "id" => n.to_s, "status" => "Pending" } }
    @server.handle do |request|
      if request.method == "DELETE"
        jobs.find { |job| request.path == "/jobs/#{job['id']}" }["status"] = "Cancelled"
        next [200, { "status" => "cancelled" }]
      end
      offset = request.params["offset"].to_i
      pending = jobs.select { |job| job["status"] == "Pending" }
      [200, { "jobs" => pending[offset, 2] || [], "total" => pending.size, "limit" => 2, "offset" => offset }]
    end
    c = client

    c.each_job(status: :pending, page_size: 2) { |job| c.cancel_job(job.id) }

    assert_equal ["Cancelled"], jobs.map { |job| job["status"] }.uniq
    assert_equal %w[GET GET GET DELETE DELETE DELETE DELETE DELETE], @server.requests.map(&:method)
  end

  def test_each_job_without_a_status_reads_pages_as_needed
    @server.enqueue(200, { "jobs" => [{ "id" => "1" }, { "id" => "2" }], "total" => 4, "limit" => 2, "offset" => 0 })

    assert_equal "1", client.each_job(page_size: 2).first.id
    assert_equal 1, @server.requests.size
  end

  def test_cancel_job
    @server.enqueue(200, { "message" => "Cancellation requested", "job_id" => JOB_ID, "status" => "cancelling" })

    result = client.cancel_job(JOB_ID)

    assert_equal "DELETE", @server.last_request.method
    assert_equal "/jobs/#{JOB_ID}", @server.last_request.path
    assert_predicate result, :cancelling?
    refute_predicate result, :cancelled?
  end

  def test_retry_job_posts_without_body
    @server.enqueue(201, { "job_id" => "new", "original_job_id" => JOB_ID, "message" => "Job re-queued successfully" })

    result = client.retry_job(JOB_ID)

    request = @server.last_request
    assert_equal "POST", request.method
    assert_equal "/jobs/#{JOB_ID}/retry", request.path
    assert_equal "", request.body
    assert_nil request.headers["content-type"]
    assert_equal "new", result.job_id
    assert_equal JOB_ID, result.original_job_id
  end

  def test_delete_job_file_without_and_with_storage
    @server.enqueue(200, { "message" => "File deleted successfully", "job_id" => JOB_ID,
                           "deleted_key" => "videos/my-video.mp4" })
    @server.enqueue(200, { "message" => "Clips deleted successfully", "job_id" => JOB_ID, "deleted_files" => 2 })
    storage = TornadoAPI::Storage.s3(endpoint: "https://r2.example", bucket: "b", region: "auto",
                                     access_key: "ak", secret_key: "sk")

    first = client.delete_job_file(JOB_ID)
    second = client.delete_job_file(JOB_ID, storage: storage)

    plain, with_storage = @server.requests
    assert_equal "DELETE", plain.method
    assert_equal "/jobs/#{JOB_ID}/file", plain.path
    assert_equal "", plain.body
    assert_equal "videos/my-video.mp4", first.deleted_key
    assert_equal "DELETE", with_storage.method
    assert_equal "application/json", with_storage.headers["content-type"]
    assert_equal({ "storage" => storage.to_h }, with_storage.json)
    assert_equal 2, second.deleted_files
  end

  def test_create_bulk_jobs
    @server.enqueue(201, { "batch_id" => "b1", "total_jobs" => 3, "job_ids" => %w[a b c] })

    result = client.create_bulk_jobs(
      ["https://youtube.com/watch?v=video1",
       { url: "https://youtube.com/watch?v=video2", filename: "second" },
       { "url" => "https://youtube.com/watch?v=video3" }],
      folder: "my-downloads", format: "mp4", max_resolution: 1080, audio_only: true, webhook_url: "https://e.x/h"
    )

    request = @server.last_request
    assert_equal "/jobs/bulk", request.path
    assert_equal(
      {
        "jobs" => [{ "url" => "https://youtube.com/watch?v=video1" },
                   { "url" => "https://youtube.com/watch?v=video2", "filename" => "second" },
                   { "url" => "https://youtube.com/watch?v=video3" }],
        "folder" => "my-downloads", "format" => "mp4", "max_resolution" => "1080", "audio_only" => true,
        "webhook_url" => "https://e.x/h"
      },
      request.json
    )
    assert_equal 3, result.total_jobs
    assert_equal %w[a b c], result.job_ids
    assert_nil result.rejected_jobs
  end

  def test_create_bulk_jobs_reports_rejected_items
    @server.enqueue(201, { "batch_id" => "b1", "total_jobs" => 1, "job_ids" => %w[a], "rejected_jobs" => [1] })

    result = client.create_bulk_jobs(%w[https://youtube.com/watch?v=video1 https://youtube.com/watch?v=video2])

    assert_equal [1], result.rejected_jobs
  end

  def test_create_bulk_jobs_rejects_options_the_route_does_not_accept
    c = client
    assert_raises(ArgumentError) { c.create_bulk_jobs([{ url: "u", cookies: "x" }]) }
    assert_raises(ArgumentError) { c.create_bulk_jobs(["u"], storage: { provider: "s3" }) }
    assert_raises(ArgumentError) { c.create_bulk_jobs(["u"], enable_progress_webhook: true) }
    assert_raises(ArgumentError) { c.create_bulk_jobs("u") }
    assert_empty @server.requests
  end

  def test_batch_status
    @server.enqueue(200, { "id" => "b1", "show_url" => "https://open.spotify.com/show/x", "status" => "processing",
                           "folder" => nil, "total_episodes" => 4, "completed_episodes" => 1,
                           "failed_episodes" => 1, "skipped_episodes" => 0, "episode_jobs" => %w[1 2 3 4] })

    batch = client.batch("b1")

    assert_equal "/batch/b1", @server.last_request.path
    assert_predicate batch, :processing?
    refute_predicate batch, :final?
    assert_in_delta 50.0, batch.progress_percent
  end

  def test_rename_batch_jobs_accepts_hash_or_array
    @server.enqueue(200, { "updated" => 2, "errors" => [] })
    @server.enqueue(200, { "updated" => 1, "errors" => ["Job xyz does not belong to this batch"] })

    first = client.rename_batch_jobs("b1", { "uuid-1" => "01 - Intro", "uuid-2" => "02 - Next" })
    second = client.rename_batch_jobs("b1", [{ job_id: "uuid-1", filename: "01" }, { job_id: "xyz", filename: "x" }])

    one, two = @server.requests
    assert_equal "PATCH", one.method
    assert_equal "/batch/b1/jobs", one.path
    assert_equal({ "renames" => [{ "job_id" => "uuid-1", "filename" => "01 - Intro" },
                                 { "job_id" => "uuid-2", "filename" => "02 - Next" }] }, one.json)
    assert_equal({ "renames" => [{ "job_id" => "uuid-1", "filename" => "01" },
                                 { "job_id" => "xyz", "filename" => "x" }] }, two.json)
    assert_equal 2, first.updated
    assert_equal ["Job xyz does not belong to this batch"], second.errors
  end

  def test_start_batch
    @server.enqueue(200, { "batch_id" => "b1", "started_jobs" => 142, "status" => "processing" })

    result = client.start_batch("b1")

    assert_equal "POST", @server.last_request.method
    assert_equal "/batch/b1/start", @server.last_request.path
    assert_equal 142, result.started_jobs
  end

  def test_metadata
    @server.enqueue(200, { "title" => "Rick Astley", "duration" => 213.0, "width" => 1920, "height" => 1080,
                           "upload_date" => "20091025", "filesize_approx" => nil })

    meta = client.metadata(VIDEO)

    assert_equal "/metadata", @server.last_request.path
    assert_equal({ "url" => VIDEO }, @server.last_request.json)
    assert_equal "Rick Astley", meta.title
    assert_in_delta 213.0, meta.duration
    assert_nil meta.filesize_approx
  end

  def test_is_short
    @server.enqueue(200, { "is_short" => true, "video_type" => "short", "width" => 1080, "height" => 1920,
                           "aspect_ratio" => 1.778, "duration_seconds" => 33 })

    result = client.is_short("https://www.youtube.com/shorts/SXHMnicI6Pg")

    assert_equal "/is-short", @server.last_request.path
    assert_predicate result, :short?
    refute_predicate result, :live?
    assert_equal 1920, result.height
  end

  def test_spotify_show_has_video
    @server.enqueue(200, { "show_id" => "11VjrLJfoiNvgjjqov4RWh", "has_video" => true, "episodes_scanned" => 100,
                           "total_episodes" => 100, "determinate" => true, "cached" => false })

    result = client.spotify_show_has_video("11VjrLJfoiNvgjjqov4RWh")

    assert_equal "GET", @server.last_request.method
    assert_equal "/spotify/show/11VjrLJfoiNvgjjqov4RWh/hasVideo", @server.last_request.path
    assert_predicate result, :has_video?
    assert_predicate result, :determinate?
    refute_predicate result, :cached?
  end

  def test_usage
    @server.enqueue(200, { "client_name" => "My Trial Account", "usage_count" => 42, "storage_usage_gb" => 3.0,
                           "storage_limit_gb" => 1000.0, "storage_limit_bytes" => 1_000_000_000_000,
                           "storage_remaining_gb" => 997.0 })

    usage = client.usage

    assert_equal "/usage", @server.last_request.path
    assert_equal 42, usage.usage_count
    assert_equal 1_000_000_000_000, usage.storage_limit_bytes
    assert_nil usage.billing_error
  end

  def test_wait_for_job_polls_until_final_status
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Pending", "step" => "Queued" })
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Processing", "step" => "Downloading" })
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Completed", "s3_url" => "https://files.tornadoapi.io/x" })
    c = client
    seen = []

    job = c.wait_for_job(JOB_ID, timeout: 60, interval: 2) { |current| seen << current.status }

    assert_predicate job, :completed?
    assert_equal "https://files.tornadoapi.io/x", job.s3_url
    assert_equal %w[Pending Processing Completed], seen
    assert_equal [2, 2], c.sleeps
    assert_equal 3, @server.requests.size
  end

  def test_wait_for_job_returns_failed_jobs
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Failed", "error" => "boom", "error_type" => "error" })

    job = client.wait_for_job(JOB_ID)

    assert_predicate job, :failed?
    assert_equal "boom", job.error
  end

  def test_wait_for_job_raises_at_the_deadline
    @server.handle { |_request| [200, { "id" => JOB_ID, "status" => "Processing" }] }
    c = client

    error = assert_raises(TornadoAPI::WaitTimeoutError) { c.wait_for_job(JOB_ID, timeout: 10, interval: 3) }

    assert_equal JOB_ID, error.resource_id
    assert_equal 10, error.timeout
    assert_predicate error.last, :processing?
    assert_equal [3, 3, 3, 1], c.sleeps
    assert_equal 5, @server.requests.size
    assert_match(/still "Processing" after 10 s/, error.message)
  end

  def test_waits_end_at_their_limit_when_the_api_is_silent
    # The system accepts the connection, and nobody reads it.
    silent = TCPServer.new("127.0.0.1", 0)
    c = TornadoAPI::Client.new(api_key: API_KEY, base_url: "http://127.0.0.1:#{silent.addr[1]}", timeout: 5)

    [-> { c.wait_for_job(JOB_ID, timeout: 0.3) }, -> { c.wait_for_batch("b1", timeout: 0.3) }].each do |wait|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      error = assert_raises(TornadoAPI::WaitTimeoutError, &wait)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
      assert_kind_of TornadoAPI::RequestTimeoutError, error.cause
      assert_nil error.last
    end
  ensure
    silent&.close
  end

  def test_waits_cut_an_answer_that_never_ends
    slow = TCPServer.new("127.0.0.1", 0)
    server = Thread.new do
      socket = slow.accept
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n")
      loop { socket.write(" ") && sleep(0.05) }
    rescue SystemCallError, IOError
      nil
    end
    c = TornadoAPI::Client.new(api_key: API_KEY, base_url: "http://127.0.0.1:#{slow.addr[1]}", timeout: 5)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(TornadoAPI::WaitTimeoutError) { c.wait_for_job(JOB_ID, timeout: 0.3) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
  ensure
    server&.kill
    slow&.close
  end

  def test_waits_do_not_retry_after_their_limit
    %i[wait_for_job wait_for_batch].each do |name|
      @server.enqueue(503, { "error" => "unavailable" }, headers: { "Retry-After" => "4" })
      c = client

      error = assert_raises(TornadoAPI::WaitTimeoutError) { c.public_send(name, JOB_ID, timeout: 2) }

      assert_kind_of TornadoAPI::ServerError, error.cause
      assert_equal [2.0], c.sleeps
    end
    assert_equal 2, @server.requests.size
  end

  def test_an_error_before_the_limit_of_a_wait_is_raised
    @server.enqueue(200, { "id" => JOB_ID, "status" => "Processing" })
    2.times { @server.enqueue(502) }

    assert_raises(TornadoAPI::ServerError) { client(max_retries: 1).wait_for_job(JOB_ID, timeout: 60) }
  end

  def test_wait_for_job_validates_its_arguments
    assert_raises(ArgumentError) { client.wait_for_job(JOB_ID, timeout: 0) }
    assert_raises(ArgumentError) { client.wait_for_job(JOB_ID, interval: -1) }
  end

  def test_wait_for_batch_stops_on_finished_status
    @server.enqueue(200, { "id" => "b1", "status" => "processing", "total_episodes" => 2, "completed_episodes" => 1,
                           "failed_episodes" => 0, "skipped_episodes" => 0 })
    @server.enqueue(200, { "id" => "b1", "status" => "finished", "total_episodes" => 2, "completed_episodes" => 1,
                           "failed_episodes" => 0, "skipped_episodes" => 1 })
    c = client

    batch = c.wait_for_batch("b1", timeout: 100, interval: 10)

    assert_predicate batch, :finished?
    assert_predicate batch, :final?
    assert_equal [10], c.sleeps
  end

  def test_api_key_defaults_to_environment_variable
    previous = ENV.fetch("TORNADO_API_KEY", nil)
    ENV["TORNADO_API_KEY"] = "sk_from_env"
    @server.enqueue(200, { "client_name" => "x", "usage_count" => 0, "storage_usage_gb" => 0.0 })

    TornadoAPI::Client.new(base_url: @server.url).usage

    assert_equal "sk_from_env", @server.last_request.headers["x-api-key"]
  ensure
    previous.nil? ? ENV.delete("TORNADO_API_KEY") : ENV["TORNADO_API_KEY"] = previous
  end

  def test_constructor_validates_configuration
    previous = ENV.delete("TORNADO_API_KEY")
    assert_raises(ArgumentError) { TornadoAPI::Client.new }
    assert_raises(ArgumentError) { TornadoAPI::Client.new(api_key: "  ") }
    assert_raises(ArgumentError) { TornadoAPI::Client.new(api_key: "sk\nInjected: 1") }
    assert_raises(ArgumentError) { TornadoAPI::Client.new(api_key: "sk", base_url: "ftp://x") }
    assert_raises(ArgumentError) { TornadoAPI::Client.new(api_key: "sk", timeout: 0) }
    assert_raises(ArgumentError) { TornadoAPI::Client.new(api_key: "sk", max_retries: -1) }
  ensure
    ENV["TORNADO_API_KEY"] = previous if previous
  end

  def test_trailing_slash_in_base_url
    @server.enqueue(200, { "client_name" => "x", "usage_count" => 0, "storage_usage_gb" => 0.0 })

    TornadoAPI::Client.new(api_key: API_KEY, base_url: "#{@server.url}/").usage

    assert_equal "/usage", @server.last_request.path
  end
  def test_ipv6_base_url_is_dialed_without_brackets
    c = RecordingClient.new(api_key: API_KEY, base_url: "http://[::1]:1", max_retries: 0)

    error = assert_raises(TornadoAPI::ConnectionError) { c.usage }

    assert_includes error.message, "TCP connection to ::1:1 "
  end
end
