/* yahagi-ios-webgl-compatibility-v2 */
(preferCanvas => {
  'use strict';
  const host = location.hostname.toLowerCase();
  if (location.protocol !== 'https:' || (location.port && location.port !== '443') ||
      !(host === 'ooi.moe' || ['dmm.com', 'dmm.co.jp', 'kancolle-server.com'].some(
        root => host === root || host.endsWith('.' + root)))) return;
  if (window.__yahagiIOSWebGLCompatibilityInstalled) return;
  window.__yahagiIOSWebGLCompatibilityInstalled = true;

  const report = state => {
    try {
      window.webkit.messageHandlers.YahagiWebViewRuntime.postMessage({state});
    } catch (_) {}
  };
  const patched = new WeakSet();
  const gameDocument = /^\/kcs2(?:\/|$)/i.test(location.pathname);
  const apply = pixi => {
    const settings = pixi && pixi.settings;
    if (!settings || patched.has(settings) ||
        typeof settings.CAN_UPLOAD_SAME_BUFFER !== 'boolean' ||
        typeof settings.PRECISION_FRAGMENT !== 'string') return;
    // Preserve Pixi's iOS buffer path even with a desktop UA/platform. Use the
    // fragment precision recommended by Pixi for Apple GPUs, before shaders exist.
    patched.add(settings);
    try {
      // Pixi 4's autoDetectRenderer consults this shared helper when the game
      // supplies forceCanvas:false under its desktop UA. Leave the UA, audio
      // detection and the browser's WebGL APIs intact.
      if (preferCanvas && gameDocument && /^4\./.test(pixi.VERSION) &&
          typeof pixi.CanvasRenderer === 'function' && typeof pixi.utils?.isWebGLSupported === 'function') {
        pixi.utils.isWebGLSupported = () => false;
        report('pixiCanvasCompatibility');
        return;
      }
      settings.CAN_UPLOAD_SAME_BUFFER = false;
      settings.PRECISION_FRAGMENT = 'highp';
      const vao = pixi.glCore?.VertexArrayObject;
      if (gameDocument && /^4\./.test(pixi.VERSION) && typeof vao?.FORCE_NATIVE === 'boolean') {
        // In Pixi 4 this flag bypasses OES_vertex_array_object. Sprite batches
        // and graphics masks then rebind their vertex attributes when switching
        // buffers, while retaining WebGL and multi-texture batching.
        vao.FORCE_NATIVE = true;
        report('pixiExplicitVertexBinding');
      } else {
        report('pixiIOSCompatibilityV1');
      }
    } catch (_) {
      report('pixiCompatibilityHookUnavailable');
    }
  };

  // Pixi 4's UMD bundle assigns its complete namespace before the game creates
  // its renderer. A timer/onload hook can miss that first shader compilation.
  const descriptor = Object.getOwnPropertyDescriptor(window, 'PIXI');
  if (!descriptor || (descriptor.configurable && 'value' in descriptor && descriptor.writable)) {
    let pixi = window.PIXI;
    Object.defineProperty(window, 'PIXI', {
      configurable: true,
      enumerable: descriptor ? descriptor.enumerable : true,
      get() { apply(pixi); return pixi; },
      set(value) { pixi = value; apply(value); },
    });
    apply(pixi);
  } else {
    report('pixiCompatibilityHookUnavailable');
  }

  // These events do not bubble. Observe in the capture phase without cancelling
  // them: Pixi remains responsible for restoring its own GPU resources.
  for (const [event, state] of [
    ['webglcontextlost', 'webglContextLost'],
    ['webglcontextrestored', 'webglContextRestored'],
    ['webglcontextcreationerror', 'webglContextCreationFailed'],
  ]) {
    document.addEventListener(event, () => report(state), true);
  }
})
