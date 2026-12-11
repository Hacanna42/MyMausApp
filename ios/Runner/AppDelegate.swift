import CoreHaptics
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var haptics: Haptics?
  private let notifications = PhoneNotifications()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    UNUserNotificationCenter.current().delegate = self
    return launched
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MyMausHaptics") {
      haptics = Haptics(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MyMausNotifications") {
      notifications.register(messenger: registrar.messenger())
    }
  }

  func openPhoneNotification(_ response: UNNotificationResponse) -> Bool {
    notifications.open(response.notification.request.content.userInfo)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if PhoneNotifications.owns(notification.request.content.userInfo) {
      completionHandler([.banner, .list, .sound])
    } else {
      super.userNotificationCenter(center, willPresent: notification, withCompletionHandler: completionHandler)
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       openPhoneNotification(response) {
      completionHandler()
    } else {
      super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
    }
  }
}

private final class PhoneNotifications {
  private static let payloadKey = "mymaus.target"
  private let center = UNUserNotificationCenter.current()
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var initialTarget: [String: Any]?
  private var posting: [String: [String: Any]] = [:]
  private var dismissedWhilePosting = Set<String>()

  static func owns(_ userInfo: [AnyHashable: Any]) -> Bool {
    userInfo[payloadKey] is [String: Any]
  }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mymaus/notifications", binaryMessenger: messenger)
    self.channel = channel
    ready = false
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "enabled":
        center.getNotificationSettings { settings in
          DispatchQueue.main.async {
            result([.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus))
          }
        }
      case "request":
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
          DispatchQueue.main.async { result(granted) }
        }
      case "openSettings":
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return result(false) }
        UIApplication.shared.open(url) { result($0) }
      case "show":
        if let data = call.arguments as? [String: Any] { show(data) }
        result(nil)
      case "dismissRead":
        if let data = call.arguments as? [String: Any] { dismissRead(data) }
        result(nil)
      case "takeInitial":
        ready = true
        result(initialTarget)
        initialTarget = nil
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func open(_ userInfo: [AnyHashable: Any]) -> Bool {
    guard let target = userInfo[Self.payloadKey] as? [String: Any] else { return false }
    DispatchQueue.main.async {
      if self.ready {
        self.channel?.invokeMethod("open", arguments: target)
      } else {
        self.initialTarget = target
      }
    }
    return true
  }

  private func show(_ data: [String: Any]) {
    guard let origin = data["origin"] as? String,
          let id = data["id"] as? String,
          let title = data["title"] as? String else { return }
    let identifier = "\(origin)/\(id)"
    guard posting[identifier] == nil else { return }
    let target = data.filter {
      ["origin", "thread", "bot", "group", "messageId", "receivedAt", "question", "channel"].contains($0.key)
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.subtitle = data["sender"] as? String ?? ""
    content.body = data["body"] as? String ?? ""
    content.sound = .default
    content.userInfo = [Self.payloadKey: target]

    posting[identifier] = target
    center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { _ in
      DispatchQueue.main.async {
        self.posting.removeValue(forKey: identifier)
        if self.dismissedWhilePosting.remove(identifier) != nil {
          self.center.removePendingNotificationRequests(withIdentifiers: [identifier])
          self.center.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
      }
    }
  }

  private func dismissRead(_ data: [String: Any]) {
    guard let origin = data["origin"] as? String,
          let thread = data["thread"] as? String else { return }
    let through = (data["through"] as? NSNumber)?.int64Value ?? 0
    let questions = Set(data["questions"] as? [String] ?? [])
    func matches(_ target: [String: Any]) -> Bool {
      guard target["origin"] as? String == origin, target["thread"] as? String == thread else { return false }
      if target["question"] as? Bool == true {
        return (target["messageId"] as? String).map(questions.contains) ?? false
      }
      return target["channel"] as? String == "chat" && through > 0
        && ((target["receivedAt"] as? NSNumber)?.int64Value ?? Int64.max) <= through
    }
    func identifier(_ request: UNNotificationRequest) -> String? {
      guard let target = request.content.userInfo[Self.payloadKey] as? [String: Any],
            matches(target) else { return nil }
      return request.identifier
    }
    dismissedWhilePosting.formUnion(posting.compactMap { matches($0.value) ? $0.key : nil })
    center.getPendingNotificationRequests { pending in
      self.center.removePendingNotificationRequests(withIdentifiers: pending.compactMap(identifier))
      self.center.getDeliveredNotifications { delivered in
        self.center.removeDeliveredNotifications(withIdentifiers: delivered.compactMap { identifier($0.request) })
      }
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
