# frozen_string_literal: true

require_relative "tornadoapi/version"
require_relative "tornadoapi/errors"
require_relative "tornadoapi/model"
require_relative "tornadoapi/models"
require_relative "tornadoapi/storage"
require_relative "tornadoapi/webhook"
require_relative "tornadoapi/client"

# Ruby client for the Tornado API (https://tornadoapi.io): send a YouTube or
# Spotify URL, the video or audio file is delivered to your storage.
# Start with {TornadoAPI::Client}.
module TornadoAPI
end
