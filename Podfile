platform :ios, '17.0'
project 'Tanosi.xcodeproj'

# Only the real-device target links the supplied iPhone-only vendor SDK.
target 'TanosiDevice' do
  use_frameworks!
  pod 'SwiftProtobuf', '1.29.0'
  pod 'AFNetworking', '4.0.1'
end

post_install do |installer|
  afnetworking_target = installer.pods_project.targets.find { |target| target.name == 'AFNetworking' }
  if afnetworking_target
    manifest_path = File.join(installer.sandbox.root, '../Vendor/PrivacyManifests/AFNetworking/PrivacyInfo.xcprivacy')
    manifest_reference = installer.pods_project.files.find { |file| file.real_path.to_s == File.expand_path(manifest_path) }
    manifest_reference ||= installer.pods_project.new_file(manifest_path)
    resources_phase = afnetworking_target.resources_build_phase
    unless resources_phase.files_references.include?(manifest_reference)
      resources_phase.add_file_reference(manifest_reference)
    end
  end

  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
      config.build_settings['BUILD_LIBRARY_FOR_DISTRIBUTION'] = 'YES'
    end
  end

  # Xcode 26+ marks netinet6/in6.h as a private module header. AFNetworking
  # already imports netinet/in.h, which provides the IPv6 declarations it uses.
  afnetworking_sources = Dir.glob(File.join(installer.sandbox.root, 'AFNetworking/AFNetworking/**/*.{m,mm}'))
  afnetworking_sources.each do |path|
    source = File.read(path)
    if source.include?("#import <netinet6/in6.h>\n")
      File.write(path, source.sub("#import <netinet6/in6.h>\n", ''))
    end
  end
end
