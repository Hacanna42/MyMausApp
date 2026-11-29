import CoreHaptics
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var haptics: Haptics?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MyMausHaptics") {
      haptics = Haptics(messenger: registrar.messenger())
    }
  }
}

/// A firmer tick than UIKit's heavy impact: a tap at 80% of full strength with
/// a short rumble behind it. Without Core Haptics the app falls back to the
/// impact.
final class Haptics {
  private let channel: FlutterMethodChannel
  private var engine: CHHapticEngine?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "mymaus/haptics", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "strongTick" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self?.strongTick() ?? false)
    }
  }

  private func strongTick() -> Bool {
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return false }
    do {
      if engine == nil {
        let started = try CHHapticEngine()
        started.isAutoShutdownEnabled = true
        started.resetHandler = { [weak self] in self?.engine = nil }
        engine = started
      }
      guard let engine else { return false }
      try engine.start()
      let strength = CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.8)
      let pattern = try CHHapticPattern(
        events: [
          CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [strength, CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.6)],
            relativeTime: 0
          ),
          CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [strength, CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)],
            relativeTime: 0,
            duration: 0.06
          ),
        ],
        parameters: []
      )
      try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
      return true
    } catch {
      return false
    }
  }
}
