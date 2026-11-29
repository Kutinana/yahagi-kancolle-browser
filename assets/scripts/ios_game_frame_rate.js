/* iOS game clock control and passive main-canvas diagnostics. */
(() => {
  'use strict';
  if (window.__yahagiIOSGameClock) return;
  const bridge = window.webkit?.messageHandlers?.YahagiFrameRate;
  if (!bridge) return;

  const gamePath = /^\/kcs2(?:\/|$)/i.test(location.pathname);
  const id = performance.timeOrigin + '-' + Math.random().toString(36).slice(2);
  const post = (kind, fields = {}) => bridge.postMessage({kind, id, endedAtMs: Date.now(), ...fields});
  const getTicker = () => window.createjs?.Ticker;
  const ticks = ticker => ticker?._inited === false ? null : ticker?.getTicks?.();
  let target = 'fps60', recording = false, foreground = true, inPage = true;
  let registered = false, revision = -1;
  const visible = () => foreground && inPage && !document.hidden;

  // CreateJS 0.6.2 otherwise starts each interval at the last dispatched tick.
  // Keep the fractional phase at 80/90 Hz; allow slightly early 60 Hz callbacks.
  let clockTicker = null, originalSynch = null, wrapper = null, deadline = null;
  function bindClock(ticker) {
    if (ticker === clockTicker) return;
    if (clockTicker && wrapper && clockTicker._handleSynch === wrapper) {
      clockTicker._handleSynch = originalSynch;
    }
    clockTicker = ticker;
    wrapper = null;
    deadline = null;
    if (!ticker || !['_handleSynch', '_setupTick', '_getTime', '_tick']
        .every(key => typeof ticker[key] === 'function') || !ticker.RAF_SYNCHED) return;
    const original = ticker._handleSynch;
    originalSynch = original;
    let last = null, start = null, period = null;
    wrapper = function() {
      const interval = ticker._interval;
      if (target !== 'fps60' || ticker.timingMode !== ticker.RAF_SYNCHED ||
          !(interval > 0) || !Number.isFinite(interval)) {
        return original.apply(this, arguments);
      }
      ticker._timerId = null;
      ticker._setupTick();
      const now = ticker._getTime();
      if (deadline === null || last === null || now < last || now - last > 250 ||
          start !== ticker._startTime || period !== interval) deadline = now;
      last = now;
      start = ticker._startTime;
      period = interval;
      if (now + Math.min(2.5, interval * 0.15) < deadline) return;
      deadline += interval * (1 + Math.floor(Math.max(0, now - deadline) / interval));
      ticker._tick();
    };
    try { ticker._handleSynch = wrapper; } catch (_) { wrapper = null; }
  }

  function applyTarget() {
    const ticker = getTicker();
    bindClock(ticker);
    if (!ticker) return;
    if (target === 'highRefresh') {
      if (ticker.RAF) ticker.timingMode = ticker.RAF;
      return;
    }
    const fps = target === 'fps30' ? 30 : 60;
    if (Math.abs(ticker.framerate - fps) > 0.001) ticker.framerate = fps;
    ticker.timingMode = fps === 30 ? ticker.TIMEOUT : (ticker.RAF_SYNCHED || ticker.TIMEOUT);
  }

  let measuring = false, rafId = null, canvas = null, seenRender = false;
  let windowStart, windowTicker, firstTick, rafCount, renders, renderGaps, maxGap;
  let lastRender = null, previousTicks = null, previousTicker = null;
  const hooks = new Map();
  function resetWindow(now = performance.now()) {
    windowStart = now;
    windowTicker = getTicker();
    firstTick = ticks(windowTicker);
    rafCount = renders = maxGap = 0;
    renderGaps = [];
  }

  function onRaf() {
    rafCount++;
    rafId = requestAnimationFrame(onRaf);
  }

  function observeRenderer(proto) {
    if (!proto || typeof proto.render !== 'function' || hooks.has(proto)) return;
    const original = proto.render;
    // Pixi versions can inherit the same render method on two prototypes.
    for (const hook of hooks.values()) if (hook.wrapped === original) return;
    const descriptor = Object.getOwnPropertyDescriptor(proto, 'render');
    const wrapped = function(stage, renderTexture) {
      const result = original.apply(this, arguments);
      if (measuring && renderTexture == null && canvas && this.view === canvas) {
        const now = performance.now();
        if (lastRender !== null) {
          const gap = now - lastRender;
          maxGap = Math.max(maxGap, gap);
          if (renderGaps.length < 2048) renderGaps.push(gap);
        }
        lastRender = now;
        seenRender = true;
        renders++;
      }
      return result;
    };
    try {
      proto.render = wrapped;
      if (proto.render === wrapped) hooks.set(proto, {wrapped, descriptor});
    } catch (_) { /* Leave read-only renderers untouched. */ }
  }

  function syncMeter() {
    const enable = recording && visible() && registered;
    if (enable !== measuring) {
      measuring = enable;
      lastRender = null;
      seenRender = false;
      resetWindow();
      if (enable) rafId = requestAnimationFrame(onRaf);
      else {
        if (rafId !== null) cancelAnimationFrame(rafId);
        rafId = null;
        for (const [proto, hook] of hooks) {
          if (proto.render !== hook.wrapped) continue;
          if (hook.descriptor) Object.defineProperty(proto, 'render', hook.descriptor);
          else delete proto.render;
        }
        hooks.clear();
      }
    }
    if (!enable) return;
    const main = document.querySelector('#game canvas, canvas#game') || document.querySelector('canvas');
    if (canvas !== main || getTicker() !== windowTicker) {
      canvas = main;
      seenRender = false;
      lastRender = null;
      resetWindow();
    }
    observeRenderer(window.PIXI?.WebGLRenderer?.prototype);
    observeRenderer(window.PIXI?.CanvasRenderer?.prototype);
  }

  function reportWindow(ticker, now) {
    const duration = now - windowStart;
    if (!measuring || duration < 4750) return;
    const count = ticks(ticker);
    const configured = ticker?.framerate;
    const validTicks = Number.isFinite(count) && Number.isFinite(firstTick) && count >= firstTick;
    renderGaps.sort((a, b) => a - b);
    post('window', {
      target, revision, visible: true, tickerPaused: ticker?.paused === true,
      sampleDurationMs: duration,
      configuredFps: Number.isFinite(configured) ? Math.round(configured * 1000) / 1000 : null,
      fps: validTicks ? (count - firstTick) * 1000 / duration : null,
      rafFps: rafCount * 1000 / duration,
      renderFps: seenRender ? renders * 1000 / duration : null,
      renderP95Ms: renderGaps.length ? renderGaps[Math.ceil(renderGaps.length * 0.95) - 1] : null,
      // Include an as-yet unfinished stall crossing the reporting boundary.
      renderMaxGapMs: seenRender ? Math.max(maxGap, now - lastRender) : null,
    });
    resetWindow(now);
  }

  function resetObservation() {
    deadline = previousTicks = lastRender = null;
    seenRender = false;
    resetWindow();
    syncMeter();
  }
  window.__yahagiIOSGameClock = {
    configure(documentId, config) {
      if (documentId !== id || config.revision < revision || !['fps30', 'fps60', 'highRefresh'].includes(config.target)) return;
      const changed = target !== config.target || foreground !== config.foreground ||
        recording !== config.recording || revision !== config.revision;
      revision = config.revision;
      target = config.target;
      foreground = config.foreground;
      recording = config.recording;
      if (changed) resetObservation();
      applyTarget();
    },
  };
  function register() {
    // A /kcs2 shell may contain the game in another iframe.
    if (!registered && inPage && getTicker() && (gamePath || document.querySelector('canvas'))) {
      registered = true;
      post('ready', {gamePath});
    }
  }
  document.addEventListener('visibilitychange', resetObservation);
  window.addEventListener('pagehide', () => {
    inPage = false;
    if (registered) post('gone');
    registered = false;
    resetObservation();
  });
  window.addEventListener('pageshow', () => {
    inPage = true;
    register();
    resetObservation();
  });
  register();
  window.setInterval(() => {
    register();
    if (!registered || revision < 0 || !visible()) return;
    applyTarget();
    syncMeter();
    const ticker = getTicker();
    const count = ticks(ticker);
    if (previousTicker === ticker && Number.isFinite(previousTicks) && count > previousTicks &&
        !ticker.paused && typeof ticker.getMeasuredFPS === 'function') {
      const fps = ticker.getMeasuredFPS();
      if (Number.isFinite(fps) && fps >= 0) post('sample', {target, revision, fps});
    }
    previousTicker = ticker;
    previousTicks = count;
    reportWindow(ticker, performance.now());
  }, 1000);
})();
