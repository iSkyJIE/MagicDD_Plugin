require_relative 'node_modules/@capacitor/ios/scripts/pods_helpers'

platform :ios, '16.0'

# Static linking on purpose: the Capacitor pods link statically INTO
# MagicDDPlugin.framework, so the plugin ships as one framework with no
# nested frameworks to embed and no rpath games. (Capacitor iOS has no
# Package.swift — CocoaPods is the only supported integration.)
# The Capacitor podspec declares native-bridge.js as a resource; with
# static linking CocoaPods copies pod resources into the linking target,
# and Capacitor loads native-bridge.js via Bundle(for:) — i.e. this
# framework's bundle — so the bridge finds it.
use_frameworks! :linkage => :static

# workaround to avoid Xcode caching of Pods that requires
# Product -> Clean Build Folder after new Cordova plugins installed
# Requires CocoaPods 1.6 or newer
install! 'cocoapods', :disable_input_output_paths => true

def capacitor_pods
  pod 'Capacitor', :path => 'node_modules/@capacitor/ios'
  pod 'CapacitorCordova', :path => 'node_modules/@capacitor/ios'
  # NOTE: CapacitorCommunityMedia is deliberately NOT listed: its iOS
  # class does not conform to CAPBridgedPlugin (no jsName/pluginMethods),
  # so it cannot be registered, and Mori's JS never calls its methods.
  pod 'CapacitorApp', :path => 'node_modules/@capacitor/app'
  pod 'CapacitorClipboard', :path => 'node_modules/@capacitor/clipboard'
  pod 'CapacitorFilesystem', :path => 'node_modules/@capacitor/filesystem'
  pod 'CapacitorHaptics', :path => 'node_modules/@capacitor/haptics'
  pod 'CapacitorNetwork', :path => 'node_modules/@capacitor/network'
  pod 'CapacitorShare', :path => 'node_modules/@capacitor/share'
  pod 'CapgoCapacitorNativeBiometric', :path => 'node_modules/@capgo/capacitor-native-biometric'
end

target 'MagicDDPlugin' do
  capacitor_pods
end

post_install do |installer|
  assertDeploymentTarget(installer)
end
