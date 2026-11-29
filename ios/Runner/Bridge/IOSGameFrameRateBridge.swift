import Flutter
import Foundation
import WebKit

/// Swift native bridge for frame rate management and high refresh rate unlocking on iOS.
///
/// Communicates via `app.yahagi.kancollebrowser/game_frame_rate` MethodChannel.
/// Injects a CreateJS/Ticker hook into all frames of the game WKWebView to toggle between
/// capped 30 FPS, capped 60 FPS, and unlocked ProMotion high refresh rate (up to 120 FPS).
@objc public class IOSGameFrameRateBridge: NSObject, WKScriptMessageHandler {
  private static let messageObjectName = "YahagiFrameRate"
  private static let sampleMaxAgeSeconds: TimeInterval = 3.0

  private weak var viewController: UIViewController?
  private let channel: FlutterMethodChannel

  private weak var contentController: WKUserContentController?
  private weak var attachedWebView: WKWebView?
  private var userScript: WKUserScript?
  private var mode: String?
  private var currentTarget = "fps60"
  private var recording = false
  private var foreground = false
  private var revision = 0
  private var gameFrame: WKFrameInfo?
  private var gameDocument: String?
  private var canonicalGame = false
  private var latestFps: Double?
  private var latestFpsAt = -Double.infinity
  private var latestWindowAt = -Double.infinity
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  @objc public init(viewController: UIViewController?, channel: FlutterMethodChannel) {
    self.viewController = viewController
    self.channel = channel
    super.init()
    foreground = UIApplication.shared.applicationState == .active
    NotificationCenter.default.addObserver(
      self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification,
      object: nil)
  }

  @objc private func didBecomeActive() {
    foreground = true
    updateConfiguration()
  }

  @objc private func willResignActive() {
    foreground = false
    updateConfiguration()
  }

  @objc public func isSupported() -> Bool {
    return true
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(isSupported())
    case "configure":
      guard let args = call.arguments as? [String: Any],
        let mode = args["mode"] as? String
      else {
        result(
          FlutterError(
            code: "invalid_argument",
            message: "Missing 'mode' argument.",
            details: nil
          ))
        return
      }
      configure(mode: mode, result: result)
    case "applyTarget":
      guard let args = call.arguments as? [String: Any],
        let target = args["target"] as? String
      else {
        result(
          FlutterError(
            code: "invalid_argument",
            message: "Missing 'target' argument.",
            details: nil
          ))
        return
      }
      applyTarget(target: target, result: result)
    case "measuredFps":
      result(foreground && uptime - latestFpsAt <= Self.sampleMaxAgeSeconds ? latestFps : nil)
    case "setDiagnosticsEnabled":
      recording = call.arguments as? Bool == true
      updateConfiguration()
      result(nil)
    case "missingDiagnosticSample":
      // Live windows are delivered as they close. Emit a heartbeat only when
      // the foreground monitor would otherwise have no game-side evidence.
      result(
        recording && foreground && uptime - latestWindowAt > 8
          ? snapshot(sample: nil) : nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func configure(mode: String, result: @escaping FlutterResult) {
    guard ["auto", "stable60", "stable30", "highRefresh"].contains(mode) else {
      result(
        FlutterError(code: "invalid_argument", message: "Unknown frame rate mode.", details: nil))
      return
    }
    guard let view = findWKWebViewInApp() ?? attachedWebView else {
      result(
        FlutterError(code: "webview_not_found", message: "Game WebView is not ready.", details: nil)
      )
      return
    }
    if view !== attachedWebView {
      let key = FlutterDartProject.lookupKey(forAsset: "assets/scripts/ios_game_frame_rate.js")
      guard let url = Bundle.main.url(forResource: key, withExtension: nil),
        let source = try? String(contentsOf: url, encoding: .utf8)
      else {
        result(
          FlutterError(
            code: "script_unavailable", message: "Game clock script is missing.", details: nil))
        return
      }
      detach()
      let controller = view.configuration.userContentController
      let script = WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
      controller.add(WeakScriptMessageHandler(delegate: self), name: Self.messageObjectName)
      controller.addUserScript(script)
      userScript = script
      contentController = controller
      attachedWebView = view
      // Also cover a bridge attached after the current main document started.
      view.evaluateJavaScript(source, completionHandler: nil)
    }
    self.mode = mode
    currentTarget = mode == "highRefresh" ? "highRefresh" : (mode == "stable30" ? "fps30" : "fps60")
    updateConfiguration()
    result(nil)
  }

  private func applyTarget(target: String, result: @escaping FlutterResult) {
    guard ["fps30", "fps60", "highRefresh"].contains(target) else {
      result(
        FlutterError(code: "invalid_frame_rate_target", message: "Unknown target.", details: nil))
      return
    }
    if currentTarget != target {
      currentTarget = target
      updateConfiguration()
    }
    result(nil)
  }

  private func updateConfiguration() {
    revision += 1
    latestFps = nil
    latestFpsAt = -.infinity
    latestWindowAt = -.infinity
    sendConfiguration(active: foreground, diagnostics: recording)
  }

  private func sendConfiguration(active: Bool, diagnostics: Bool) {
    guard let view = attachedWebView, let frame = gameFrame, let id = gameDocument else { return }
    let config: [String: Any] = [
      "target": currentTarget, "foreground": active, "recording": diagnostics, "revision": revision,
    ]
    view.callAsyncJavaScript(
      "window.__yahagiIOSGameClock?.configure(id, config);",
      arguments: ["id": id, "config": config], in: frame, in: .page, completionHandler: nil)
  }

  private func snapshot(sample: [String: Any]?, ageMs: Double? = nil) -> [String: Any] {
    let process = ProcessInfo.processInfo
    let thermal: String
    switch process.thermalState {
    case .nominal: thermal = "nominal"
    case .fair: thermal = "fair"
    case .serious: thermal = "serious"
    case .critical: thermal = "critical"
    @unknown default: thermal = "unknown"
    }
    var data: [String: Any] = [
      "fresh": sample != nil, "mode": mode as Any? ?? NSNull(),
      "requestedTarget": mode == nil ? NSNull() as Any : currentTarget,
      "lowPowerMode": process.isLowPowerModeEnabled, "thermalState": thermal,
    ]
    if let sample = sample {
      data["sample"] = sample
      data["sampleAgeMs"] = ageMs
    }
    return data
  }

  public func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.webView === attachedWebView, userContentController === contentController,
      let body = message.body as? [String: Any], let id = body["id"] as? String,
      !id.isEmpty, id.count <= 100
    else { return }
    switch body["kind"] as? String {
    case "ready":
      let canonical = body["gamePath"] as? Bool == true
      // Prefer the /kcs2 game iframe to an unrelated CreateJS gadget.
      guard canonical || !canonicalGame else { return }
      if id != gameDocument { sendConfiguration(active: false, diagnostics: false) }
      gameFrame = message.frameInfo
      gameDocument = id
      canonicalGame = canonical
      updateConfiguration()
    case "gone" where id == gameDocument:
      gameDocument = nil
      gameFrame = nil
      canonicalGame = false
      updateConfiguration()
    case "sample", "window":
      guard id == gameDocument, foreground, body["target"] as? String == currentTarget,
        body["revision"] as? Int == revision,
        let endedAt = body["endedAtMs"] as? Double
      else { return }
      let ageMs = Date().timeIntervalSince1970 * 1000 - endedAt
      guard ageMs.isFinite, ageMs >= -10, ageMs <= Self.sampleMaxAgeSeconds * 1000 else { return }
      if body["kind"] as? String == "sample" {
        if let fps = body["fps"] as? Double, fps.isFinite, fps >= 0 {
          latestFps = fps
          latestFpsAt = uptime - max(0, ageMs) / 1000
        }
      } else if recording {
        var sample: [String: Any] = ["target": currentTarget, "visible": true]
        sample["tickerPaused"] = body["tickerPaused"] as? Bool
        for key in [
          "fps", "configuredFps", "rafFps", "renderFps", "renderP95Ms",
          "renderMaxGapMs", "sampleDurationMs",
        ] {
          if let value = body[key] as? Double, value.isFinite, value >= 0 {
            sample[key] = value
          }
        }
        latestWindowAt = uptime
        channel.invokeMethod(
          "gameLoopSample", arguments: snapshot(sample: sample, ageMs: max(0, ageMs)))
      }
    default: break
    }
  }

  // MARK: - WKWebView Resolution
  private func findWKWebView(in view: UIView) -> WKWebView? {
    if let wkWebView = view as? WKWebView {
      return wkWebView
    }
    for subview in view.subviews {
      if let found = findWKWebView(in: subview) {
        return found
      }
    }
    return nil
  }

  private func findWKWebViewInApp() -> WKWebView? {
    if let root = viewController?.view, let found = findWKWebView(in: root) {
      return found
    }
    if #available(iOS 13.0, *) {
      for scene in UIApplication.shared.connectedScenes {
        if let windowScene = scene as? UIWindowScene {
          for window in windowScene.windows {
            if let found = findWKWebView(in: window) {
              return found
            }
          }
        }
      }
    }
    return nil
  }

  private func detach() {
    sendConfiguration(active: false, diagnostics: false)
    if let controller = contentController {
      controller.removeScriptMessageHandler(forName: Self.messageObjectName)
      if let script = userScript {
        let others = controller.userScripts.filter { $0 !== script }
        controller.removeAllUserScripts()
        others.forEach { controller.addUserScript($0) }
      }
    }
    gameDocument = nil
    gameFrame = nil
    canonicalGame = false
    contentController = nil
    attachedWebView = nil
    userScript = nil
    updateConfiguration()
  }

  public func dispose() {
    NotificationCenter.default.removeObserver(self)
    detach()
  }
}

/// Helper proxy to prevent WKUserContentController from retaining WKScriptMessageHandler strongly.
private class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  private weak var delegate: WKScriptMessageHandler?

  init(delegate: WKScriptMessageHandler) {
    self.delegate = delegate
    super.init()
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    delegate?.userContentController(userContentController, didReceive: message)
  }
}
