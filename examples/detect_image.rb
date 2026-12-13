# frozen_string_literal: true

# 图片检测示例：URL 与 Base64 两种传参。
#
# 跑法（从仓库根目录执行）：
#   export AIGC_DETECT_API_KEY=sk-zq-xxxx   # Windows: set / $env:
#   ruby -Ilib examples/detect_image.rb https://example.com/a.png
#   ruby -Ilib examples/detect_image.rb ./local.png

require 'base64'
require 'aigc_detect'

api_key = ENV['AIGC_DETECT_API_KEY']
if api_key.nil? || api_key.empty?
  warn '请先设置环境变量 AIGC_DETECT_API_KEY'
  exit 1
end

target = ARGV[0]
if target.nil? || target.empty?
  warn '用法: ruby -Ilib examples/detect_image.rb <图片 URL 或本地路径>'
  exit 1
end

client = AigcDetect::Client.new(api_key)

task = if target.match?(%r{\Ahttps?://}i)
         client.detect_image(image_url: target)
       else
         client.detect_image(image_base64: Base64.strict_encode64(File.binread(target)))
       end

puts "task_id:      #{task.task_id}"
puts "扣费:         #{task.cost} 元"
puts "AI 生成置信度: #{task.image_result.confidence}"
