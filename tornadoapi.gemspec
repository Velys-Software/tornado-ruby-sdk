# frozen_string_literal: true

require_relative "lib/tornadoapi/version"

Gem::Specification.new do |spec|
  spec.name = "tornadoapi"
  spec.version = TornadoAPI::VERSION
  spec.authors = ["Tornado API"]
  spec.email = ["support@tornadoapi.io"]

  spec.summary = "Official Ruby client for the Tornado API: YouTube and Spotify downloads delivered to your storage."
  spec.description = <<~DESC.tr("\n", " ").strip
    Ruby SDK for the Tornado API. Send a YouTube video, playlist or channel URL, or a Spotify
    episode or show URL, and the video or audio file is delivered to your own storage
    (S3-compatible, Azure Blob, Google Cloud Storage, Alibaba OSS). Covers job creation,
    polling, bulk submission, batches, metadata, usage and webhook verification.
    Uses only the Ruby standard library (net/http, json).
  DESC
  spec.homepage = "https://tornadoapi.io"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"

  spec.metadata = {
    "homepage_uri" => "https://tornadoapi.io",
    "documentation_uri" => "https://docs.tornadoapi.io",
    "source_code_uri" => "https://github.com/Velys-Software/tornado-ruby-sdk",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE]
  spec.require_paths = ["lib"]
end
