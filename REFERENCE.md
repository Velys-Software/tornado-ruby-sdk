# Tornado Ruby SDK reference

Describes version 0.1.1 of the SDK.

This page lists the main types and methods of the SDK. For a guided introduction, read the [README](README.md). For the meaning of every API field, read the [API documentation](https://docs.tornadoapi.io).

## Contents

- [Installation](#installation)
- [Client and options](#client-and-options)
- [Methods](#methods)
- [Job options](#job-options)
- [Job fields](#job-fields)
- [Waiting for completion](#waiting-for-completion)
- [Bulk requests and batches](#bulk-requests-and-batches)
- [Errors](#errors)
- [Retries and timeouts](#retries-and-timeouts)
- [Webhooks](#webhooks)
- [Examples](#examples)
- [Development and tests](#development-and-tests)
- [Publishing](#publishing)

## Installation

In your `Gemfile`:

```ruby
gem "tornadoapi", git: "https://github.com/Velys-Software/tornado-ruby-sdk", tag: "v0.1.1"
```

- Loaded with `require "tornadoapi"`, module `TornadoAPI`, version 0.1.1.
- Ruby 3.0 or later. Standard library only.

## Client and options

```ruby
require "tornadoapi"

client = TornadoAPI::Client.new
```

| Keyword | Default | Meaning |
|---|---|---|
| `api_key` | `TORNADO_API_KEY` environment variable | API key, sent in the `x-api-key` header |
| `base_url` | `https://api.tornadoapi.io` | API base URL |
| `timeout` | `30` | Read and write timeout of one attempt, in seconds |
| `open_timeout` | `10` | Timeout of the connection, in seconds |
| `max_retries` | `3` | Extra attempts after the first one |
| `initial_retry_delay` | `0.5` | First wait, in seconds |
| `max_retry_delay` | `60` | Longest wait, in seconds |
| `retry_non_idempotent` | `false` | Also retry creation calls after an ambiguous failure |
| `logger` | `nil` | A `Logger`; receives one line per request and per retry |

Each request opens a new connection. The `https_proxy`, `http_proxy` and `no_proxy` environment variables are honored. A proxy is `http://[user:password@]host:port`, or the same without `http://`; any other value is ignored with a warning.

## Methods

| Method | Route | Returns |
|---|---|---|
| `create_job(url, timeout: nil, **options)` | `POST /jobs` | `JobCreation` |
| `job(id)` | `GET /jobs/{id}` | `Job` |
| `jobs(limit: nil, offset: nil, status: nil)` | `GET /jobs` | `JobPage` |
| `each_job(status: nil, page_size: 100) { \|job\| }` | `GET /jobs`, page after page | `nil`, or an `Enumerator` without a block |
| `cancel_job(id)` | `DELETE /jobs/{id}` | `Cancellation` |
| `retry_job(id)` | `POST /jobs/{id}/retry` | `RetriedJob` |
| `delete_job_file(id, storage: nil)` | `DELETE /jobs/{id}/file` | `FileDeletion` |
| `wait_for_job(id, timeout: 600, interval: 3) { \|job\| }` | polls `GET /jobs/{id}` | `Job` |
| `create_bulk_jobs(items, **options)` | `POST /jobs/bulk` | `BulkCreation` |
| `batch(id)` | `GET /batch/{id}` | `Batch` |
| `rename_batch_jobs(id, renames)` | `PATCH /batch/{id}/jobs` | `BatchRename` |
| `start_batch(id)` | `POST /batch/{id}/start` | `BatchStart` |
| `wait_for_batch(id, timeout: 3600, interval: 10) { \|batch\| }` | polls `GET /batch/{id}` | `Batch` |
| `metadata(url)` | `POST /metadata` | `Metadata` |
| `is_short(url)` | `POST /is-short` | `ShortCheck` |
| `spotify_show_has_video(show_id)` | `GET /spotify/show/{id}/hasVideo` | `SpotifyShowVideo` |
| `usage` | `GET /usage` | `Usage` |

Results have one reader per documented field. `result["field"]` reads any field of the response, `key?` tests its presence, and `to_h` returns the hash. `JobPage` is `Enumerable`.

`JobCreation#batch?` tells whether the URL created a batch. `job_ids` lists every job in both cases. Jobs created during `each_job` shift the pages, but a job read twice is yielded once. With `status:`, every page is read before the first job is yielded, so the block can cancel or retry the jobs it receives.

The SDK does not manage account settings (saved destinations, notifications); use the dashboard.

## Job options

Pass these as keywords. An unknown option raises `ArgumentError` before any request.

| Option | API field | Bulk | Meaning |
|---|---|---|---|
| `format` | `format` | yes | Output container: `mp4`, `mkv`, `webm`, `mov`, `m4a`, `mp3`, `ogg`, `opus` |
| `video_codec` | `video_codec` | yes | `copy`, `h264`, `h265`, `hevc`, `vp9`, `vp8` |
| `audio_codec` | `audio_codec` | yes | `copy`, `aac`, `opus`, `mp3`, `vorbis` |
| `audio_bitrate` | `audio_bitrate` | yes | Audio bitrate, for example `192k` |
| `video_quality` | `video_quality` | yes | CRF value, 0 to 51 (lower is better); used only when the video codec is not `copy` |
| `quality_preset` | `quality_preset` | yes | `highest`, `high`, `medium`, `low`, `lowest` |
| `max_resolution` | `max_resolution` | yes | `best`, `2160`, `1440`, `1080`, `720`, `480`, `360`, `240`, `144`, `lowest` |
| `filename` | `filename` | per item | Output file name; for bulk, set it on each item |
| `folder` | `folder` | yes | Folder prefix of the delivered file |
| `audio_only` | `audio_only` | yes | Deliver audio only; set the format explicitly |
| `download_subtitles` | `download_subtitles` | yes | Also deliver subtitles |
| `download_thumbnail` | `download_thumbnail` | yes | Also deliver the thumbnail. Do not rely on it for YouTube: the job can complete without one |
| `clip_start` | `clip_start` | yes | Start of a single clip, for example `00:01:30` |
| `clip_end` | `clip_end` | yes | End of a single clip |
| `clips` | `clips` | no | Several clips (1 to 100) from one source; cannot be combined with the single clip fields |
| `live_recording` | `live_recording` | yes | Record a live stream |
| `live_from_start` | `live_from_start` | yes | Record the live stream from its beginning |
| `max_duration` | `max_duration` | yes | Maximum recording time of a live stream, in seconds. On-demand videos are delivered, and billed, in full |
| `wait_for_video` | `wait_for_video` | yes | Wait for a scheduled stream |
| `webhook_url` | `webhook_url` | yes | URL that receives the job notifications |
| `enable_progress_webhook` | `enable_progress_webhook` | no | Also send `progress` notifications |
| `storage` | `storage` | no | Destination credentials for this job only |
| `storage_provider` | `storage_provider` | no | Use a destination saved on your account; exclusive with inline storage |
| `paused` | `paused` | no | Create a Spotify show batch without starting it |
| `cookies` | `cookies` | no | Cookies used for this job, treated as a secret |

`clips` is an array of `{ clip_start:, clip_end: }` hashes. `storage` is a hash or an object built with:

- `TornadoAPI::Storage.s3(endpoint:, bucket:, region:, access_key:, secret_key:)`
- `TornadoAPI::Storage.blob(account_name:, container:, account_key: nil, sas_token: nil)`
- `TornadoAPI::Storage.gcs(project_id:, bucket:, service_account_json:)`
- `TornadoAPI::Storage.oss(endpoint:, bucket:, access_key_id:, access_key_secret:)`

Each also accepts `folder_prefix:` and `base_folder:`.

## Job fields

The main readers of `Job` are:

| Field | Meaning |
|---|---|
| `id` | Job ID |
| `status` | Current status, see [Waiting for completion](#waiting-for-completion) |
| `step` | Processing step while the job runs |
| `s3_url` | Delivery URL of the main file; use it unchanged, query string included. Filled by `job` and `wait_for_job`, empty in `jobs` |
| `s3_key` | Storage key of the main file. Filled by `jobs` only, empty after `job` and `wait_for_job` |
| `subtitle_url` | Delivery URL of the subtitles |
| `thumbnail_url` | Delivery URL of the thumbnail |
| `clip_files` | One entry per clip, in request order |
| `content_notice` | Set on a full-video job whose file starts later than the video, because the first part of a live replay could not be retrieved |
| `reencoding_notice` | Set when the file was delivered without the conversion asked for |
| `file_size` | Size of the delivered file, in bytes |
| `error` | Human-readable reason; the text can change |
| `error_type` | `error` or `warning` |
| `failure_kind` | Stable reason code, for example `private` or `geo_blocked` |
| `failure` | Details of the typed failure |
| `title` | Title of the source |
| `batch_id` | Parent batch, if any |
| `requested_quality` | Quality requested |
| `actual_quality` | Quality delivered |
| `created_at` | Creation time (Unix milliseconds) |
| `finished_at` | End time (Unix milliseconds) |
| `webhook_status` | State of the notification delivery |

`Job` also carries timing measurements and the options sent at creation. Predicates: `pending?`, `processing?`, `completed?`, `failed?`, `warning?`, `skipped?`, `cancelled?`, `cancelled_by_admin?` and `final?`.

## Waiting for completion

`wait_for_job` and `wait_for_batch` poll until `final?` is true, then return the object. A failed job is returned, not raised: check its status. An optional block receives each state read.

| Status | Final | Meaning |
|---|---|---|
| `Pending` | no | Queued |
| `Processing` | no | In progress |
| `Completed` | yes | The file was delivered |
| `Failed` | yes | Technical failure, destination refusal or account refusal |
| `Warning` | yes | The content cannot be delivered (private, geo-blocked, and so on) |
| `Skipped` | yes | The job was skipped |
| `Cancelled` | yes | Cancelled through the API |
| `CancelledByAdmin` | yes | Cancelled by Tornado |

| Method | `timeout` | `interval` |
|---|---|---|
| `wait_for_job` | 600 seconds | 3 seconds |
| `wait_for_batch` | 3600 seconds | 10 seconds |

When the time is over, `WaitTimeoutError` is raised, with `resource_id`, `timeout` and `last`, the last state read, or `nil` if no read succeeded. The limit also cuts a read in progress and its retries, within half a second; `cause` is then the error of that read.

## Bulk requests and batches

A bulk request and a batch are different things:

- A **bulk request** submits 1 to 100 URLs that share the same options. Its `batch_id` groups the jobs, but it cannot be read with `GET /batch/{id}`: follow each returned job ID. The API can accept only part of the list: compare the returned total with the number of URLs you sent. `rejected_jobs` then gives the positions, from 0, of the items to submit again. It is `nil` when every item was accepted.
- A **batch** is created by the API when the URL of a job is a playlist, a channel or a Spotify show. It has its own status and counters. A video link that also names a playlist (`watch?v=…&list=PL…`) counts as a playlist: every video is downloaded, and each one is billed.

| Batch status | Meaning |
|---|---|
| `paused` | Created with the paused option, not started |
| `processing` | Children are running |
| `completed` | Every child succeeded |
| `finished` | Every child is done, some failed or were skipped |

Each item given to `create_bulk_jobs` is a URL string or a `{ url:, filename: }` hash.

`Batch#final?` is true when the status is `completed` or `finished`, or when every episode is done. `done_episodes` and `progress_percent` give the progress. `rename_batch_jobs` takes a hash that maps each job ID to its new file name, or an array of `{ job_id:, filename: }`, and works on a paused batch only.

## Errors

All classes are in the `TornadoAPI` module and derive from `TornadoAPI::Error`.

| Class | Raised for |
|---|---|
| `APIError` | HTTP error, base of the HTTP classes |
| `ClientError` | 4xx, base of the eight classes below, down to `RateLimitError` |
| `BadRequestError` | 400 |
| `AuthenticationError` | 401 |
| `PermissionDeniedError` | 403 |
| `NotFoundError` | 404 |
| `ConflictError` | 409 |
| `PayloadTooLargeError` | 413 |
| `UnprocessableEntityError` | 422 |
| `RateLimitError` | 429 |
| `ServerError` | 5xx |
| `ConnectionError` | No complete HTTP response |
| `RequestTimeoutError` | Timeout; derives from `ConnectionError` |
| `InvalidResponseError` | A success response is not a JSON object |
| `WaitTimeoutError` | A wait reached its limit |
| `WebhookVerificationError` | Invalid webhook key, header or body |

`APIError` has `status`, `code`, `error_message`, `body`, `headers` and `retry_after`. Invalid arguments raise the standard `ArgumentError`.

Branch on the status and on the failure kind, not on the text of the error.

## Retries and timeouts

| Situation | Reads and repeatable calls | `create_job`, `create_bulk_jobs`, `retry_job` |
|---|---|---|
| 429 | retried | retried |
| 5xx | retried | not retried, unless the option is on |
| Failure during the request | retried | not retried, unless the option is on |
| Request not sent | retried | retried |

The option is `retry_non_idempotent`. Turning it on can create a job twice.

Once a success status has arrived for a creation, nothing is sent again, even with the option on and even if the rest of the answer is cut. The error says that the ID was lost: find the job with `jobs`.

When the answer to `cancel_job` or `delete_job_file` is lost, the next attempt can get a 400 because the first one worked. `cancel_job` then reads the job once and succeeds if it is `Cancelled`. `delete_job_file` raises the first failure, not the misleading 400.

The wait doubles at each attempt, with random jitter between 50% and 100%. When the API gives a delay (`Retry-After` in seconds or as a date, or `retry_after` in the body), the client uses it. A delay above `max_retry_delay` is not waited: the error is raised at once.

Redirects are not followed.

**Before you submit again after an error:** an error without a response does not prove that nothing was created. The API can keep creating jobs, for example for a long channel, after the client gave up. Look at `jobs` first, because a second submission is downloaded and billed too. The jobs of a batch carry its batch ID.

**Large playlists, channels and shows** can take minutes to list, and the API answers only once the list is complete. Pass a longer limit to that call: `create_job(url, timeout: 120)`. Beyond about 2 minutes, a gateway can answer 5xx while the batch is still being created.

The end of a wait does not stop the job: it continues on the server. [Cancelling a job](https://docs.tornadoapi.io/api-reference/jobs/cancel) while it downloads is billed for the data already downloaded.

## Webhooks

Tornado has two families of notifications. Endpoints created for an organization in the dashboard use one of two modes, chosen there: a shared key in the `X-Tornado-Webhook-Key` header, or an HMAC signature in `X-Tornado-Signature`. In signature mode the shared key is not sent, so check the mode of your endpoint first. Notifications sent to the `webhook_url` of a job can carry an `X-Tornado-Signature` header of the form `t=<unix-seconds>,v1=<hex-hmac>` when signing is enabled for your key.

| Family | Event | Sent when |
|---|---|---|
| Job (`type`) | `job_processing` | The job started |
| Job | `job_completed` | The file was delivered |
| Job | `job_failed` | The job ended as `Failed` |
| Job | `job_warning` | The job ended as `Warning` |
| Job | `job_skipped` | The job ended as `Skipped` |
| Job | `progress` | The stage changed, only with the progress option |
| Job | `batch_completed` | Every child of a batch is done |
| Organization (`event`) | `job.completed` | A job completed |
| Organization | `job.failed` | A job failed or ended with a warning |

| Method of `TornadoAPI::Webhook` | Role |
|---|---|
| `valid_key?(received_key, expected_key)` | Compares the shared key in constant time; returns a boolean |
| `verify_key!(received_key, expected_key)` | Same check; raises `WebhookVerificationError` |
| `parse_signature_header(header)` | Returns an object with `timestamp`, `signatures` and `time` |
| `verify_timestamp!(signature, tolerance: 300, now: Time.now)` | Checks the age of the timestamp |
| `parse_event(payload)` | Decodes an event; `name` works for both families, `organization_event?` tells which one |
| `verify_and_parse(payload, received_key:, expected_key:)` | Checks the key, then decodes |

Constants: `KEY_HEADER` and `SIGNATURE_HEADER`, and their Rack forms `RACK_KEY_HEADER` and `RACK_SIGNATURE_HEADER`.

The SDK parses the signature header but does not compute the HMAC. Compute it on the raw body as described by the signing contract of your key.

Deliveries can be repeated. Deduplicate job events by event type and job ID (batch ID for `batch_completed`), and organization events by `delivery_id`. Answer with a 2xx status quickly and do long work in the background.

## Examples

Create a job and wait for it:

```ruby
require "tornadoapi"

client = TornadoAPI::Client.new
created = client.create_job("https://www.youtube.com/watch?v=VIDEO_ID", format: "mp4", max_resolution: "1080")

unless created.batch?
  begin
    job = client.wait_for_job(created.job_id, timeout: 900) { |state| puts state.step }
    puts job.completed? ? job.s3_url : "#{job.status}: #{job.error}"
  rescue TornadoAPI::WaitTimeoutError => e
    puts "still #{e.last&.status}"
  end
end
```

Submit several URLs:

```ruby
items = ["https://www.youtube.com/watch?v=VIDEO_ID", { url: "https://www.youtube.com/watch?v=VIDEO_ID_2", filename: "second" }]
bulk = client.create_bulk_jobs(items, folder: "my-folder")
puts bulk.job_ids
again = items.values_at(*bulk.rejected_jobs) # submit these again
```

Read every failed job:

```ruby
client.each_job(status: "failed") { |job| puts "#{job.id} #{job.failure_kind}" }
```

Verify an organization webhook in a Rack application (endpoint in shared key mode):

```ruby
app = lambda do |env|
  event = TornadoAPI::Webhook.verify_and_parse(
    env["rack.input"].read,
    received_key: env[TornadoAPI::Webhook::RACK_KEY_HEADER],
    expected_key: ENV.fetch("TORNADO_WEBHOOK_KEY")
  )
  puts event.name
  [200, {}, []]
rescue TornadoAPI::WebhookVerificationError
  [401, {}, []]
end
```

## Development and tests

```bash
bundle install
bundle exec rake test
```

Tests use `minitest` and a local HTTP server; they never call the real API. GitHub Actions runs them on Ruby 3.0 to 4.0.

| File | Content |
|---|---|
| `lib/tornadoapi/client.rb` | `Client`, transport, retries, waits |
| `lib/tornadoapi/model.rb`, `lib/tornadoapi/models.rb` | Base class and response objects |
| `lib/tornadoapi/storage.rb` | Inline storage |
| `lib/tornadoapi/errors.rb` | Errors |
| `lib/tornadoapi/webhook.rb` | Webhook helpers |
| `lib/tornadoapi/version.rb` | Version |

## Publishing

The SDK is distributed by Git tags, such as `v0.1.1`. Change `lib/tornadoapi/version.rb`, run the tests, then create the tag. `tornadoapi.gemspec` allows building a gem. The repository contains no release automation.
