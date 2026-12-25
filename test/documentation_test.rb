# frozen_string_literal: true

require_relative "test_helper"

class DocumentationTest < Minitest::Test
  README = File.read(File.expand_path("../README.md", __dir__), encoding: "UTF-8")
  # Fields of the public API reference, a fixture shared by the Tornado SDKs.
  FIELDS = JSON.parse(File.read(File.expand_path("documented_fields.json", __dir__), encoding: "UTF-8"))
  MODELS = {
    "job" => [TornadoAPI::Job],
    "job_list" => [TornadoAPI::JobPage, TornadoAPI::Job],
    "create" => [TornadoAPI::JobCreation],
    "bulk" => [TornadoAPI::BulkCreation],
    "retry" => [TornadoAPI::RetriedJob],
    "batch" => [TornadoAPI::Batch],
    "cancel" => [TornadoAPI::Cancellation]
  }.freeze

  def test_every_documented_field_has_a_reader
    assert_equal MODELS.keys.sort, (FIELDS.keys - ["source"]).sort
    missing = MODELS.to_h do |name, models|
      [name, FIELDS.fetch(name) - models.flat_map(&:attribute_names).map(&:to_s)]
    end

    assert_empty(missing.reject { |_, fields| fields.empty? })
  end

  def test_every_version_in_the_readme_is_the_current_one
    versions = README.scan(/\d+\.\d+\.\d+/)

    refute_empty versions
    assert_equal [TornadoAPI::VERSION], versions.uniq
  end
end
