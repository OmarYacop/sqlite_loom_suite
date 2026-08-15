#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint sqlite_loom_suite.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'sqlite_loom_suite'
  s.version          = '0.1.0'
  s.summary          = 'Cross-application local coordination for SQLite Loom suites.'
  s.description      = <<-DESC
Same-publisher shared local values, durable events, registration, leases, and diagnostics.
                       DESC
  s.homepage         = 'https://github.com/OmarYacop/sqlite_loom_suite'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Omar Yacop' => 'OmarYacop@users.noreply.github.com' }
  s.source           = { :path => '.' }
  s.source_files = 'sqlite_loom_suite/Sources/sqlite_loom_suite/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.9'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'sqlite_loom_suite_privacy' => ['sqlite_loom_suite/Sources/sqlite_loom_suite/PrivacyInfo.xcprivacy']}
end
