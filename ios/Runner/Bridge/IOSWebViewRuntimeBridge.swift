import Flutter
import UIKit
import WebKit

/// Installs iOS-only WebKit safeguards before the first real navigation.
final class IOSWebViewRuntimeBridge: NSObject, WKScriptMessageHandler {
  private static let messageName = "YahagiWebViewRuntime"
  private static let canvasPreferenceKey = "yahagi.ios.gameRenderer.canvas2D"
  private var prefersCanvas: Bool { UserDefaults.standard.bool(forKey: Self.canvasPreferenceKey) }
  private weak var viewController: UIViewController?
  private weak var webView: WKWebView?
  private let channel: FlutterMethodChannel
  private var navigationDelegate: IOSGameNavigationDelegate?
  private var script: WKUserScript?
  private var generation = 0

  init(viewController: UIViewController, channel: FlutterMethodChannel) {
    self.viewController = viewController
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getCanvasRenderer":
      result(prefersCanvas)
    case "setCanvasRenderer":
      guard let canvas = call.arguments as? Bool else {
        result(
          FlutterError(
            code: "invalid_argument", message: "Expected renderer preference.", details: nil))
        return
      }
      setCanvasRenderer(canvas, result: result)
    case "prepare":
      generation += 1
      prepare(generation: generation, attempts: 20, result: result)
    case "dispose":
      generation += 1
      detach()
      result(nil)
    case "stopLoading":
      generation += 1
      webView?.stopLoading()
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func prepare(generation: Int, attempts: Int, result: @escaping FlutterResult) {
    guard generation == self.generation else {
      result(
        FlutterError(code: "cancelled", message: "WebView preparation cancelled.", details: nil))
      return
    }
    guard let root = viewController?.view, let target = findWebView(root),
      let delegate = target.navigationDelegate
    else {
      guard attempts > 0 else {
        result(
          FlutterError(
            code: "webview_not_found", message: "Game WebView is not ready.", details: nil))
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
        prepare(generation: generation, attempts: attempts - 1, result: result)
      }
      return
    }
    if target === webView, delegate === navigationDelegate {
      result(prefersCanvas)
      return
    }
    guard let installed = rendererScript(canvas: prefersCanvas) else {
      result(
        FlutterError(
          code: "script_unavailable", message: "WebView compatibility script is missing.",
          details: nil))
      return
    }
    detach()
    let proxy = IOSGameNavigationDelegate(
      delegate: delegate,
      httpFailure: { [weak self] url, status in
        self?.channel.invokeMethod(
          "onMainFrameHttpError",
          arguments: [
            "url": url.absoluteString, "statusCode": status,
          ])
      }
    ) { [weak self] in
      self?.report("webContentProcessTerminated")
    }
    let content = target.configuration.userContentController
    content.add(self, name: Self.messageName)
    content.addUserScript(installed)
    script = installed
    navigationDelegate = proxy
    webView = target
    target.navigationDelegate = proxy
    result(prefersCanvas)
  }

  private func rendererScript(canvas: Bool) -> WKUserScript? {
    let key = FlutterDartProject.lookupKey(forAsset: "assets/scripts/ios_webgl_compatibility.js")
    guard let url = Bundle.main.url(forResource: key, withExtension: nil),
      let source = try? String(contentsOf: url, encoding: .utf8)
    else { return nil }
    return WKUserScript(
      source: "(\(source)\n)(\(canvas));",
      injectionTime: .atDocumentStart, forMainFrameOnly: false)
  }

  private func setCanvasRenderer(_ canvas: Bool, result: FlutterResult) {
    guard canvas != prefersCanvas else {
      result(false)
      return
    }
    if let view = webView, let old = script {
      guard let replacement = rendererScript(canvas: canvas) else {
        result(
          FlutterError(
            code: "script_unavailable", message: "Game renderer script is missing.", details: nil))
        return
      }
      // WebKit exposes only bulk removal. Keep the order and content worlds
      // of the other document-start hooks (including audio and game capture).
      let controller = view.configuration.userContentController
      let scripts = controller.userScripts
      guard let index = scripts.firstIndex(where: { $0 === old || $0.source == old.source }) else {
        result(
          FlutterError(
            code: "renderer_unavailable", message: "Game renderer script is detached.", details: nil
          ))
        return
      }
      // Take a snapshot before removal: the bridged userScripts list can
      // reflect removeAllUserScripts() even after it was read into a local.
      let updated = scripts.enumerated().map { $0.offset == index ? replacement : $0.element }
      controller.removeAllUserScripts()
      updated.forEach { controller.addUserScript($0) }
      script = replacement
    }
    UserDefaults.standard.set(canvas, forKey: Self.canvasPreferenceKey)
    let scheme = webView?.url?.scheme
    result(scheme == "https" || scheme == "http")
  }

  private func detach() {
    if let target = webView {
      // Do not navigate to a blank page during teardown: that creates more
      // navigation/authentication callbacks while the Dart engine is stopping.
      target.stopLoading()
      if target.navigationDelegate === navigationDelegate { target.navigationDelegate = nil }
      let content = target.configuration.userContentController
      content.removeScriptMessageHandler(forName: Self.messageName)
      if let script = script {
        let others = content.userScripts.filter { $0 !== script }
        content.removeAllUserScripts()
        others.forEach { content.addUserScript($0) }
      }
    }
    webView = nil
    navigationDelegate = nil
    script = nil
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.webView === webView,
      let body = message.body as? [String: String],
      let state = body["state"],
      [
        "pixiIOSCompatibilityV1", "pixiExplicitVertexBinding", "pixiCanvasCompatibility",
        "pixiCompatibilityHookUnavailable", "pixiRecoveryInstalled", "pixiRecoveryFailed",
        "pixiCanvasBackingLost",
        "webglContextLost", "webglContextRestored", "webglContextCreationFailed",
      ].contains(state)
    else { return }
    report(state)
  }

  private func report(_ state: String) {
    channel.invokeMethod("onRuntimeEvent", arguments: ["state": state])
  }

  private func findWebView(_ view: UIView) -> WKWebView? {
    if let webView = view as? WKWebView { return webView }
    for child in view.subviews {
      if let found = findWebView(child) { return found }
    }
    return nil
  }
}

/// The app uses system authentication handling, with no custom HTTP auth or
/// certificate override. Complete it natively so engine/scene teardown cannot
/// strand WebKit's completion handler in a pending Pigeon response to Dart.
private final class IOSGameNavigationDelegate: NSObject, WKNavigationDelegate {
  private weak var delegate: WKNavigationDelegate?
  private let processTerminated: () -> Void
  private let httpFailure: (URL, Int) -> Void

  init(
    delegate: WKNavigationDelegate, httpFailure: @escaping (URL, Int) -> Void,
    processTerminated: @escaping () -> Void
  ) {
    self.delegate = delegate
    self.processTerminated = processTerminated
    self.httpFailure = httpFailure
  }

  func webView(
    _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    completionHandler(.performDefaultHandling, nil)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    delegate?.webView?(webView, didStartProvisionalNavigation: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    delegate?.webView?(webView, didFinish: navigation)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    delegate?.webView?(webView, didFail: navigation, withError: error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    delegate?.webView?(webView, didFailProvisionalNavigation: navigation, withError: error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    processTerminated()
    delegate?.webViewWebContentProcessDidTerminate?(webView)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    if delegate?.webView?(
      webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler) == nil
    {
      decisionHandler(.cancel)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    if navigationResponse.isForMainFrame,
      let response = navigationResponse.response as? HTTPURLResponse,
      response.statusCode >= 400, let url = response.url
    {
      httpFailure(url, response.statusCode)
    }
    if delegate?.webView?(
      webView, decidePolicyFor: navigationResponse, decisionHandler: decisionHandler) == nil
    {
      decisionHandler(.cancel)
    }
  }
}
