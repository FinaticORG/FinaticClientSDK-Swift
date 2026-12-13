Pod::Spec.new do |s|
  s.name = 'FinaticClient'
  s.version = '0.1.0'
  s.summary = 'Finatic mobile client SDK: sessions, Connect portal URL, accounts, orders.'
  s.description = 'Session-based Finatic client for iOS and macOS. Your backend mints a one-time token with the company API key; the app never holds the key.'
  s.homepage = 'https://github.com/FinaticORG/FinaticClientSDK-Swift'
  s.license = { :type => 'Proprietary', :file => 'LICENSE' }
  s.authors = { 'Finatic' => 'support@finatic.dev' }
  s.source = { :git => 'https://github.com/FinaticORG/FinaticClientSDK-Swift.git', :tag => s.version.to_s }
  s.swift_versions = ['6.0']
  s.ios.deployment_target = '16.0'
  s.osx.deployment_target = '13.0'
  s.tvos.deployment_target = '16.0'
  s.watchos.deployment_target = '9.0'
  s.source_files = 'Sources/FinaticClient/**/*.swift'
end
