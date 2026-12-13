# frozen_string_literal: true

module AigcDetect
  # 所有 SDK 异常的父类。
  #
  # 错误码取值与服务端一一对应：
  #   invalid_param / missing_idempotency_key   400 ValidationError
  #   invalid_api_key                            401 AuthenticationError
  #   insufficient_balance                       402 InsufficientBalanceError
  #   provider_disabled                          403 ProviderDisabledError
  #   not_found                                  404 NotFoundError
  #   quota_exceeded                             429 RateLimitError
  #   timeout / internal_error / 5xx             ServerError
  #
  # 不认识的错误码落回本类，code / http_status 仍然保留。
  class Error < StandardError
    # @return [String] 业务错误码，如 "insufficient_balance"；网络层错误为空串
    attr_reader :code

    # @return [Integer] HTTP 状态码，网络层错误为 0
    attr_reader :http_status

    def initialize(message, code: '', http_status: 0)
      super(message)
      @code = code.to_s
      @http_status = http_status.to_i
    end
  end

  # 请求参数不合法（400），含缺少 Idempotency-Key 的情况。
  class ValidationError < Error; end

  # API Key 无效（401）。
  class AuthenticationError < Error; end

  # 账户余额不足（402），提交即扣费因此请求被拒绝，未产生任务。
  class InsufficientBalanceError < Error; end

  # 该检测能力当前停用（403）。
  class ProviderDisabledError < Error; end

  # task_id 不存在或不属于当前 Key（404）。
  class NotFoundError < Error; end

  # 触发限流配额（429）。
  class RateLimitError < Error; end

  # 服务端错误（5xx），含 timeout / internal_error。
  class ServerError < Error; end

  # 任务进入 failed 终态。
  #
  # 与"请求失败"不同：请求本身是成功的，任务也在服务端落了终态。
  # 是否退款由服务端策略决定，客户端不需要也无法干预。
  class TaskFailedError < Error
    # @return [String] 失败的任务 ID
    attr_reader :task_id

    def initialize(message, code: '', task_id: '', http_status: 0)
      super(message, code: code, http_status: http_status)
      @task_id = task_id.to_s
    end
  end

  # 轮询超时：超过等待上限任务仍未到终态。
  #
  # 任务还在服务端继续执行，不会丢失。拿到 task_id 后随时可以
  # client.get_task(task_id) 继续查，不要重新提交——那会再扣一次费。
  class TaskTimeoutError < Error
    # @return [String] 超时的任务 ID
    attr_reader :task_id

    # @return [Float] 已经等待的秒数
    attr_reader :elapsed

    def initialize(task_id, elapsed)
      super(
        "任务 #{task_id} 轮询 #{elapsed.round}s 未到终态，" \
        '可稍后用 get_task 继续查询，请勿重新提交'
      )
      @task_id = task_id.to_s
      @elapsed = elapsed.to_f
    end
  end

  # 网络层错误（超时 / 连接失败），SDK 内部用于判定"提交是否值得重试"。
  # 只有这类错误可以安全重试，使用方仍可按 Error 统一捕获。
  class NetworkError < Error; end

  # 把 HTTP 状态码 + 业务错误码映射成具体异常；未知组合落回父类。
  module Errors
    STATUS_TO_ERROR = {
      400 => ValidationError,
      401 => AuthenticationError,
      402 => InsufficientBalanceError,
      403 => ProviderDisabledError,
      404 => NotFoundError,
      429 => RateLimitError
    }.freeze

    module_function

    def from_http(status, code, message)
      mapped = status >= 500 ? ServerError : STATUS_TO_ERROR[status]
      text = message.to_s.empty? ? '请求失败' : message
      return Error.new(text, code: code, http_status: status) if mapped.nil?

      mapped.new(text, code: code, http_status: status)
    end
  end
end
