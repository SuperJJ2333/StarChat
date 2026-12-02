import Flutter
import UIKit
import CloudKit
import Darwin
import UserNotifications

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
    guard let windowScene = scene as? UIWindowScene,
          let app = UIApplication.shared.delegate as? AppDelegate else { return }
    guard let engine = app.startSharedEngine() else {
      let fallback = UIWindow(windowScene: windowScene)
      let screen = UIViewController()
      let message = UILabel()
      message.backgroundColor = .systemBackground
      message.textColor = .label
      message.numberOfLines = 0
      message.textAlignment = .center
      message.text = "畅聊启动失败（CF-E01）\n请重新打开，仍失败请联系支持。\n请保留应用和数据。"
      screen.view = message
      fallback.rootViewController = screen
      self.window = fallback
      fallback.makeKeyAndVisible()
      return
    }
    let firstAttachment = engine.viewController == nil
    if firstAttachment { CFLaunch.scene.mark() }
    for context in connectionOptions.urlContexts {
      _ = app.distributionOpenLink.consume(context.url)
    }
    let window = UIWindow(windowScene: windowScene)
    // Reattach the same engine that may have been running for a PushKit launch.
    let controller = engine.viewController ?? FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    if firstAttachment {
      controller.setFlutterViewDidRenderCallback { CFLaunch.rendered.mark() }
    }
    window.rootViewController = controller
    self.window = window
    window.isUserInteractionEnabled = windowScene.activationState == .foregroundActive
    registerSceneLifeCycle(with: engine)
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    window.makeKeyAndVisible()
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    guard let app = UIApplication.shared.delegate as? AppDelegate else {
      super.scene(scene, openURLContexts: contexts)
      return
    }
    let remaining = Set(contexts.filter { !app.distributionOpenLink.consume($0.url) })
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    window?.isUserInteractionEnabled = false
    window?.endEditing(true)
    super.sceneWillResignActive(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    window?.isUserInteractionEnabled = true
    (UIApplication.shared.delegate as? AppDelegate)?.resumeMessageNotificationRouting()
  }
}

final class IOSDistributionOpenLink: NSObject, FlutterSceneLifeCycleDelegate {
  private(set) var ticket: String?
  private var channel: FlutterMethodChannel?

  static func ownsColdURLs(_ urls: [URL], hasOtherAction: Bool) -> Bool {
    !hasOtherAction && !urls.isEmpty && urls.allSatisfy { $0.scheme == "chatflow-install" }
  }

  // Flutter otherwise waits three seconds for its first frame and can send
  // an unhandled cold URL back to iOS. Our SceneDelegate already captured it.
  @objc(scene:willConnectToSession:options:)
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options: UIScene.ConnectionOptions?) -> Bool {
    guard let options = options else { return false }
    let otherAction = !options.userActivities.isEmpty || options.shortcutItem != nil ||
      options.notificationResponse != nil || options.handoffUserActivityType != nil ||
      options.cloudKitShareMetadata != nil
    return Self.ownsColdURLs(options.urlContexts.map { $0.url }, hasOtherAction: otherAction)
  }

  func consume(_ url: URL) -> Bool {
    guard url.scheme == "chatflow-install" else { return false }
    let raw = url.absoluteString
    let prefix = "chatflow-install://open#"
    if raw.hasPrefix(prefix) {
      let fragment = raw.dropFirst(prefix.count)
      if fragment.utf8.count == 64 && fragment.utf8.allSatisfy({
        (48...57).contains($0) || (97...102).contains($0)
      }) {
        ticket = String(fragment)
        channel?.invokeMethod("linkAvailable", arguments: nil)
      }
    }
    return true
  }

  func saved(_ value: String?) {
    if value == ticket { ticket = nil }
  }

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "chatflow/distribution_opens", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "context":
        guard IOSMessageNavigationGate.allows(
          applicationState: UIApplication.shared.applicationState,
          sceneStates: UIApplication.shared.connectedScenes.map { $0.activationState }
        ), let rawBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           let build = Int(rawBuild), build > 0 else {
          result(nil); return
        }
        do {
          let manager = FileManager.default
          var directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
              appropriateFor: nil, create: true).appendingPathComponent("distribution-opens", isDirectory: true)
          try manager.createDirectory(at: directory, withIntermediateDirectories: true,
              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try directory.setResourceValues(values)
          var data: [String: Any] = ["directory": directory.path, "build": build]
          data["model"] = Self.hardwareModel()
          data["ticket"] = self.ticket
          result(data)
        } catch {
          result(FlutterError(code: "unavailable", message: "Installation information unavailable", details: nil))
        }
      case "ticketSaved":
        self.saved(call.arguments as? String)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func hardwareModel() -> String? {
    #if targetEnvironment(simulator)
    if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return model }
    #endif
    var info = utsname()
    guard uname(&info) == 0 else { return nil }
    return withUnsafeBytes(of: &info.machine) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
  }
}
