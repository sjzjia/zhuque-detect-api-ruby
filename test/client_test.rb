# frozen_string_literal: true

require 'json'
require 'minitest/autorun'

require_relative '../lib/aigc_detect'

# 记录调用并按顺序返回预设响应的传输层桩。
class FakeTransport
  attr_reader :calls

  def initialize(responses, failures = {})
    @responses = responses
    @failures = failures
    @calls = []
  end

  def call(method, url, headers, body)
    index = @calls.size
    @calls << { method: method, url: url, headers: headers, body: body }

    failure = @failures[index]
    raise failure if failure

    @responses[[index, @responses.size - 1].min]
  end
end

class ClientTest < Minitest::Test
  TEXT_RESULT = '{"status":"success","softmax_confidence":0.93,"ratio_confidence":0.87,' \
                '"labels_ratio":{"0":0.3,"1":0.55,"2":0.15},' \
                '"segment_labels":[' \
                '{"text":"第一段","label":0,"conf":0.91,"order":0,"position":[0,3]},' \
                '{"text":"第二段","label":1,"conf":0.88,"order":1,"position":[3,3]}]}'

  def task_json(status, result = nil, error_code = nil)
    payload = {
      'task_id' => '01TEST',
      'provider' => 'zhuque-text',
      'status' => status,
      'cost' => '0.0100',
      'result' => result.nil? ? nil : JSON.parse(result),
      'latency_ms' => 1200,
      'created_at' => '2026-10-16T10:00:00+08:00',
      'finished_at' => '2026-10-16T10:00:02+08:00'
    }
    payload['error_code'] = error_code unless error_code.nil?
    payload['error_msg'] = 'boom' unless error_code.nil?
    JSON.generate(payload)
  end

  def ok(data_json)
    { status: 200, body: %({"code":"ok","data":#{data_json}}) }
  end

  def client_with(transport)
    AigcDetect::Client.new(
      'sk-zq-test',
      base_url: 'https://example.test',
      poll_interval: 0,
      timeout: 5,
      transport: transport
    )
  end

  def test_detect_text_full_flow
    transport = FakeTransport.new([
                                   ok(task_json('pending')),
                                   ok(task_json('succeeded', TEXT_RESULT))
                                 ])
    client = client_with(transport)

    task = client.detect_text('测试文本', is_merge: false)

    assert task.succeeded?
    assert_equal '0.0100', task.cost
    assert_instance_of String, task.cost

    result = task.text_result
    assert_equal 0.93, result.softmax_confidence
    assert_equal 0.15, result.labels_ratio['2']
    assert_in_delta 0.70, result.ai_ratio, 1e-6
    assert_equal 2, result.segment_labels.size
    assert_equal '人工', result.segment_labels[0].label_name
    assert_equal 3, result.segment_labels[1].start
    assert_equal 3, result.segment_labels[1].length

    assert_equal 'POST', transport.calls[0][:method]
    assert_includes transport.calls[0][:url], '/v1/text/classify'
    assert transport.calls[0][:headers]['Idempotency-Key'].start_with?('rb-')
    assert_equal({ 'text' => '测试文本', 'is_merge' => false },
                 JSON.parse(transport.calls[0][:body]))

    assert_equal 'GET', transport.calls[1][:method]
    assert_includes transport.calls[1][:url], '/v1/tasks/01TEST'
  end

  def test_failed_task_raises
    transport = FakeTransport.new([
                                   ok(task_json('pending')),
                                   ok(task_json('failed', nil, 'timeout'))
                                 ])
    client = client_with(transport)

    error = assert_raises(AigcDetect::TaskFailedError) do
      client.detect_text('测试文本')
    end
    assert_equal '01TEST', error.task_id
    assert_equal 'timeout', error.code
  end

  def test_failed_task_can_be_returned
    transport = FakeTransport.new([
                                   ok(task_json('pending')),
                                   ok(task_json('failed', nil, 'timeout'))
                                 ])
    client = client_with(transport)

    task = client.detect_text('测试文本', raise_on_failure: false)
    assert task.failed?
    assert_equal 'timeout', task.error_code
  end

  def test_is_merge_omitted_by_default
    transport = FakeTransport.new([ok(task_json('pending'))])
    client = client_with(transport)

    client.submit_text('文本')
    assert_equal({ 'text' => '文本' }, JSON.parse(transport.calls[0][:body]))
  end

  def test_poll_timeout_keeps_task_id
    transport = FakeTransport.new([ok(task_json('pending'))])
    client = client_with(transport)

    error = assert_raises(AigcDetect::TaskTimeoutError) do
      client.detect_text('文本', max_poll_time: 0)
    end
    assert_equal '01TEST', error.task_id
  end

  def test_image_request_is_exclusive
    transport = FakeTransport.new([ok(task_json('pending'))])
    client = client_with(transport)

    assert_raises(ArgumentError) do
      client.submit_image(image_url: 'https://a.com/1.png', image_base64: 'xxx')
    end
    assert_raises(ArgumentError) { client.submit_image }
  end

  def test_image_result_reads_nested_confidence
    payload = {
      'task_id' => '01IMG',
      'provider' => 'zhuque-image',
      'status' => 'succeeded',
      'cost' => '0.0200',
      'result' => { 'status' => 'success', 'data' => { 'confidence' => 0.77 } }
    }
    transport = FakeTransport.new([ok(JSON.generate(payload))])
    client = client_with(transport)

    task = client.detect_image(image_url: 'https://a.com/1.png', wait: false)
    assert_in_delta 0.77, task.image_result.confidence, 1e-9
    assert_equal({ 'image_url' => 'https://a.com/1.png' }, JSON.parse(transport.calls[0][:body]))
  end

  def test_insufficient_balance
    transport = FakeTransport.new([
                                   {
                                     status: 402,
                                     body: '{"code":"insufficient_balance","message":"余额不足，请先充值"}'
                                   }
                                 ])
    client = client_with(transport)

    error = assert_raises(AigcDetect::InsufficientBalanceError) do
      client.submit_text('文本')
    end
    assert_equal 402, error.http_status
    assert_equal 'insufficient_balance', error.code
  end

  def test_html_error_page_falls_back_to_server_error
    transport = FakeTransport.new([{ status: 502, body: '<html>Bad Gateway</html>' }])
    client = client_with(transport)

    assert_raises(AigcDetect::ServerError) { client.get_task('01TEST') }
  end

  def test_submit_retry_reuses_idempotency_key
    transport = FakeTransport.new(
      [ok(task_json('pending'))],
      { 0 => AigcDetect::NetworkError.new('网络错误：connection reset') }
    )
    client = client_with(transport)

    task = client.submit_text('文本')

    assert_equal '01TEST', task.task_id
    assert_equal 2, transport.calls.size
    assert_equal transport.calls[0][:headers]['Idempotency-Key'],
                 transport.calls[1][:headers]['Idempotency-Key']
  end

  def test_usage_and_pricing
    transport = FakeTransport.new([
                                   ok(%({"list":[#{task_json('succeeded')}],"total":1,"limit":5,"offset":10})),
                                   ok('[{"provider":"zhuque-text","charge_mode":"per_unit","unit_size":1000,' \
                                      '"unit_price":"0.0100","min_charge":"0.0100","enabled":1,' \
                                      '"updated_at":"2026-10-01T00:00:00+08:00"}]')
                                 ])
    client = client_with(transport)

    usage = client.list_usage(limit: 5, offset: 10)
    assert_equal 1, usage.total
    assert_equal '01TEST', usage.list[0].task_id
    assert_includes transport.calls[0][:url], 'limit=5'
    assert_includes transport.calls[0][:url], 'offset=10'

    pricing = client.get_pricing
    assert_equal 1, pricing.size
    assert_equal 'per_unit', pricing[0].charge_mode
    assert_equal '0.0100', pricing[0].unit_price
  end

  def test_task_without_result_raises
    task = AigcDetect::Task.from_hash(JSON.parse(task_json('pending')))

    assert_raises(AigcDetect::Error) { task.text_result }
  end
end
