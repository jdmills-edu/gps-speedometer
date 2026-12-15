#!/usr/bin/env ruby
# Regenerates ios/Speedo.xcodeproj. Needs the xcodeproj gem: gem install xcodeproj
# You don't need to run this to build; the generated project is committed.
require 'xcodeproj'

ROOT = File.expand_path('..', __dir__)
Dir.chdir(ROOT)
path = 'Speedo.xcodeproj'
FileUtils.rm_rf(path)
proj = Xcodeproj::Project.new(path)
DEPLOY = '17.0'

# Project-level: signing values come from Config/Signing.xcconfig
config_group = proj.main_group.new_group('Config', 'Config')
signing = config_group.new_reference('Signing.xcconfig')
config_group.new_reference('Speedo-Info.plist')
config_group.new_reference('SpeedoWidgets-Info.plist')
proj.build_configurations.each do |c|
  c.base_configuration_reference = signing
  c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOY
  c.build_settings['SWIFT_VERSION'] = '5.0'
end

app = proj.new_target(:application, 'Speedo', :ios, DEPLOY)
ext = proj.new_target(:app_extension, 'SpeedoWidgets', :ios, DEPLOY)

def add_sources(proj, dir, targets)
  g = proj.main_group.new_group(dir, dir)
  Dir.glob("#{dir}/*.swift").sort.each do |f|
    ref = g.new_reference(File.basename(f))
    targets.each { |t| t.source_build_phase.add_file_reference(ref) }
  end
  g
end

add_sources(proj, 'Shared', [app, ext])
app_group = add_sources(proj, 'Speedo', [app])
add_sources(proj, 'SpeedoWidgets', [ext])
assets = app_group.new_reference('Assets.xcassets')
app.resources_build_phase.add_file_reference(assets)
privacy = app_group.new_reference('PrivacyInfo.xcprivacy')
app.resources_build_phase.add_file_reference(privacy)
# Offline landmarks for flight mode (scripts/build-atlas.py).
app.resources_build_phase.add_file_reference(app_group.new_reference('Atlas.json'))
# Airline codes and airports for flight identification (scripts/build-flightdata.py).
%w[Airlines.json Airports.json].each { |f| app.resources_build_phase.add_file_reference(app_group.new_reference(f)) }
# StoreKit test config: in the project for editing, not in any target.
proj.main_group.new_reference('Lancetta.storekit')

# Embed the widget extension in the app
app.add_dependency(ext)
embed = app.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
bf = embed.add_file_reference(ext.product_reference)
bf.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }

common = {
  'CODE_SIGN_STYLE' => 'Automatic',
  'SWIFT_VERSION' => '5.0',
  'TARGETED_DEVICE_FAMILY' => '1',
  'MARKETING_VERSION' => '1.0',
  'CURRENT_PROJECT_VERSION' => '11',
  'GENERATE_INFOPLIST_FILE' => 'YES',
  'SWIFT_EMIT_LOC_STRINGS' => 'YES',
  'ENABLE_PREVIEWS' => 'YES',
}

app.build_configurations.each do |c|
  c.build_settings.merge!(common).merge!(
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'PRODUCT_BUNDLE_IDENTIFIER' => '$(BUNDLE_ID_PREFIX).lancetta',
    'INFOPLIST_FILE' => 'Config/Speedo-Info.plist',
    # NO: every Pro feature is on and the store is never shown (testing without App
    # Store Connect). YES: the 7-day trial and $2.99 purchase gate Pro as designed.
    'LANCETTA_STORE_ENABLED' => 'NO',
    'INFOPLIST_KEY_CFBundleDisplayName' => 'Lancetta',
    'INFOPLIST_KEY_UIApplicationSceneManifest_Generation' => 'YES',
    'INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents' => 'YES',
    'INFOPLIST_KEY_UILaunchScreen_Generation' => 'YES',
    'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone' =>
      'UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight',
    'ASSETCATALOG_COMPILER_APPICON_NAME' => 'AppIcon',
    'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME' => 'AccentColor',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks'],
  )
end

ext.build_configurations.each do |c|
  c.build_settings.merge!(common).merge!(
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'PRODUCT_BUNDLE_IDENTIFIER' => '$(BUNDLE_ID_PREFIX).lancetta.widgets',
    'INFOPLIST_FILE' => 'Config/SpeedoWidgets-Info.plist',
    'INFOPLIST_KEY_CFBundleDisplayName' => 'Lancetta Widgets',
    'SKIP_INSTALL' => 'YES',
    'APPLICATION_EXTENSION_API_ONLY' => 'YES',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'],
  )
end

proj.save

# Shared scheme so Xcode shows "Speedo" ready to run.
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, nil, launch_target: true)
scheme.save_as(path, 'Speedo', true)

# Run the app against Lancetta.storekit, so the trial and purchase work in Xcode
# without App Store Connect. The path is relative to the project's workspace.
scheme_file = File.join(path, 'xcshareddata', 'xcschemes', 'Speedo.xcscheme')
xml = File.read(scheme_file)
xml.sub!('   </LaunchAction>',
         "      <StoreKitConfigurationFileReference\n" \
         "         identifier = \"../../Lancetta.storekit\">\n" \
         "      </StoreKitConfigurationFileReference>\n" \
         "   </LaunchAction>")
File.write(scheme_file, xml)
puts "Wrote #{path}"
