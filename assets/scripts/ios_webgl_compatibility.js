/* yahagi-ios-webgl-compatibility-v3 */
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

  // Pixi 4.8 keeps the renderer ID across context restores. Its own restore
  // rebuilds the programs but leaves per-object geometry and pooled buffers
  // under that ID. An old Graphics draw can then use the preceding sprite's
  // indices and interpret its UVs as red/green vertex colors.
  const renewedGeometry = new WeakMap();
  function resetGeometry(renderer) {
    const {graphics, mesh, particle} = renderer.plugins;
    if (graphics?.graphicsDataPool) graphics.graphicsDataPool.length = 0;
    const installed = renewedGeometry.has(renderer);
    renewedGeometry.set(renderer, new WeakSet());
    if (installed) return;

    // Invalidate once, on first use, including off-stage objects and stencil
    // masks. Keep other renderers' entries and never retain the scene graph.
    const guard = (plugin, method, key) => {
      const original = plugin?.[method];
      if (typeof original !== 'function') return;
      plugin[method] = function(object) {
        const cache = object?.[key];
        const renewed = renewedGeometry.get(renderer);
        if (cache && !renewed.has(cache)) {
          delete cache[renderer.CONTEXT_UID];
          renewed.add(cache);
        }
        return original.apply(this, arguments);
      };
    };
    guard(graphics, 'render', '_webGL');
    guard(graphics, 'updateGraphics', '_webGL');
    guard(mesh, 'render', '_glDatas');
    guard(particle, 'render', '_glBuffers');
  }

  function prepareRestore(renderer) {
    resetGeometry(renderer);
    renderer.currentRenderer = renderer.emptyRenderer;
    renderer.state.nativeVaoExtension = renderer.gl.getExtension('OES_vertex_array_object');
    const manager = renderer.textureManager;
    // removeAll() only clears _glTextures. The old manager would otherwise
    // receive every later upload and keep its entire texture list alive.
    for (const texture of manager._managedTextures || []) {
      if (!texture) continue;
      texture.off('update', manager.updateTexture, manager);
      texture.off('dispose', manager.destroyTexture, manager);
      if (texture._glRenderTargets) delete texture._glRenderTargets[renderer.CONTEXT_UID];
    }
    const filters = renderer.filterManager;
    if (filters?.onContextChange) renderer.off('context', filters.onContextChange, filters);
  }

  function installRecovery(pixi) {
    const text = pixi.Text?.prototype;
    const display = pixi.DisplayObject?.prototype;
    const webgl = pixi.WebGLRenderer?.prototype;
    const canvas = pixi.CanvasRenderer?.prototype;
    const sprite = pixi.CanvasSpriteRenderer?.prototype;
    // The recovery hooks below rely on Pixi 4.8 internals. Leave other
    // versions and partial builds on the existing renderer selection path.
    if (!/^4\.8\./.test(pixi.VERSION) || !display || !pixi.utils?.BaseTextureCache ||
        ![text?.updateText, pixi.Texture?.addToCache, pixi.BaseTexture?.removeFromCache,
          webgl?.handleContextRestored, canvas?.render, sprite?.render]
          .every(method => typeof method === 'function')) {
      report('pixiCompatibilityHookUnavailable');
      return;
    }

    let renewed = null;
    const firstUse = key => {
      if (!renewed || !key || renewed.has(key)) return false;
      renewed.add(key);
      return true;
    };
    function invalidateBitmaps() {
      renewed = new WeakSet();
      // Pixi's fast rectangles are tinted copies of this offscreen canvas.
      const white = pixi.Texture.WHITE?.baseTexture?.source;
      const ctx = white?.getContext?.('2d');
      if (ctx) {
        // Reset state too: a restarted backend may have reverted to black
        // while the JS context still thinks its fillStyle is already white.
        white.width = white.width;
        ctx.fillStyle = '#fff';
        ctx.fillRect(0, 0, white.width, white.height);
      }
    }

    const updateText = text.updateText;
    text.updateText = function() {
      if (firstUse(this.canvas)) this.dirty = true;
      return updateText.apply(this, arguments);
    };

    // Pixi 4 caches even private, generated Text canvases globally. A label
    // removed without destroy() would pin its backing store indefinitely.
    const add = pixi.Texture.addToCache;
    pixi.Texture.addToCache = function(texture, id) {
      const base = texture?.baseTexture;
      if (typeof id === 'string' && /^text_\d+$/.test(id) && id === base?.source?._pixiId &&
          pixi.utils.BaseTextureCache[id] === base) {
        pixi.BaseTexture.removeFromCache(id);
        return;
      }
      return add.apply(this, arguments);
    };

    for (const method of ['_initCachedDisplayObject', '_initCachedDisplayObjectCanvas']) {
      const init = display[method];
      if (typeof init !== 'function') continue;
      display[method] = function() {
        if (firstUse(this._cacheData) && this._cacheData.sprite) {
          this.cacheAsBitmap = false;
          this.cacheAsBitmap = true;
        }
        return init.apply(this, arguments);
      };
    }

    const restore = webgl.handleContextRestored;
    webgl.handleContextRestored = function() {
      try {
        prepareRestore(this);
        invalidateBitmaps();
      } catch (_) {
        report('pixiRecoveryFailed');
      }
      return restore.apply(this, arguments);
    };

    monitorCanvas(canvas, invalidateBitmaps);
    const draw = sprite.render;
    sprite.render = function(item) {
      if (item.tint !== 0xffffff && firstUse(item._texture)) {
        item._texture.tintCache = null;
        item._texture._updateID++;
      }
      return draw.apply(this, arguments);
    };
    report('pixiRecoveryInstalled');
  }

  function monitorCanvas(canvas, invalidateBitmaps) {
    // A WebKit GPU process restart can silently clear *all* Canvas 2D
    // backing stores, including detached text canvases, without dispatching
    // contextrestored. Check only our own opaque pixel on visible 2D frames.
    let probe, armed = false, lastFrame = 0, nextCheck = 0, reported = false;
    function checkCanvas() {
      if (!probe) {
        const pixel = document.createElement('canvas');
        pixel.width = pixel.height = 1;
        probe = pixel.getContext('2d');
        if (!probe) return;
      }
      if (armed && probe.getImageData(0, 0, 1, 1).data[3] === 0) {
        armed = false;
        invalidateBitmaps();
        report('pixiCanvasBackingLost');
      }
      if (!armed) {
        probe.fillRect(0, 0, 1, 1);
        armed = probe.getImageData(0, 0, 1, 1).data[3] === 255;
      }
    }
    const render = canvas.render;
    canvas.render = function(stage, target) {
      if (!target && !document.hidden) {
        const now = performance.now();
        if (now >= nextCheck || now - lastFrame > 250) {
          nextCheck = now + 1000;
          try {
            checkCanvas();
          } catch (_) {
            if (!reported) report('pixiRecoveryFailed');
            reported = true;
          }
        }
        lastFrame = now;
      }
      return render.apply(this, arguments);
    };
    document.addEventListener('contextrestored', invalidateBitmaps, true);
  }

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
      } else {
        settings.CAN_UPLOAD_SAME_BUFFER = false;
        settings.PRECISION_FRAGMENT = 'highp';
        const vao = pixi.glCore?.VertexArrayObject;
        if (gameDocument && /^4\./.test(pixi.VERSION) && typeof vao?.FORCE_NATIVE === 'boolean') {
          // Bypass OES_vertex_array_object while retaining multi-texture batching.
          vao.FORCE_NATIVE = true;
          report('pixiExplicitVertexBinding');
        } else {
          report('pixiIOSCompatibilityV1');
        }
      }
      if (gameDocument) installRecovery(pixi);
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
