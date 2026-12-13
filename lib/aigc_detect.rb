# frozen_string_literal: true

require_relative 'aigc_detect/version'
require_relative 'aigc_detect/errors'
require_relative 'aigc_detect/models'
require_relative 'aigc_detect/client'

# AIGC 检测 API（文本 / 图片）的 Ruby SDK。
#
# 接入 https://sbnew.top 的 AIGC 检测能力：提交检测、自动轮询、
# 幂等重试、结果解析与错误分类，几行代码拿到结果。
#
#   client = AigcDetect::Client.new('sk-zq-xxxx')
#   task = client.detect_text('待检测文本', is_merge: false)
#   task.text_result.labels_ratio
module AigcDetect
end
