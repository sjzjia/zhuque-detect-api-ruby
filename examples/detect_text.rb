# frozen_string_literal: true

# 文本检测示例：三分类分段标注 + 标签占比。
#
# 跑法（从仓库根目录执行）：
#   export AIGC_DETECT_API_KEY=sk-zq-xxxx   # Windows: set / $env:
#   ruby -Ilib examples/detect_text.rb

require 'aigc_detect'

TEXT = <<~TEXT
  大模型的输出有一个典型特征：句式均匀、缺少具体细节。
  而这一段是人随手写的——今天早上出门的时候，楼下的猫又蹲在快递柜上面，
  看见我也不跑，就那么看着，好像我欠它一条小鱼干。
TEXT

api_key = ENV['AIGC_DETECT_API_KEY']
if api_key.nil? || api_key.empty?
  warn '请先设置环境变量 AIGC_DETECT_API_KEY'
  exit 1
end

client = AigcDetect::Client.new(api_key)

# is_merge: false 得到细分段：每段独立置信度，落在 segment_labels
task = client.detect_text(TEXT, is_merge: false)
result = task.text_result

puts "task_id:          #{task.task_id}"
puts "扣费:             #{task.cost} 元"
puts "整体置信度:       softmax=#{result.softmax_confidence}  ratio=#{result.ratio_confidence}"
puts "标签占比:         #{result.labels_ratio}"
puts format('AI（含疑似）合计: %.0f%%', result.ai_ratio * 100)
puts '-' * 50

result.segment_labels.each do |segment|
  # position 是 [start, length]，第二项是段长不是结束下标
  original = TEXT[segment.start, segment.length].to_s.strip
  puts "  [#{segment.label_name} conf=#{format('%.2f', segment.conf)}] #{original}"
end
