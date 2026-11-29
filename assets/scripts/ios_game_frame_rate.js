/* iOS game clock control. */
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
  let target = 'fps60', foreground = true, inPage = true;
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

  let previousTicks = null, previousTicker = null;
  function resetObservation() {
    deadline = previousTicks = null;
  }
  window.__yahagiIOSGameClock = {
    configure(documentId, config) {
      if (documentId !== id || config.revision < revision || !['fps30', 'fps60', 'highRefresh'].includes(config.target)) return;
      const changed = target !== config.target || foreground !== config.foreground ||
        revision !== config.revision;
      revision = config.revision;
      target = config.target;
      foreground = config.foreground;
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
    const ticker = getTicker();
    const count = ticks(ticker);
    if (previousTicker === ticker && Number.isFinite(previousTicks) && count > previousTicks &&
        !ticker.paused && typeof ticker.getMeasuredFPS === 'function') {
      const fps = ticker.getMeasuredFPS();
      if (Number.isFinite(fps) && fps >= 0) post('sample', {target, revision, fps});
    }
    previousTicker = ticker;
    previousTicks = count;
  }, 1000);
})();
