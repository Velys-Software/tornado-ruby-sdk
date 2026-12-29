# Tornado API Ruby SDK

Every method, option and default: [REFERENCE.md](https://github.com/Velys-Software/tornado-ruby-sdk/blob/main/REFERENCE.md).

Official Ruby client for the [Tornado API](https://tornadoapi.io). Send a YouTube or Spotify URL; Tornado delivers the video or audio file to your own storage.

- Product page: https://tornadoapi.io/youtube-downloader-api
- API documentation: https://docs.tornadoapi.io

The SDK covers job creation, status, polling, bulk submission, playlist and show batches, cancellation, retries, metadata, usage and webhook verification. It uses only the Ruby standard library (`net/http`, `json`, `openssl`).

## Installation

Requires Ruby 3.0 or later. Install from GitHub with Bundler, in your `Gemfile`:

```ruby
gem "tornadoapi", git: "https://github.com/Velys-Software/tornado-ruby-sdk", tag: "v0.1.1"
```

Then run `bundle install`. Without Bundler, build the gem from source:

```bash
git clone --branch v0.1.1 https://github.com/Velys-Software/tornado-ruby-sdk.git
cd tornado-ruby-sdk
gem build tornadoapi.gemspec
gem install ./tornadoapi-0.1.1.gem
```

Registry package coming soon.

## Quick start

```ruby
require "tornadoapi"

client = TornadoAPI::Client.new(api_key: ENV.fetch("TORNADO_API_KEY"))

created = client.create_job("https://www.youtube.com/watch?v=VIDEO_ID", max_resolution: "1080")
job = client.wait_for_job(created.job_id, timeout: 600)

puts job.completed? ? job.s3_url : "#{job.status}: #{job.error}"
```

`api_key:` defaults to the `TORNADO_API_KEY` environment variable. The key is sent in the `x-api-key` header and never appears in `inspect`, error messages or logs.

## Waiting for a job

`wait_for_job` polls `GET /jobs/{id}` until the job reaches a final status (`Completed`, `Failed`, `Warning`, `Skipped`, `Cancelled`, `CancelledByAdmin`) and returns it. A failed job is returned, not raised: branch on its status. The block receives every state read.

```ruby
begin
  job = client.wait_for_job(job_id, timeout: 1800, interval: 5) do |current|
    puts "#{current.status} (#{current.step})"
  end
rescue TornadoAPI::WaitTimeoutError => e
  # The job keeps running on the API side; poll it again later.
  puts "Still #{e.last&.status || "unknown"} after #{e.timeout} s"
  raise
end

case job.status
when TornadoAPI::JobStatus::COMPLETED
  puts "Delivered: #{job.s3_url} (#{job.file_size} bytes, #{job.actual_quality})"
  # Set when the file does not start at the beginning of the video.
  puts job.content_notice.message if job.content_notice
when TornadoAPI::JobStatus::WARNING
  # Content verdict: private, geo_blocked, age_restricted, live_upcoming...
  puts "Not downloadable: #{job.failure_kind || job.error}"
when TornadoAPI::JobStatus::FAILED
  client.retry_job(job.id) unless job.failure_kind.to_s.start_with?("destination_")
end
```

Defaults: `timeout: 600` seconds, `interval: 3` seconds. `wait_for_batch(batch_id, timeout:, interval:)` does the same for the batches returned by `create_job`. `timeout` also cuts a read in progress and its retries, within half a second; the `cause` of `WaitTimeoutError` is then the error of the last read, and `last` is `nil` if no read succeeded.

## Creating jobs

`create_job(url, **options)` accepts the options documented for `POST /jobs`. Options left `nil` are not sent; an unknown option raises `ArgumentError` before any request.

```ruby
client.create_job(
  "https://www.youtube.com/watch?v=VIDEO_ID",
  format: "mp4",
  max_resolution: "720",
  clip_start: "00:01:30",
  clip_end: "00:03:00",
  folder: "clips",
  filename: "intro",
  webhook_url: "https://example.com/webhooks/tornado"
)

# Several excerpts from one source download
client.create_job(url, clips: [{ clip_start: "0:10", clip_end: "0:40" }, { clip_start: "2:00", clip_end: "2:30" }])

# Audio only
client.create_job(url, audio_only: true, format: "mp3", audio_bitrate: "320k")

# One of your saved destinations, or inline credentials
client.create_job(url, storage_provider: "gcs")
client.create_job(url, storage: TornadoAPI::Storage.s3(
  endpoint: "https://s3.us-east-1.amazonaws.com", bucket: "my-videos", region: "us-east-1",
  access_key: ENV["AWS_ACCESS_KEY_ID"], secret_key: ENV["AWS_SECRET_ACCESS_KEY"]
))
```

Supported options: `format`, `video_codec`, `audio_codec`, `audio_bitrate`, `video_quality`, `filename`, `folder`, `webhook_url`, `audio_only`, `download_subtitles`, `download_thumbnail`, `quality_preset`, `max_resolution`, `clip_start`, `clip_end`, `clips`, `live_recording`, `live_from_start`, `max_duration`, `wait_for_video`, `enable_progress_webhook`, `storage`, `storage_provider`, `paused`, `cookies`. See the [Create Job reference](https://docs.tornadoapi.io/api-reference/jobs/create) for their values.

`TornadoAPI::Storage` has `s3`, `blob`, `gcs` and `oss` builders; its `inspect` masks the secrets.

### Playlists, channels and Spotify shows

A URL with a genuine YouTube playlist ID (`list=PL...`, `UU...`, `OL...`), a YouTube channel URL or a Spotify show URL creates a batch with one job per video or episode. Check the URL before sending it.

```ruby
created = client.create_job("https://open.spotify.com/show/7iQXmUT7XGuZSzAMjoNWlX", paused: true)
if created.batch?
  client.rename_batch_jobs(created.batch_id, created.episodes.to_h { |e| [e.job_id, e.title] })
  client.start_batch(created.batch_id)
  batch = client.wait_for_batch(created.batch_id, timeout: 7200)
  puts "#{batch.completed_episodes}/#{batch.total_episodes} delivered"
end
```

`created.job_ids` returns the created job IDs whatever the response shape.

Listing a large playlist, channel or show can take minutes, longer than the default `timeout` of the client. Give that call more time with its own `timeout:` (seconds). Beyond about 2 minutes, a gateway can answer `5xx` while the batch is still created. After a timeout or a `5xx`, wait a few minutes and look for the batch before sending the URL again, otherwise the same videos are downloaded and billed twice:

```ruby
channel_url = "https://www.youtube.com/@CHANNEL"
started_at = Time.now.to_i * 1000

begin
  batch_id = client.create_job(channel_url, timeout: 120).batch_id
rescue TornadoAPI::ConnectionError, TornadoAPI::ServerError, TornadoAPI::InvalidResponseError
  sleep 300
  recent = client.jobs(limit: 100).select { |job| job.created_at >= started_at }.map(&:batch_id).compact.uniq
  # A bulk batch_id is not a readable batch.
  batch_id = recent.find do |id|
    client.batch(id).show_url == channel_url
  rescue TornadoAPI::NotFoundError
    false
  end
  raise unless batch_id
end
```

### Bulk submission

Up to 100 jobs in one request, with shared options:

```ruby
items = ["https://www.youtube.com/watch?v=VIDEO_ID_2",
         { url: "https://www.youtube.com/watch?v=VIDEO_ID_3", filename: "second" }]
options = { folder: "webinars", format: "mp4", max_resolution: "1080" }

result = client.create_bulk_jobs(items, **options)
result.job_ids.each { |id| puts client.job(id).status }
```

`result.rejected_jobs` lists the positions (from 0) of the items that could not be queued, `nil` when all were accepted. Send those items again:

```ruby
rejected = items.values_at(*result.rejected_jobs)
result = client.create_bulk_jobs(rejected, **options) unless rejected.empty?
```

The bulk `batch_id` is a reference only; follow each job with `job(id)` or `wait_for_job(id)`.

## Other calls

```ruby
client.job(job_id)                           # GET /jobs/{id}
client.jobs(limit: 50, offset: 0, status: :failed)  # one page, newest first
client.each_job(status: :completed) { |job| puts job.id }  # every page
client.cancel_job(job_id)                    # status "cancelled" or "cancelling"
client.retry_job(job_id)                     # new job from a Failed, Warning or Cancelled one
client.delete_job_file(job_id)               # pass storage: for inline-storage jobs
client.batch(batch_id)
client.metadata("https://www.youtube.com/watch?v=VIDEO_ID")
client.is_short("https://www.youtube.com/shorts/SHORT_ID")
client.spotify_show_has_video("11VjrLJfoiNvgjjqov4RWh")
client.usage
```

With `status:`, `each_job` reads every page before yielding the first job, so the block can change the status of the jobs it receives (cancel every pending job, retry every failed one). A job that changes status while the pages are being read can be missed: after cancelling, list again to check. Without `status:`, pages are read as needed.

Responses are objects with one reader per documented field (`job.status`, `usage.storage_usage_gb`...). Fields added to the API later stay readable with `job["field"]`, and `to_h` returns the JSON object.

## Errors

Every error inherits from `TornadoAPI::Error`.

| Class | When |
|-------|------|
| `BadRequestError` | 400 |
| `AuthenticationError` | 401 |
| `PermissionDeniedError` | 403 (trial expired, key or budget paused, quota, Cloudflare `error code: 1010`) |
| `NotFoundError` | 404 |
| `ConflictError` | 409 |
| `PayloadTooLargeError` | 413 |
| `UnprocessableEntityError` | 422 |
| `RateLimitError` | 429 |
| `ClientError` | other 4xx, parent of the classes above |
| `ServerError` | 5xx |
| `ConnectionError` | DNS, refused or reset connection, TLS |
| `RequestTimeoutError` | connect, write or read timeout (a `ConnectionError`) |
| `InvalidResponseError` | 2xx response that is not a JSON object |
| `WaitTimeoutError` | `wait_for_job` / `wait_for_batch` deadline |

API errors expose `status`, `code` (the `error` field, verbatim: a stable code such as `budget_paused` or a sentence), `error_message`, `body`, `headers` and `retry_after`.

```ruby
begin
  client.create_job(url)
rescue TornadoAPI::PermissionDeniedError => e
  warn "Refused: #{e.code} - #{e.error_message}"
rescue TornadoAPI::RateLimitError => e
  warn "Retry in #{e.retry_after} s"
end
```

## Retries and timeouts

```ruby
require "logger" # with Bundler on Ruby 4.0 or later, add gem "logger" to your Gemfile

client = TornadoAPI::Client.new(
  api_key: ENV.fetch("TORNADO_API_KEY"),
  timeout: 30,              # seconds to send the request and for each read of the response
  open_timeout: 10,         # seconds to connect
  max_retries: 3,           # retries after the first attempt
  initial_retry_delay: 0.5, # doubled at each retry, with jitter
  max_retry_delay: 60,      # longest wait; a longer Retry-After raises at once
  retry_non_idempotent: false,
  logger: Logger.new($stderr)
)
```

- `429` is retried on every call. The wait follows `Retry-After` (header, else the `retry_after` JSON field), otherwise an exponential backoff.
- `5xx` responses and connections lost mid-request are retried for reads and for calls that are safe to repeat (status, list, cancel, file deletion, batch rename and start, metadata, usage).
- `create_job`, `create_bulk_jobs` and `retry_job` are not retried after a `5xx` or a connection lost mid-request, because the job may already exist and the API documents no idempotency key. Set `retry_non_idempotent: true` to retry them anyway. A connection that could not be opened is always retried.
- Once the API has confirmed a creation with a `2xx` status, it is never sent again: if the response is then lost, the error says that the job was created but its ID was lost. Look for it with `jobs`.
- When the answer to `cancel_job` is lost and the next attempt gets a `400`, the job is read: if it is `Cancelled`, the call succeeds. In the same case `delete_job_file` raises the first failure, not the `400`.

The `https_proxy`, `http_proxy` and `no_proxy` environment variables are honored. A proxy is `http://[user:password@]host:port`, or the same without `http://`; percent-encode special characters of the credentials. Any other value is ignored with a warning, in the logger or on stderr.

The logger receives the method, path, status and duration of each request, each retry and the warnings. Headers and bodies are never logged.

## Webhooks

Organization endpoints created in the dashboard with **Simple key** verification send the key in the `X-Tornado-Webhook-Key` header. Compare it in constant time, then parse the body. A Rack endpoint:

```ruby
# config.ru
require "tornadoapi"

WEBHOOK_KEY = ENV.fetch("TORNADO_WEBHOOK_KEY")

run lambda { |env|
  received = env[TornadoAPI::Webhook::RACK_KEY_HEADER] # X-Tornado-Webhook-Key
  next [401, {}, []] unless TornadoAPI::Webhook.valid_key?(received, WEBHOOK_KEY)

  event = TornadoAPI::Webhook.parse_event(env["rack.input"].read)
  # Deduplicate on event.delivery_id before acting; job fields are in event.data.
  puts "#{event.name} #{event.data['job_id']}"
  [200, { "content-type" => "text/plain" }, ["ok"]]
}
```

Per-job callbacks (`webhook_url`) use `type` (`job_completed`, `job_failed`, `job_warning`, `job_skipped`, `batch_completed`, `progress`, `job_processing`) with the job fields at the top level: `event.type`, `event.job_id`, `event.s3_url`, `event.failure_kind`...

When signing is enabled, callbacks carry `X-Tornado-Signature: t=<unix-seconds>,v1=<hex>`. `TornadoAPI::Webhook.parse_signature_header` parses it and `TornadoAPI::Webhook.verify_timestamp!(signature, tolerance: 300)` rejects old timestamps. The public documentation does not specify the hash function or the signed string, so this version does not compute the HMAC; verify it with the signing contract of your webhook family.

## Development

```bash
bundle install   # or: gem install minitest rake
rake test
```

The tests run against a local HTTP server; they never call the real API.

## Content and rights

Only submit content you own, have licensed, or are otherwise authorized to use. A public URL does not grant the right to copy or reuse its content. Use of the API is subject to the [Terms of Service](https://tornadoapi.io/terms) and the [Acceptable Use Policy](https://tornadoapi.io/acceptable-use). Rights holders can report content at [tornadoapi.io/notice-and-takedown](https://tornadoapi.io/notice-and-takedown).

## License

MIT, see [LICENSE](LICENSE).
