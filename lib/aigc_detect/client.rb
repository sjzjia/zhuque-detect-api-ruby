# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require 'securerandom'
require 'uri'

require_relative 'version'
require_relative 'errors'
require_relative 'models'

module AigcDetect
  # 客户端：提交、幂等重试、轮询与查询。
  #
  #   client = AigcDetect::Client.new('sk-zq-xxxx')
  #   task = client.detect_text('待检测的文本', is_merge: false)
  #   result = task.text_result
  #   puts result.softmax_confidence, result.ai_ratio
  #
  # 两个提交接口（detect_text / detect_image）默认内置完整流程：
  #
  # 1. 自动生成 Idempotency-Key（提交即扣费，网络重试复用同一个 Key，
  #    服务端据此去重、不会重复扣费）；
  # 2. 提交成功后自动轮询，直到 succeeded / failed，无需手写循环；
  # 3. 任务失败时抛 TaskFailedError（可关），轮询超时抛 TaskTimeoutError
  #    （任务不丢，可继续查）。
  #
  # 需要自行控制轮询节奏时，用 submit_text / submit_image + get_task。
  class Client
    DEFAULT_BASE_URL = 'https://sbnew.top'
    DEFAULT_TIMEOUT = 30.0
    DEFAULT_POLL_INTERVAL = 2.0
    DEFAULT_MAX_POLL_TIME = 180.0

    # 提交请求的网络层重试次数（幂等键不变，服务端不会重复扣费）。
    SUBMIT_RETRIES = 2

    # @param api_key [String] 控制台创建的 API Key，形如 sk-zq-xxxx
    # @param base_url [String] API 根地址，自建 / 私有部署时传自己的地址
    # @param timeout [Float] 单次 HTTP 请求超时（秒）
    # @param poll_interval [Float] 自动轮询的间隔（秒）
    # @param max_poll_time [Float] 单次等待任务终态的总时长上限（秒）
    # @param transport [Proc] 自定义传输层（测试打桩 / 接管代理），
    #   签名为 (method, url, headers, body) -> { status:, body: }
    def initialize(api_key, base_url: DEFAULT_BASE_URL, timeout: DEFAULT_TIMEOUT,
                   poll_interval: DEFAULT_POLL_INTERVAL, max_poll_time: DEFAULT_MAX_POLL_TIME,
                   transport: nil)
      if api_key.nil? || api_key.to_s.strip.empty?
        raise ArgumentError, 'api_key 不能为空：在控制台「API 密钥」页创建'
      end

      @api_key = api_key.to_s
      @base_url = base_url.to_s.sub(%r{/+\z}, '')
      @timeout = timeout.to_f
      @poll_interval = poll_interval.to_f
      @max_poll_time = max_poll_time.to_f
      @transport = transport || method(:default_transport)
    end

    # ------------------------------------------------------------------
    # 高层 API：提交 + 自动等待
    # ------------------------------------------------------------------

    # 提交文本检测并等待结果（默认）。
    #
    # is_merge 语义容易记反——false 才是细分段（每段独立置信度，落在
    # segment_labels）；nil 或 true 走上游默认的粗粒度合并。
    #
    # @param text [String] 待检测文本，上限 20000 字符（按 Unicode 字符计）
    # @return [Task]
    # @raise [ValidationError] 文本为空或超长（未扣费）
    # @raise [InsufficientBalanceError] 余额不足（未扣费）
    # @raise [TaskFailedError] 任务终态 failed
    # @raise [TaskTimeoutError] 等待超时（任务不丢，继续 get_task）
    def detect_text(text, is_merge: nil, idempotency_key: nil, wait: true,
                    raise_on_failure: true, max_poll_time: nil)
      task = submit_text(text, is_merge: is_merge, idempotency_key: idempotency_key)
      return task unless wait

      wait_for_task(task.task_id, max_poll_time: max_poll_time, raise_on_failure: raise_on_failure)
    end

    # 提交图片检测并等待结果（默认）。image_url / image_base64 二选一。
    #
    # @param image_url [String, nil] 图片公网地址
    # @param image_base64 [String, nil] 图片 Base64 编码（不含 data: 前缀也可）
    # @return [Task]
    def detect_image(image_url: nil, image_base64: nil, idempotency_key: nil, wait: true,
                     raise_on_failure: true, max_poll_time: nil)
      task = submit_image(image_url: image_url, image_base64: image_base64,
                          idempotency_key: idempotency_key)
      return task unless wait

      wait_for_task(task.task_id, max_poll_time: max_poll_time, raise_on_failure: raise_on_failure)
    end

    # ------------------------------------------------------------------
    # 低层 API：只提交 / 只查询 / 只等待
    # ------------------------------------------------------------------

    # 提交文本检测，立即返回 pending / running 状态的 Task，不等待结果。
    def submit_text(text, is_merge: nil, idempotency_key: nil)
      body = { text: text }
      body[:is_merge] = is_merge unless is_merge.nil?
      submit('/v1/text/classify', body, idempotency_key)
    end

    # 提交图片检测，立即返回 Task，不等待结果。image_url / image_base64 二选一。
    def submit_image(image_url: nil, image_base64: nil, idempotency_key: nil)
      if image_url.nil? == image_base64.nil?
        raise ArgumentError, 'image_url 与 image_base64 必须二选一'
      end

      body = image_url.nil? ? { image_base64: image_base64 } : { image_url: image_url }
      submit('/v1/image/classify', body, idempotency_key)
    end

    # 查询单个任务的当前状态与结果。幂等 GET，可无限次调用。
    def get_task(task_id)
      raise ArgumentError, 'task_id 不能为空' if task_id.nil? || task_id.to_s.strip.empty?

      path = "/v1/tasks/#{URI.encode_www_form_component(task_id.to_s).tr('+', '%20')}"
      Task.from_hash(request(:get, path))
    end

    # 轮询任务直到终态。
    #
    # 失败任务默认抛 TaskFailedError；raise_on_failure 为 false 时返回
    # status="failed" 的 Task，由调用方自行处理。
    def wait_for_task(task_id, max_poll_time: nil, raise_on_failure: true)
      budget = (max_poll_time || @max_poll_time).to_f
      started = now

      loop do
        task = get_task(task_id)
        if task.done?
          if task.failed? && raise_on_failure
            raise TaskFailedError.new(
              "任务 #{task_id} 失败：#{task.error_code} #{task.error_msg}",
              code: task.error_code.to_s,
              task_id: task_id
            )
          end

          return task
        end

        elapsed = now - started
        raise TaskTimeoutError.new(task_id, elapsed) if elapsed >= budget

        sleep(@poll_interval)
      end
    end

    # 分页查询调用记录，响应含 total（判断有没有下一页不要靠数条数）。
    def list_usage(limit: 20, offset: 0)
      UsagePage.from_hash(request(:get, '/v1/usage', nil, { limit: limit, offset: offset }))
    end

    # 查询当前计价规则（公开接口，Key 无效也能调用）。
    #
    # @return [Array<PricingRule>]
    def get_pricing
      data = request(:get, '/v1/pricing')
      Array(data).select { |item| item.is_a?(Hash) }.map { |item| PricingRule.from_hash(item) }
    end

    private

    # 带网络重试的提交：重试复用同一 Idempotency-Key，服务端返回同一任务。
    #
    # 只有超时 / 连接失败会重试——请求确实没有到达或没有得到响应，幂等键才能兜底。
    # HTTP 4xx/5xx 是服务端的明确答复，重试没有意义。
    def submit(path, body, idempotency_key)
      key = if idempotency_key.nil? || idempotency_key.to_s.empty?
              "rb-#{SecureRandom.hex(16)}"
            else
              idempotency_key.to_s
            end
      headers = { 'Idempotency-Key' => key }

      last_error = nil
      (SUBMIT_RETRIES + 1).times do
        begin
          return Task.from_hash(request(:post, path, body, nil, headers))
        rescue NetworkError => error
          last_error = error
          sleep(0.5)
        end
      end

      raise Error.new("提交失败（已重试 #{SUBMIT_RETRIES} 次）：#{last_error&.message}")
    end

    # 发请求并解包统一响应体 {code, message, data}。
    #
    # 成功（code == "ok"）返回 data；否则按 HTTP 状态码映射异常。
    # 带错误响应的 HTTP 状态由服务端保证与 code 一致，但这里以响应体为准解析，
    # 避免个别网关把 4xx/5xx 改写成自己的 HTML 错误页时误判成功。
    def request(method, path, body = nil, query = nil, headers = {})
      url = @base_url + path
      url += "?#{URI.encode_www_form(query)}" if query && !query.empty?

      request_headers = {
        'Authorization' => "Bearer #{@api_key}",
        'Content-Type' => 'application/json; charset=utf-8',
        'Accept' => 'application/json',
        'User-Agent' => "aigc-detect-ruby/#{VERSION}"
      }.merge(headers)

      payload = body.nil? ? nil : JSON.generate(body)
      response = @transport.call(method.to_s.upcase, url, request_headers, payload)
      status = response[:status].to_i
      raw = response[:body].to_s

      begin
        decoded = JSON.parse(raw)
      rescue JSON::ParserError
        raise Error.new("响应不是合法 JSON（HTTP #{status}）", http_status: status) if ok?(status)

        raise Errors.from_http(status, 'bad_gateway', raw[0, 200])
      end

      unless decoded.is_a?(Hash)
        raise Error.new("响应格式不正确（HTTP #{status}）", http_status: status)
      end

      code = decoded['code'].to_s
      return decoded['data'] || {} if code == 'ok'

      message = decoded['message'].to_s
      # HTTP 2xx 但 code 不是 ok：异常状态，不要吞
      raise Error.new(message.empty? ? '请求失败' : message, code: code, http_status: status) if ok?(status)

      raise Errors.from_http(status, code, message)
    end

    def ok?(status)
      status >= 200 && status < 300
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def default_transport(method, url, headers, body)
      uri = URI.parse(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = @timeout
      http.read_timeout = @timeout
      http.write_timeout = @timeout if http.respond_to?(:write_timeout=)

      request = method == 'POST' ? Net::HTTP::Post.new(uri) : Net::HTTP::Get.new(uri)
      headers.each { |name, value| request[name] = value }
      request.body = body if body

      response = http.request(request)
      { status: response.code.to_i, body: response.body.to_s }
    rescue Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError => e
      raise NetworkError.new("网络错误：#{e.message}")
    end
  end
end
