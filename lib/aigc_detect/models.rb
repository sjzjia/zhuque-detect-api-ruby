# frozen_string_literal: true

module AigcDetect
  # 任务状态（与服务端状态机一致）。
  module TaskStatus
    PENDING = 'pending'
    RUNNING = 'running'
    SUCCEEDED = 'succeeded'
    FAILED = 'failed'
    TERMINAL = [SUCCEEDED, FAILED].freeze
  end

  # 文本分段检测结果。
  class SegmentLabel
    LABEL_HUMAN = 0
    LABEL_AI = 1
    LABEL_SUSPECTED = 2

    LABEL_NAMES = {
      LABEL_HUMAN => '人工',
      LABEL_AI => 'AI',
      LABEL_SUSPECTED => '疑似AI'
    }.freeze

    # @return [String] 分段原文
    attr_reader :text
    # @return [Integer] 标签，见 LABEL_HUMAN / LABEL_AI / LABEL_SUSPECTED
    attr_reader :label
    # @return [Float] 该分段的置信度
    attr_reader :conf
    # @return [Integer] 分段序号
    attr_reader :order
    # @return [Array<Integer>] [start, length]，第二项是段长不是结束下标
    attr_reader :position

    def initialize(text:, label:, conf:, order:, position: [])
      @text = text.to_s
      @label = label.to_i
      @conf = conf.to_f
      @order = order.to_i
      @position = Array(position).map(&:to_i)
    end

    def self.from_hash(data)
      new(
        text: data['text'],
        label: data['label'],
        conf: data['conf'],
        order: data['order'],
        position: data['position']
      )
    end

    # 标签中文名：人工 / AI / 疑似AI；未知标签返回"未知"。
    def label_name
      LABEL_NAMES.fetch(@label, '未知')
    end

    # 分段在全文中的起始位置（按 Unicode 字符计）。
    def start
      @position[0] || 0
    end

    # 分段长度（不是结束下标）。
    def length
      @position[1] || 0
    end
  end

  # 文本检测结果（任务 succeeded 后 result 字段的结构）。
  class TextResult
    # @return [String] 上游状态，成功为 "success"
    attr_reader :status
    # @return [Float] 模型对整篇文本的分类置信度
    attr_reader :softmax_confidence
    # @return [Float] 与分段标签占比相关的整体置信度
    attr_reader :ratio_confidence
    # @return [Hash<String, Float>] 标签占比，键是字符串数字，全部值相加为 1
    attr_reader :labels_ratio
    # @return [Array<SegmentLabel>] 分段标注
    attr_reader :segment_labels
    # @return [String, nil] 上游附加信息
    attr_reader :msg

    def initialize(status:, softmax_confidence:, ratio_confidence:, labels_ratio:,
                   segment_labels:, msg: nil)
      @status = status.to_s
      @softmax_confidence = softmax_confidence.to_f
      @ratio_confidence = ratio_confidence.to_f
      @labels_ratio = labels_ratio.to_h.transform_keys(&:to_s).transform_values(&:to_f)
      @segment_labels = Array(segment_labels)
      @msg = msg
    end

    def self.from_hash(data)
      new(
        status: data['status'],
        softmax_confidence: data['softmax_confidence'],
        ratio_confidence: data['ratio_confidence'],
        labels_ratio: data['labels_ratio'] || {},
        segment_labels: Array(data['segment_labels']).map { |item| SegmentLabel.from_hash(item) },
        msg: data['msg']
      )
    end

    # labels_ratio 里 AI（含疑似）的合计占比；缺失的键按 0 计。
    def ai_ratio
      (@labels_ratio['1'] || 0.0) + (@labels_ratio['2'] || 0.0)
    end
  end

  # 图片检测结果：AI 生成置信度。
  #
  # 上游把置信度放在 result.data.confidence，这里摊平成 confidence。
  class ImageResult
    # @return [String] 上游状态，成功为 "success"
    attr_reader :status
    # @return [Float] AI 生成置信度
    attr_reader :confidence
    # @return [String, nil] 上游附加信息
    attr_reader :message

    def initialize(status:, confidence:, message: nil)
      @status = status.to_s
      @confidence = confidence.to_f
      @message = message
    end

    def self.from_hash(data)
      inner = data['data'] || {}
      new(
        status: data['status'],
        confidence: inner['confidence'],
        message: data['message']
      )
    end
  end

  # 检测任务。提交接口立即返回，succeeded / failed 是终态。
  #
  # result 只在 succeeded 时非空，用 text_result / image_result 解析。
  #
  # cost 保持十进制字符串（如 "0.0100"，单位元）：服务端用 DECIMAL 存储并
  # 原样输出，转 Float 会引入误差，做账时对不上。
  class Task
    # @return [String] 任务 ID
    attr_reader :task_id
    # @return [String] "zhuque-text" 或 "zhuque-image"
    attr_reader :provider
    # @return [String] pending / running / succeeded / failed
    attr_reader :status
    # @return [String] 本次实际扣费，十进制字符串，单位元
    attr_reader :cost
    # @return [Hash, nil] 终态前为 nil；succeeded 后为结果哈希
    attr_reader :result
    # @return [String, nil] 失败时的错误码（如 "timeout"）
    attr_reader :error_code
    # @return [String, nil] 失败时的错误描述
    attr_reader :error_msg
    # @return [Integer, nil] 服务端处理耗时（毫秒）
    attr_reader :latency_ms
    # @return [String, nil] RFC3339 创建时间
    attr_reader :created_at
    # @return [String, nil] RFC3339 结束时间
    attr_reader :finished_at

    def initialize(task_id:, provider:, status:, cost:, result: nil, error_code: nil,
                   error_msg: nil, latency_ms: nil, created_at: nil, finished_at: nil)
      @task_id = task_id.to_s
      @provider = provider.to_s
      @status = status.to_s
      @cost = cost.to_s
      @result = result
      @error_code = error_code
      @error_msg = error_msg
      @latency_ms = latency_ms
      @created_at = created_at
      @finished_at = finished_at
    end

    def self.from_hash(data)
      new(
        task_id: data['task_id'],
        provider: data['provider'],
        status: data['status'],
        cost: data['cost'],
        result: data['result'],
        error_code: data['error_code'],
        error_msg: data['error_msg'],
        latency_ms: data['latency_ms'],
        created_at: data['created_at'],
        finished_at: data['finished_at']
      )
    end

    # 是否已到终态（succeeded / failed）。
    def done?
      TaskStatus::TERMINAL.include?(@status)
    end

    # 是否成功终态。
    def succeeded?
      @status == TaskStatus::SUCCEEDED
    end

    # 是否失败终态。
    def failed?
      @status == TaskStatus::FAILED
    end

    # 按文本任务解析 result；任务未成功或结果为空时抛 Error。
    def text_result
      ensure_success!
      TextResult.from_hash(@result)
    end

    # 按图片任务解析 result；任务未成功或结果为空时抛 Error。
    def image_result
      ensure_success!
      ImageResult.from_hash(@result)
    end

    private

    def ensure_success!
      return if succeeded? && @result

      raise Error.new("任务 #{@task_id} 没有成功结果（status=#{@status}）")
    end
  end

  # 计价规则，来自 GET /v1/pricing。
  class PricingRule
    attr_reader :provider
    # per_unit（按量）或 per_call（按次）
    attr_reader :charge_mode
    attr_reader :unit_size
    # 单价（元），十进制字符串
    attr_reader :unit_price
    # 保底价（元），十进制字符串；实际扣费 max(min_charge, 应收)
    attr_reader :min_charge
    # 1 启用 / 0 停用
    attr_reader :enabled
    attr_reader :updated_at

    def initialize(provider:, charge_mode:, unit_size:, unit_price:, min_charge:,
                   enabled:, updated_at: nil)
      @provider = provider.to_s
      @charge_mode = charge_mode.to_s
      @unit_size = unit_size.to_i
      @unit_price = unit_price.to_s
      @min_charge = min_charge.to_s
      @enabled = enabled.to_i
      @updated_at = updated_at
    end

    def self.from_hash(data)
      new(
        provider: data['provider'],
        charge_mode: data['charge_mode'],
        unit_size: data['unit_size'],
        unit_price: data['unit_price'],
        min_charge: data['min_charge'],
        enabled: data['enabled'],
        updated_at: data['updated_at']
      )
    end
  end

  # GET /v1/usage 的一页调用记录。
  class UsagePage
    # @return [Array<Task>]
    attr_reader :list
    # @return [Integer] 总条数；判断有没有下一页不要靠数条数
    attr_reader :total
    attr_reader :limit
    attr_reader :offset

    def initialize(list:, total:, limit:, offset:)
      @list = Array(list)
      @total = total.to_i
      @limit = limit.to_i
      @offset = offset.to_i
    end

    def self.from_hash(data)
      new(
        list: Array(data['list']).map { |item| Task.from_hash(item) },
        total: data['total'],
        limit: data['limit'],
        offset: data['offset']
      )
    end
  end
end
