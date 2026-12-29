# frozen_string_literal: true

require_relative "test_helper"

class ModelsTest < Minitest::Test
  def test_job_statuses_are_the_documented_ones
    assert_equal %w[Pending Processing Completed Failed Warning Skipped Cancelled CancelledByAdmin],
                 TornadoAPI::JobStatus::ALL
    assert_equal %w[Completed Failed Warning Skipped Cancelled CancelledByAdmin], TornadoAPI::JobStatus::FINAL
  end

  def test_job_predicates_follow_status
    expectations = {
      "Pending" => :pending?, "Processing" => :processing?, "Completed" => :completed?, "Failed" => :failed?,
      "Warning" => :warning?, "Skipped" => :skipped?, "Cancelled" => :cancelled?,
      "CancelledByAdmin" => :cancelled_by_admin?
    }
    expectations.each do |status, predicate|
      job = TornadoAPI::Job.new("id" => "j", "status" => status)
      assert job.public_send(predicate), "#{status} should answer #{predicate}"
      (expectations.values - [predicate]).each { |other| refute job.public_send(other) }
      assert_equal !%w[Pending Processing].include?(status), job.final?
    end
  end

  def test_content_notice_is_typed_on_jobs_and_webhooks
    notice = { "code" => "beginning_unavailable", "message" => "The file starts later.",
               "estimated_start_seconds" => 33_037.998, "first_served_segment" => 16_519,
               "delivered_seconds" => 9862.002, "source_duration_seconds" => 42_900 }
    job = TornadoAPI::Job.new("status" => "Completed", "content_notice" => notice)
    event = TornadoAPI::Webhook.parse_event("type" => "job_completed", "content_notice" => notice)

    [job, event].each do |model|
      assert_instance_of TornadoAPI::ContentNotice, model.content_notice
      notice.each { |field, value| assert_equal value, model.content_notice.public_send(field) }
    end
    assert_nil TornadoAPI::Job.new("status" => "Completed").content_notice
  end

  def test_unknown_future_status_is_not_final
    refute_predicate TornadoAPI::Job.new("id" => "j", "status" => "Archived"), :final?
  end

  def test_model_accepts_symbol_keys_and_exposes_raw_json
    job = TornadoAPI::Job.new(id: "j", status: "Completed", failure: nil, extra: { nested: [1, { a: 2 }] })

    assert_equal "j", job.id
    assert_equal({ "id" => "j", "status" => "Completed", "failure" => nil,
                   "extra" => { "nested" => [1, { "a" => 2 }] } }, job.to_h)
    assert job.key?(:failure)
    refute job.key?("s3_url")
    copy = job.to_h
    copy["id"] = "changed"
    assert_equal "j", job.id
  end

  def test_model_equality_and_inspect
    a = TornadoAPI::Job.new("id" => "j", "status" => "Pending")
    b = TornadoAPI::Job.new(id: "j", status: "Pending")

    assert_equal a, b
    assert_equal a.hash, b.hash
    refute_equal a, TornadoAPI::Batch.new("id" => "j", "status" => "Pending")
    assert_equal '#<TornadoAPI::Job id="j" status="Pending">', a.inspect
    assert_raises(TypeError) { TornadoAPI::Job.new([]) }
  end

  def test_batch_final_by_status_or_by_counters
    by_status = TornadoAPI::Batch.new("status" => "completed", "total_episodes" => 10, "completed_episodes" => 10)
    by_counters = TornadoAPI::Batch.new("status" => "processing", "total_episodes" => 3, "completed_episodes" => 1,
                                        "failed_episodes" => 1, "skipped_episodes" => 1)
    paused = TornadoAPI::Batch.new("status" => "paused", "total_episodes" => 3, "completed_episodes" => 0)
    empty = TornadoAPI::Batch.new("status" => "processing", "total_episodes" => 0)

    assert_predicate by_status, :final?
    assert_predicate by_counters, :final?
    assert_in_delta 100.0, by_counters.progress_percent
    refute_predicate paused, :final?
    assert_predicate paused, :paused?
    refute_predicate empty, :final?
    assert_in_delta 0.0, empty.progress_percent
  end

  def test_job_creation_without_ids
    assert_empty TornadoAPI::JobCreation.new({}).job_ids
  end

  def test_job_page_is_enumerable
    page = TornadoAPI::JobPage.new("jobs" => [{ "id" => "1" }, { "id" => "2" }], "total" => 2)

    assert_equal %w[1 2], page.map(&:id)
    assert_equal 2, page.count
    assert_empty TornadoAPI::JobPage.new({}).to_a
  end
  def test_job_page_to_h_and_equality
    data = { "jobs" => [{ "id" => "1" }], "total" => 1 }
    page = TornadoAPI::JobPage.new(data)

    assert_equal data, page.to_h
    assert_equal page, TornadoAPI::JobPage.new(data)
    refute_equal page, TornadoAPI::JobPage.new("jobs" => [], "total" => 1)
    assert_equal({ "1" => page.first }, page.to_h { |job| [job.id, job] })
  end
end
