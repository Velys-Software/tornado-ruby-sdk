# frozen_string_literal: true

require "json"

module TornadoAPI
  # Inline storage credentials, sent in the `storage` field of `POST /jobs`
  # and in the body of `DELETE /jobs/{id}/file`.
  #
  # Build one with a provider method; {#inspect} masks the secrets.
  #
  # @example
  #   storage = TornadoAPI::Storage.s3(
  #     endpoint: "https://s3.us-east-1.amazonaws.com",
  #     bucket: "my-videos", region: "us-east-1",
  #     access_key: ENV["AWS_ACCESS_KEY_ID"], secret_key: ENV["AWS_SECRET_ACCESS_KEY"]
  #   )
  class Storage
    SECRET_FIELDS = %w[
      access_key secret_key account_key sas_token
      service_account_json access_key_id access_key_secret
    ].freeze
    private_constant :SECRET_FIELDS

    # S3 or S3-compatible storage (AWS S3, Cloudflare R2, MinIO...).
    def self.s3(endpoint:, bucket:, region:, access_key:, secret_key:, folder_prefix: nil, base_folder: nil)
      new("s3", endpoint: endpoint, bucket: bucket, region: region,
                access_key: access_key, secret_key: secret_key,
                folder_prefix: folder_prefix, base_folder: base_folder)
    end

    # Azure Blob Storage. Give at least one of `account_key` or `sas_token`.
    def self.blob(account_name:, container:, account_key: nil, sas_token: nil, folder_prefix: nil, base_folder: nil)
      if account_key.nil? && sas_token.nil?
        raise ArgumentError, "Azure Blob storage needs account_key or sas_token"
      end

      new("blob", account_name: account_name, container: container,
                  account_key: account_key, sas_token: sas_token,
                  folder_prefix: folder_prefix, base_folder: base_folder)
    end

    # Google Cloud Storage. `service_account_json` is the key file content,
    # as a String or a Hash.
    def self.gcs(project_id:, bucket:, service_account_json:, folder_prefix: nil, base_folder: nil)
      json = service_account_json.is_a?(Hash) ? JSON.generate(service_account_json) : service_account_json
      new("gcs", project_id: project_id, bucket: bucket, service_account_json: json,
                 folder_prefix: folder_prefix, base_folder: base_folder)
    end

    # Alibaba Cloud OSS.
    def self.oss(endpoint:, bucket:, access_key_id:, access_key_secret:, folder_prefix: nil, base_folder: nil)
      new("oss", endpoint: endpoint, bucket: bucket,
                 access_key_id: access_key_id, access_key_secret: access_key_secret,
                 folder_prefix: folder_prefix, base_folder: base_folder)
    end

    # @return [String] `s3`, `blob`, `gcs` or `oss`
    attr_reader :provider

    # @param provider [String]
    # @param fields [Hash] provider fields; nil values are left out
    def initialize(provider, **fields)
      @provider = provider.to_s
      @fields = fields.each_with_object({}) do |(key, value), out|
        out[key.to_s] = value unless value.nil?
      end.freeze
    end

    # @return [Hash{String => String}] the JSON object sent to the API
    def to_h
      { "provider" => provider }.merge(@fields)
    end

    def inspect
      shown = @fields.map do |key, value|
        "#{key}=#{SECRET_FIELDS.include?(key) ? '[REDACTED]' : value.inspect}"
      end
      "#<#{self.class.name} provider=#{provider.inspect} #{shown.join(' ')}>"
    end
    alias to_s inspect
  end
end
