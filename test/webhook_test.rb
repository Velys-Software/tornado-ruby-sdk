# frozen_string_literal: true

require_relative "test_helper"

class WebhookTest < Minitest::Test
  KEY = "whk_test_7f3a9c"
  Webhook = TornadoAPI::Webhook

  def test_valid_key_accepts_only_the_exact_saved_key
    assert Webhook.valid_key?(KEY, KEY)
    refute Webhook.valid_key?("whk_test_7f3a9d", KEY)
    refute Webhook.valid_key?("#{KEY}x", KEY)
    refute Webhook.valid_key?(KEY[0..-2], KEY)
    refute Webhook.valid_key?(nil, KEY)
    refute Webhook.valid_key?("", KEY)
    refute Webhook.valid_key?(KEY, "")
    refute Webhook.valid_key?(KEY, nil)
    refute Webhook.valid_key?("", "")
  end

  def test_verify_key_raises_on_mismatch
    assert Webhook.verify_key!(KEY, KEY)
    error = assert_raises(TornadoAPI::WebhookVerificationError) { Webhook.verify_key!("nope", KEY) }
    refute_includes error.message, KEY
    assert_includes error.message, "X-Tornado-Webhook-Key"
  end

  def test_verify_and_parse_organization_event
    body = '{"event":"job.completed","delivery_id":"d-1","at":"2026-12-01T10:00:00Z","data":{"job_id":"j-1"}}'

    event = Webhook.verify_and_parse(body, received_key: KEY, expected_key: KEY)

    assert_predicate event, :organization_event?
    assert_equal "job.completed", event.name
    assert_equal "d-1", event.delivery_id
    assert_equal({ "job_id" => "j-1" }, event.data)
    assert_raises(TornadoAPI::WebhookVerificationError) do
      Webhook.verify_and_parse(body, received_key: nil, expected_key: KEY)
    end
  end

  def test_parse_per_job_completion_and_failure_payloads
    completed = Webhook.parse_event(JSON.generate(
                                      "type" => "job_completed", "job_id" => "j-1", "status" => "completed",
                                      "url" => "https://youtube.com/watch?v=x", "key" => "videos/my-video.mp4",
                                      "s3_url" => "https://files.tornadoapi.io/videos/my-video.mp4?verify=1",
                                      "title" => "My Video Title", "subtitle_key" => nil
                                    ))
    warning = Webhook.parse_event(
      "type" => "job_warning", "job_id" => "j-2", "status" => "warning", "error" => "This video is private.",
      "failure_kind" => "private", "failure" => { "kind" => "private", "detected_by" => "precheck" }
    )
    skipped = Webhook.parse_event('{"type":"job_skipped","job_id":"j-3","status":"skipped","reason":"DRM"}')

    refute_predicate completed, :organization_event?
    assert_equal "job_completed", completed.name
    assert_equal "videos/my-video.mp4", completed.key
    assert_equal "My Video Title", completed.title
    assert_equal "private", warning.failure.kind
    assert_equal "DRM", skipped.reason
  end

  def test_parse_batch_and_progress_payloads
    batch = Webhook.parse_event('{"type":"batch_completed","batch_id":"b","status":"finished",' \
                                '"total_episodes":3,"completed_episodes":2,"failed_episodes":0,"skipped_episodes":1}')
    progress = Webhook.parse_event('{"type":"progress","job_id":"j","stage":"muxing","progress_percent":33}')

    assert_equal 1, batch.skipped_episodes
    assert_equal "muxing", progress.stage
    assert_equal 33, progress.progress_percent
  end

  def test_parse_event_rejects_non_objects
    assert_raises(TornadoAPI::WebhookVerificationError) { Webhook.parse_event("not json") }
    assert_raises(TornadoAPI::WebhookVerificationError) { Webhook.parse_event("[1,2]") }
    assert_raises(TornadoAPI::WebhookVerificationError) { Webhook.parse_event("") }
  end

  def test_parse_signature_header
    signature = Webhook.parse_signature_header("t=1764583200,v1=ABCDEF0123,v1=99aa")

    assert_equal 1_764_583_200, signature.timestamp
    assert_equal %w[abcdef0123 99aa], signature.signatures
    assert_equal Time.at(1_764_583_200), signature.time
  end

  def test_parse_signature_header_tolerates_spaces_and_unknown_parts
    signature = Webhook.parse_signature_header(" t=10 , v0=zz, v1=00ff ")

    assert_equal 10, signature.timestamp
    assert_equal ["00ff"], signature.signatures
  end

  def test_parse_signature_header_rejects_malformed_values
    [nil, "", "v1=00ff", "t=10", "t=abc,v1=00ff", "t=10,v1=not-hex", "garbage"].each do |header|
      assert_raises(TornadoAPI::WebhookVerificationError, header.inspect) { Webhook.parse_signature_header(header) }
    end
  end

  def test_verify_timestamp_inside_and_outside_the_window
    now = Time.at(1_000_000)
    signature = Webhook.parse_signature_header("t=999800,v1=00")

    assert Webhook.verify_timestamp!(signature, tolerance: 300, now: now)
    assert Webhook.verify_timestamp!(1_000_250, tolerance: 300, now: now)
    assert_raises(TornadoAPI::WebhookVerificationError) do
      Webhook.verify_timestamp!(signature, tolerance: 100, now: now)
    end
    assert_raises(TornadoAPI::WebhookVerificationError) do
      Webhook.verify_timestamp!(1_000_400, tolerance: 300, now: now)
    end
    assert_raises(ArgumentError) { Webhook.verify_timestamp!("999800", now: now) }
  end
end
