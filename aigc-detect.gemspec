Gem::Specification.new do |spec|
  spec.name = 'aigc-detect'
  spec.version = '0.1.0'
  spec.authors = ['sbnew.top']
  spec.email = ['support@sbnew.top']

  spec.summary = 'AIGC 检测 API（文本 / 图片 AI 生成内容检测）的 Ruby SDK'
  spec.description = '对接 sbnew.top 的 AIGC 检测能力：提交检测、幂等重试、自动轮询、结果解析与错误分类。'
  spec.homepage = 'https://sbnew.top'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 2.7'

  spec.metadata = {
    'homepage_uri' => 'https://sbnew.top',
    'documentation_uri' => 'https://sbnew.top/docs',
    'source_code_uri' => 'https://github.com/sjzjia/zhuque-detect-api-ruby',
    'changelog_uri' => 'https://github.com/sjzjia/zhuque-detect-api-ruby/releases',
    'rubygems_mfa_required' => 'true'
  }

  spec.files = Dir['lib/**/*.rb'] + %w[README.md LICENSE]
  spec.require_paths = ['lib']

  spec.add_development_dependency 'minitest', '~> 5.0'
  spec.add_development_dependency 'rake', '~> 13.0'
end
