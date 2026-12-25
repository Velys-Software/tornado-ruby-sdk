# frozen_string_literal: true

module TornadoAPI
  # Job status values returned in the `status` field of a job.
  module JobStatus
    PENDING = "Pending"
    PROCESSING = "Processing"
    COMPLETED = "Completed"
    FAILED = "Failed"
    WARNING = "Warning"
    SKIPPED = "Skipped"
    CANCELLED = "Cancelled"
    CANCELLED_BY_ADMIN = "CancelledByAdmin"

    ALL = [PENDING, PROCESSING, COMPLETED, FAILED, WARNING, SKIPPED, CANCELLED, CANCELLED_BY_ADMIN].freeze
    # Statuses after which a job no longer changes.
    FINAL = [COMPLETED, FAILED, WARNING, SKIPPED, CANCELLED, CANCELLED_BY_ADMIN].freeze

    # @return [Boolean] whether `status` is one of the final statuses
    def self.final?(status)
      FINAL.include?(status)
    end
  end

  # Batch status values returned by `GET /batch/{id}`.
  module BatchStatus
    PAUSED = "paused"
    PROCESSING = "processing"
    # All episodes succeeded.
    COMPLETED = "completed"
    # All episodes are done, some failed or were skipped.
    FINISHED = "finished"

    ALL = [PAUSED, PROCESSING, COMPLETED, FINISHED].freeze
    FINAL = [COMPLETED, FINISHED].freeze
  end

  # Details of a typed job outcome (`failure` field). Set only when
  # `failure_kind` is set.
  class Failure < Model
    attribute :kind
    attribute :message
    # Stage that found the failure, for example `precheck`, `destination` or `worker`.
    attribute :detected_by
    attribute :allowed_countries
    attribute :blocked_countries
    attribute :scheduled_start_unix
  end

  # One delivered excerpt of a job submitted with `clips`.
  class ClipFile < Model
    attribute :clip_start
    attribute :clip_end
    attribute :s3_key
    attribute :s3_url
    attribute :file_size
  end

  # Why the file of a `Completed` job does not start at the beginning of the
  # video (`content_notice` field).
  class ContentNotice < Model
    attribute :code
    attribute :message
    # Estimated position in the video, in seconds, at which the file starts.
    attribute :estimated_start_seconds
    attribute :first_served_segment
    # Set only when the source serves just the end of a live replay.
    attribute :delivered_seconds
    attribute :source_duration_seconds
  end

  # A download job, as returned by `GET /jobs/{id}` and in `GET /jobs`.
  #
  # Pending and processing jobs carry only the base fields; the metrics and
  # the echoed request parameters appear once the job is persisted. Absent
  # fields read as `nil`.
  class Job < Model
    attribute :id
    attribute :url
    attribute :status
    attribute :step
    attribute :s3_url
    attribute :s3_key
    attribute :subtitle_url
    attribute :thumbnail_url
    attribute :clip_files, ClipFile, list: true
    attribute :error
    attribute :error_type
    attribute :failure_kind
    attribute :failure, Failure
    attribute :content_notice, ContentNotice
    attribute :reencoding_notice
    attribute :title
    attribute :description
    attribute :release_date
    attribute :folder
    attribute :batch_id
    attribute :requested_quality
    attribute :actual_quality
    attribute :file_size
    attribute :created_at
    attribute :finished_at
    attribute :webhook_status
    attribute :webhook_attempts
    attribute :webhook_last_error
    attribute :download_speed_mbps
    attribute :upload_speed_mbps
    attribute :extract_duration_ms
    attribute :download_duration_ms
    attribute :mux_duration_ms
    attribute :upload_duration_ms
    attribute :total_duration_ms
    attribute :precheck_duration_ms
    attribute :io_wait_ms
    attribute :cpu_wait_ms
    attribute :upload_wait_ms
    attribute :subtitle_duration_ms
    attribute :file_move_ms
    attribute :queue_wait_ms
    attribute :native_video_codec
    attribute :native_audio_codec
    attribute :download_strategy
    attribute :cascade_total_attempts
    attribute :download_retries
    attribute :upload_retries
    # Request parameters echoed back by completed jobs.
    attribute :format
    attribute :video_codec
    attribute :audio_codec
    attribute :audio_bitrate
    attribute :video_quality
    attribute :filename
    attribute :audio_only
    attribute :download_subtitles
    attribute :download_thumbnail
    attribute :quality_preset
    attribute :max_resolution
    attribute :clip_start
    attribute :clip_end
    attribute :live_recording
    attribute :live_from_start
    attribute :max_duration
    attribute :wait_for_video
    attribute :enable_progress_webhook

    def pending?
      status == JobStatus::PENDING
    end

    def processing?
      status == JobStatus::PROCESSING
    end

    def completed?
      status == JobStatus::COMPLETED
    end

    def failed?
      status == JobStatus::FAILED
    end

    def warning?
      status == JobStatus::WARNING
    end

    def skipped?
      status == JobStatus::SKIPPED
    end

    def cancelled?
      status == JobStatus::CANCELLED
    end

    def cancelled_by_admin?
      status == JobStatus::CANCELLED_BY_ADMIN
    end

    # @return [Boolean] whether the job reached a final status
    def final?
      JobStatus.final?(status)
    end
  end

  # One page of `GET /jobs`. Enumerates its jobs.
  class JobPage < Model
    include Enumerable

    attribute :jobs, Job, list: true
    # Total matching jobs before pagination.
    attribute :total
    attribute :limit
    attribute :offset

    def each(&block)
      return enum_for(:each) unless block

      (jobs || []).each(&block)
      self
    end

    # Enumerable#to_h hides Model#to_h; it still answers when a block is given.
    def to_h(&block)
      block ? super : Model.deep_dup(@data)
    end
  end

  # One episode of a Spotify show batch, in the `POST /jobs` response.
  class Episode < Model
    attribute :job_id
    attribute :url
    attribute :title
    attribute :description
    attribute :release_date
  end

  # Response of `POST /jobs`.
  #
  # A single video returns `job_id`. A Spotify show returns `batch_id`,
  # `total_episodes`, `paused`, `episodes` and `episode_jobs`. A YouTube
  # playlist or channel returns `batch_id`, `total_videos` and `video_jobs`
  # (plus `channel_id` and `playlist_id` for a channel).
  class JobCreation < Model
    attribute :job_id
    attribute :batch_id
    attribute :total_episodes
    attribute :paused
    attribute :episodes, Episode, list: true
    attribute :episode_jobs
    attribute :total_videos
    attribute :video_jobs
    attribute :channel_id
    attribute :playlist_id
    # Set when the plan does not include the re-encoding that was asked for.
    attribute :reencoding_notice

    # @return [Boolean] whether the URL expanded into a batch
    def batch?
      !batch_id.nil?
    end

    # @return [Array<String>] the created job IDs, whatever the response shape
    def job_ids
      return [job_id] if job_id

      episode_jobs || video_jobs || []
    end
  end

  # Response of `POST /jobs/bulk`. `batch_id` groups the jobs for reference
  # only: it is not a `GET /batch/{id}` resource.
  class BulkCreation < Model
    attribute :batch_id
    # Jobs accepted; can be lower than the number submitted.
    attribute :total_jobs
    attribute :job_ids
    # Positions in the submitted jobs (from 0) of the items that could not be
    # queued; submit them again. Nil when every item was accepted.
    attribute :rejected_jobs
    attribute :reencoding_notice
  end

  # Response of `DELETE /jobs/{id}`.
  class Cancellation < Model
    attribute :message
    attribute :job_id
    # `cancelled` (was queued) or `cancelling` (in flight; poll the job).
    attribute :status

    def cancelled?
      status == "cancelled"
    end

    def cancelling?
      status == "cancelling"
    end
  end

  # Response of `POST /jobs/{id}/retry`.
  class RetriedJob < Model
    # ID of the new job.
    attribute :job_id
    attribute :original_job_id
    attribute :message
    attribute :reencoding_notice
  end

  # Response of `DELETE /jobs/{id}/file`.
  class FileDeletion < Model
    attribute :message
    attribute :job_id
    # Single-file deletion only.
    attribute :deleted_key
    # Multi-clip deletion only.
    attribute :deleted_files
  end

  # Response of `GET /batch/{id}`.
  class Batch < Model
    attribute :id
    # Original playlist or Spotify show URL.
    attribute :show_url
    attribute :status
    attribute :folder
    attribute :total_episodes
    attribute :completed_episodes
    attribute :failed_episodes
    attribute :skipped_episodes
    attribute :episode_jobs

    def paused?
      status == BatchStatus::PAUSED
    end

    def processing?
      status == BatchStatus::PROCESSING
    end

    def completed?
      status == BatchStatus::COMPLETED
    end

    def finished?
      status == BatchStatus::FINISHED
    end

    # @return [Integer] completed + failed + skipped episodes
    def done_episodes
      completed_episodes.to_i + failed_episodes.to_i + skipped_episodes.to_i
    end

    # Whether every episode is done, by status (`completed`, `finished`) or
    # by counters, as documented for `GET /batch/{id}`.
    def final?
      return true if BatchStatus::FINAL.include?(status)

      total = total_episodes.to_i
      total.positive? && done_episodes >= total
    end

    # @return [Float] (completed + failed + skipped) / total * 100
    def progress_percent
      total = total_episodes.to_i
      return 0.0 unless total.positive?

      done_episodes * 100.0 / total
    end
  end

  # Response of `PATCH /batch/{id}/jobs`. A 200 can carry partial errors.
  class BatchRename < Model
    attribute :updated
    attribute :errors
  end

  # Response of `POST /batch/{id}/start`.
  class BatchStart < Model
    attribute :batch_id
    attribute :started_jobs
    attribute :status
  end

  # Response of `POST /metadata`. Every field can be nil.
  class Metadata < Model
    attribute :title
    attribute :duration
    attribute :width
    attribute :height
    attribute :extractor
    attribute :uploader
    attribute :thumbnail
    attribute :description
    attribute :view_count
    attribute :like_count
    # YYYYMMDD
    attribute :upload_date
    attribute :filesize_approx
  end

  # Response of `POST /is-short`.
  class ShortCheck < Model
    attribute :is_short
    # `short`, `video` or `live`.
    attribute :video_type
    attribute :width
    attribute :height
    attribute :aspect_ratio
    attribute :duration_seconds

    def short?
      is_short == true
    end

    def live?
      video_type == "live"
    end
  end

  # Response of `GET /spotify/show/{id}/hasVideo`.
  class SpotifyShowVideo < Model
    attribute :show_id
    attribute :has_video
    attribute :episodes_scanned
    attribute :total_episodes
    attribute :determinate
    attribute :cached

    def has_video?
      has_video == true
    end

    def determinate?
      determinate == true
    end

    def cached?
      cached == true
    end
  end

  # Response of `GET /usage`. Field presence follows the key configuration.
  class Usage < Model
    attribute :client_name
    attribute :usage_count
    attribute :storage_usage_gb
    attribute :storage_reserved_gb
    attribute :storage_effective_usage_gb
    attribute :billing_period_start
    attribute :billing_period_end
    attribute :current_period_usage_gb
    attribute :billing_error
    attribute :storage_limit_gb
    attribute :storage_limit_bytes
    attribute :storage_remaining_gb
    attribute :max_resolution_limit
    attribute :max_duration_limit_seconds
    attribute :max_filesize_limit_bytes
    attribute :max_filesize_limit_mb
    # Marketplace responses only.
    attribute :note
  end
end
