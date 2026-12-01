# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "tornadoapi"
require "minitest/autorun"
require "json"
require "logger"
require "pp"
require "socket"
require "stringio"
require "uri"

# Minimal HTTP/1.1 server on 127.0.0.1 for the tests. Each connection gets
# the next queued response (FIFO), or the handler's answer, then is closed.
class MockServer
  Request = Struct.new(:method, :path, :query, :headers, :body, keyword_init: true) do
    def json
      JSON.parse(body)
    end

    def params
      URI.decode_www_form(query.to_s).to_h
    end
  end

  Response = Struct.new(:status, :body, :headers, :delay, keyword_init: true)

  attr_reader :port

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @mutex = Mutex.new
    @requests = []
    @responses = []
    @workers = []
    @handler = nil
    @acceptor = Thread.new { accept_loop }
  end

  def url
    "http://127.0.0.1:#{@port}"
  end

  # Queues a response. `body` is a JSON value, or a String sent verbatim.
  def enqueue(status, body = nil, headers: {}, delay: nil)
    @mutex.synchronize do
      @responses << Response.new(status: status, body: body, headers: headers, delay: delay)
    end
    self
  end

  # Answers requests when the queue is empty: the block receives a Request
  # and returns [status, body] or [status, body, headers].
  def handle(&block)
    @handler = block
  end

  def requests
    @mutex.synchronize { @requests.dup }
  end

  def last_request
    requests.last
  end

  def stop
    @server.close
    @acceptor.kill
    @acceptor.join
    @mutex.synchronize { @workers.dup }.each do |worker|
      worker.kill
      worker.join
    end
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      worker = Thread.new(socket) { |client| serve(client) }
      worker.report_on_exception = false
      @mutex.synchronize { @workers << worker }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(socket)
    request = read_request(socket)
    return unless request

    response = next_response(request)
    sleep(response.delay) if response.delay
    write_response(socket, response)
  rescue Errno::EPIPE, Errno::ECONNRESET, IOError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def read_request(socket)
    request_line = socket.gets
    return nil if request_line.nil?

    method, target = request_line.split(" ", 3)
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      headers[name.strip.downcase] = value.to_s.strip
    end
    length = headers["content-length"].to_i
    body = length.positive? ? socket.read(length) : ""
    path, query = target.split("?", 2)
    Request.new(method: method, path: path, query: query, headers: headers, body: body)
  end

  def next_response(request)
    queued = @mutex.synchronize do
      @requests << request
      @responses.shift
    end
    return queued if queued

    if @handler
      status, body, headers = @handler.call(request)
      return Response.new(status: status, body: body, headers: headers || {})
    end
    Response.new(status: 500, body: { "error" => "mock server: no response queued" }, headers: {})
  end

  def write_response(socket, response)
    headers = response.headers.dup
    text = if response.body.is_a?(String)
             response.body
           elsif response.body.nil?
             ""
           else
             headers["Content-Type"] ||= "application/json"
             JSON.generate(response.body)
           end
    headers["Content-Length"] = text.bytesize.to_s
    headers["Connection"] = "close"
    head = "HTTP/1.1 #{response.status} Mock\r\n"
    headers.each { |name, value| head += "#{name}: #{value}\r\n" }
    socket.write("#{head}\r\n#{text}")
  end
end

# Client that records the waits instead of sleeping, on a fake clock.
class RecordingClient < TornadoAPI::Client
  attr_reader :sleeps

  def initialize(**options)
    super
    @sleeps = []
    @clock = 0.0
  end

  private

  def sleep_for(seconds)
    @sleeps << seconds
    @clock += seconds
  end

  def monotonic_now
    @clock
  end
end

class TornadoTest < Minitest::Test
  API_KEY = "sk_test_0123456789abcdef"

  def setup
    @server = MockServer.new
  end

  def teardown
    @server.stop
  end

  def client(**options)
    RecordingClient.new(api_key: API_KEY, base_url: @server.url, **options)
  end
end
