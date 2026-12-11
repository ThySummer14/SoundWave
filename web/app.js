(() => {
  const isMyGo = () => typeof window !== "undefined" && !!window.mygo;

  const api = {
    getSnapshot: () => isMyGo() ? window.mygo.call("Audio.GetSnapshot") : Promise.resolve(null),
    setMasterVolume: (v) => isMyGo() ? window.mygo.call("Audio.SetMasterVolume", v) : Promise.resolve(),
    setMasterMute: (m) => isMyGo() ? window.mygo.call("Audio.SetMasterMute", m) : Promise.resolve(),
    setOutputDevice: (id) => isMyGo() ? window.mygo.call("Audio.SetOutputDevice", id) : Promise.resolve(),
    setAppVolume: (id, v) => isMyGo() ? window.mygo.call("Audio.SetAppVolume", id, v) : Promise.resolve(),
    setAppMute: (id, m) => isMyGo() ? window.mygo.call("Audio.SetAppMute", id, m) : Promise.resolve(),
    setAppMonitor: (id, en) => isMyGo() ? window.mygo.call("Audio.SetAppMonitor", id, en) : Promise.resolve(),
    resetAllApps: () => isMyGo() ? window.mygo.call("Audio.ResetAllApps") : Promise.resolve(),
    togglePin: () => isMyGo() ? window.mygo.call("Audio.TogglePin") : Promise.resolve(true),
    isPinned: () => isMyGo() ? window.mygo.call("Audio.IsPinned") : Promise.resolve(true),
    hideWindow: () => isMyGo() ? window.mygo.call("Audio.HideWindow") : Promise.resolve(),
    triggerHaptic: (k) => isMyGo() ? window.mygo.call("Audio.TriggerHaptic", k) : Promise.resolve(),
  };

  // State
  const state = {
    pinned: true,
    demoEnabled: false,
    master: { volume: 0.72, muted: false, defaultDeviceId: 0, defaultDeviceName: "默认输出设备" },
    devices: [],
    realApps: [],
    demoApps: [
      { id: "demo.music", name: "Apple Music", bundleId: "com.apple.Music", pid: 1001, isRunning: true, isTapped: true, volume: 0.85, muted: false, rmsLeft: 0.4, rmsRight: 0.4, peak: 0.6, bands: [0,0,0,0,0,0,0,0], emoji: "♪" },
      { id: "demo.chrome", name: "Google Chrome", bundleId: "com.google.Chrome", pid: 1002, isRunning: true, isTapped: true, volume: 0.55, muted: false, rmsLeft: 0.3, rmsRight: 0.3, peak: 0.5, bands: [0,0,0,0,0,0,0,0], emoji: "G" },
      { id: "demo.meeting", name: "腾讯会议", bundleId: "com.tencent.meeting", pid: 1003, isRunning: true, isTapped: true, volume: 1.24, muted: false, rmsLeft: 0.5, rmsRight: 0.5, peak: 0.7, bands: [0,0,0,0,0,0,0,0], emoji: "会" },
    ],
    icons: new Map(),
    monitors: new Map(),
    draggingAppId: null,
    draggingMaster: false,
    localOverrides: new Map(),
    fxMap: new Map(),
    cardEls: new Map(),
  };

  // DOM refs
  const elActiveCount = document.getElementById("active-count");
  const elBrandDot = document.getElementById("brand-dot");
  const elBtnDemo = document.getElementById("btn-demo");
  const elBtnEmptyDemo = document.getElementById("btn-empty-demo");
  const elBtnReset = document.getElementById("btn-reset");
  const elBtnPin = document.getElementById("btn-pin");
  const elBtnHide = document.getElementById("btn-hide");
  const elDeviceSelect = document.getElementById("device-select");
  const elMasterPct = document.getElementById("master-pct");
  const elMasterMute = document.getElementById("btn-master-mute");
  const elMasterTrack = document.getElementById("master-track");
  const elMasterFill = document.getElementById("master-fill");
  const elMasterThumb = document.getElementById("master-thumb");
  const elAppsList = document.getElementById("apps-list");
  const elEmptyState = document.getElementById("empty-state");
  const elFooterStatus = document.getElementById("footer-status");

  const masterVis = new window.SoundWaveFX.MasterVisualizer(document.getElementById("master-canvas"));

  // ---- Topbar actions ----
  function updatePinUI(pinned) {
    state.pinned = pinned;
    elBtnPin.classList.toggle("active", pinned);
    elBtnPin.title = pinned ? "已固定为置顶悬浮窗（点击取消固定）" : "自动收起模式（点击固定为悬浮窗）";
  }

  elBtnPin.addEventListener("click", async () => {
    const next = await api.togglePin();
    updatePinUI(next);
  });

  elBtnHide.addEventListener("click", () => {
    api.hideWindow();
  });

  elBtnReset.addEventListener("click", async () => {
    elBtnReset.classList.remove("spin");
    void elBtnReset.offsetWidth;
    elBtnReset.classList.add("spin");
    if (state.demoEnabled) {
      state.demoApps.forEach((a) => { a.volume = 1.0; a.muted = false; });
    }
    state.localOverrides.clear();
    await api.resetAllApps();
    // Staggered domino ripple across all cards
    let delay = 0;
    for (const [, fx] of state.fxMap) {
      setTimeout(() => {
        fx.triggerRipple(1 / 1.5, fx.palette.hex);
        fx.splashAt(1 / 1.5, 16);
      }, delay);
      delay += 55;
    }
  });

  function toggleDemo(force) {
    state.demoEnabled = typeof force === "boolean" ? force : !state.demoEnabled;
    elBtnDemo.classList.toggle("active", state.demoEnabled);
    elFooterStatus.textContent = state.demoEnabled ? "演示模式" : "就绪";
    api.triggerHaptic("light");
    syncAppCards();
  }

  elBtnDemo.addEventListener("click", () => toggleDemo());
  elBtnEmptyDemo.addEventListener("click", () => toggleDemo(true));

  // ---- Master controls ----
  function renderMasterUI() {
    const vol = Math.max(0, Math.min(1, state.master.volume));
    const pct = Math.round(vol * 100);
    elMasterPct.textContent = state.master.muted ? "静音" : `${pct}%`;
    elMasterFill.style.width = `${vol * 100}%`;
    elMasterThumb.style.left = `${vol * 100}%`;
    elMasterMute.classList.toggle("is-muted", state.master.muted);
  }

  function renderDevicesSelect() {
    const list = state.devices.length > 0
      ? state.devices
      : [{ id: 0, name: state.master.defaultDeviceName || "默认输出设备", isDefault: true }];
    const sig = list.map((d) => `${d.id}:${d.isDefault}:${d.name}`).join("|");
    if (elDeviceSelect.dataset.sig === sig) return;
    elDeviceSelect.dataset.sig = sig;
    elDeviceSelect.innerHTML = "";
    for (const d of list) {
      const opt = document.createElement("option");
      opt.value = String(d.id);
      opt.textContent = d.name;
      if (d.isDefault) opt.selected = true;
      elDeviceSelect.appendChild(opt);
    }
  }

  elDeviceSelect.addEventListener("change", () => {
    const id = Number(elDeviceSelect.value);
    if (id > 0) api.setOutputDevice(id);
  });

  elMasterMute.addEventListener("click", () => {
    state.master.muted = !state.master.muted;
    renderMasterUI();
    api.setMasterMute(state.master.muted);
  });

  let lastMasterSend = 0;
  function updateMasterFromPointer(clientX, forceSend) {
    const rect = elMasterTrack.getBoundingClientRect();
    const norm = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
    state.master.volume = norm;
    if (norm > 0 && state.master.muted) {
      state.master.muted = false;
      api.setMasterMute(false);
    }
    renderMasterUI();
    const now = performance.now();
    if (forceSend || now - lastMasterSend > 28) {
      lastMasterSend = now;
      api.setMasterVolume(norm);
    }
  }

  elMasterTrack.addEventListener("pointerdown", (e) => {
    state.draggingMaster = true;
    elMasterTrack.setPointerCapture(e.pointerId);
    updateMasterFromPointer(e.clientX, true);
  });
  elMasterTrack.addEventListener("pointermove", (e) => {
    if (!state.draggingMaster) return;
    updateMasterFromPointer(e.clientX, false);
  });
  elMasterTrack.addEventListener("pointerup", (e) => {
    if (!state.draggingMaster) return;
    state.draggingMaster = false;
    updateMasterFromPointer(e.clientX, true);
  });

  // ---- Per-App list & cards ----
  function getVisibleApps() {
    const list = state.demoEnabled ? [...state.realApps, ...state.demoApps] : state.realApps;
    const now = performance.now();
    return list.map((a) => {
      const ov = state.localOverrides.get(a.id);
      if (ov && now < ov.until) {
        return { ...a, volume: ov.vol, muted: ov.muted };
      }
      return a;
    });
  }

  function createAppCard(app) {
    const palette = window.SoundWaveFX.hashColor(app.id);
    const fx = new window.SoundWaveFX.AppFXState(app.id);
    fx.displayNorm = Math.max(0, Math.min(1, app.volume / 1.5));
    state.fxMap.set(app.id, fx);

    const card = document.createElement("div");
    card.className = "app-card";
    card.dataset.id = app.id;

    const iconSrc = state.icons.get(app.id) || app.icon || "";
    const fallbackLabel = app.emoji || (app.name ? app.name[0].toUpperCase() : "♪");

    card.innerHTML = `
      <div class="app-head">
        <div class="app-icon-wrap">
          ${iconSrc
            ? `<img src="${iconSrc}" alt="" />`
            : `<div class="app-icon-fallback" style="background: linear-gradient(135deg, ${palette.hex}, ${palette.hex2})">${fallbackLabel}</div>`}
        </div>
        <div class="app-meta">
          <div class="app-name-row">
            <span class="app-name"></span>
            <span class="live-badge">发声中</span>
          </div>
          <div class="app-sub"></div>
        </div>
        <div class="app-controls-right">
          <span class="app-pct">100%</span>
          <button class="mini-btn btn-mon" title="实时声波律动监听">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
              <path d="M2 12h3l2-6 4 12 3-9 2 3h6"/>
            </svg>
          </button>
          <button class="mini-btn btn-mute" title="静音 / 取消静音">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/>
              <path d="M15.54 8.46a5 5 0 0 1 0 7.07"/>
            </svg>
          </button>
        </div>
      </div>
      <div class="fx-slider-wrap">
        <canvas class="fx-canvas"></canvas>
        <div class="unity-mark"></div>
        <span class="unity-label">100%</span>
      </div>
    `;

    const refs = {
      card,
      iconWrap: card.querySelector(".app-icon-wrap"),
      nameEl: card.querySelector(".app-name"),
      badge: card.querySelector(".live-badge"),
      sub: card.querySelector(".app-sub"),
      pct: card.querySelector(".app-pct"),
      monBtn: card.querySelector(".btn-mon"),
      muteBtn: card.querySelector(".btn-mute"),
      sliderWrap: card.querySelector(".fx-slider-wrap"),
      canvas: card.querySelector(".fx-canvas"),
    };
    refs.nameEl.textContent = app.name;
    state.cardEls.set(app.id, refs);

    // Mute toggle with frost freeze/thaw ripple
    refs.muteBtn.addEventListener("click", () => {
      const current = getVisibleApps().find((x) => x.id === app.id);
      if (!current) return;
      const nextMuted = !current.muted;
      if (app.id.startsWith("demo.")) {
        const d = state.demoApps.find((x) => x.id === app.id);
        if (d) d.muted = nextMuted;
      } else {
        state.localOverrides.set(app.id, { vol: current.volume, muted: nextMuted, until: performance.now() + 350 });
        api.setAppMute(app.id, nextMuted);
      }
      fx.triggerMuteEffect(nextMuted);
      card.classList.remove("frost-burst");
      void card.offsetWidth;
      card.classList.add("frost-burst");
      updateCardMeta(refs, { ...current, muted: nextMuted });
    });

    // Live waveform monitor toggle
    refs.monBtn.addEventListener("click", () => {
      if (app.id.startsWith("demo.")) return;
      const next = !state.monitors.get(app.id);
      state.monitors.set(app.id, next);
      refs.monBtn.classList.toggle("monitor-on", next);
      api.setAppMonitor(app.id, next);
      api.triggerHaptic("light");
    });

    // Double-click slider to spring back to 100%
    refs.sliderWrap.addEventListener("dblclick", () => {
      applyAppVolume(app.id, 1.0, true);
      fx.triggerRipple(1 / 1.5, palette.hex);
      fx.splashAt(1 / 1.5, 18);
      api.triggerHaptic("selection");
    });

    // Pointer drag with magnetic 100% unity ripple & haptic
    let lastSend = 0;
    let crossedUnity = false;

    const handleDrag = (clientX, forceSend) => {
      const rect = refs.sliderWrap.getBoundingClientRect();
      const norm = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
      let vol = norm * 1.5;

      if (Math.abs(vol - 1.0) < 0.026) {
        vol = 1.0;
        if (!crossedUnity) {
          crossedUnity = true;
          fx.triggerRipple(1 / 1.5, palette.hex);
          api.triggerHaptic("selection");
        }
      } else {
        crossedUnity = false;
      }

      const now = performance.now();
      applyAppVolume(app.id, vol, forceSend || now - lastSend > 26);
      if (forceSend || now - lastSend > 26) lastSend = now;
    };

    refs.sliderWrap.addEventListener("pointerdown", (e) => {
      state.draggingAppId = app.id;
      refs.card.classList.add("dragging");
      refs.sliderWrap.setPointerCapture(e.pointerId);
      handleDrag(e.clientX, true);
    });
    refs.sliderWrap.addEventListener("pointermove", (e) => {
      if (state.draggingAppId !== app.id) return;
      handleDrag(e.clientX, false);
    });
    refs.sliderWrap.addEventListener("pointerup", (e) => {
      if (state.draggingAppId !== app.id) return;
      state.draggingAppId = null;
      refs.card.classList.remove("dragging");
      handleDrag(e.clientX, true);
    });

    return card;
  }

  function applyAppVolume(appId, vol, sendBackend) {
    if (appId.startsWith("demo.")) {
      const d = state.demoApps.find((x) => x.id === appId);
      if (d) {
        d.volume = vol;
        if (vol > 0 && d.muted) d.muted = false;
      }
      return;
    }
    const cur = state.realApps.find((x) => x.id === appId);
    const unmute = vol > 0 && cur && cur.muted;
    state.localOverrides.set(appId, { vol, muted: unmute ? false : (cur ? cur.muted : false), until: performance.now() + 300 });
    if (sendBackend) {
      if (unmute) api.setAppMute(appId, false);
      api.setAppVolume(appId, vol);
    }
  }

  function updateCardMeta(refs, app) {
    const pct = Math.round(app.volume * 100);
    const isOverdrive = !app.muted && app.volume > 1.005;

    refs.card.classList.toggle("is-muted", app.muted);
    refs.card.classList.toggle("overdrive", isOverdrive);
    refs.pct.textContent = app.muted ? "静音" : `${pct}%`;
    refs.muteBtn.classList.toggle("muted-on", app.muted);

    if (app.muted) {
      refs.badge.textContent = "已静音";
      refs.badge.className = "live-badge frozen-badge";
    } else if (isOverdrive) {
      refs.badge.textContent = "增益中";
      refs.badge.className = "live-badge overdrive-badge";
    } else if (app.isRunning) {
      refs.badge.textContent = app.isTapped ? "已接管" : "发声中";
      refs.badge.className = "live-badge";
    } else {
      refs.badge.textContent = "待机";
      refs.badge.className = "live-badge";
    }

    refs.sub.textContent = app.id.startsWith("demo.")
      ? "演示音频源"
      : `PID ${app.pid}${app.isTapped ? " · 独立音量生效中" : " · 拖动滑块接管"}`;

    const cachedIcon = state.icons.get(app.id);
    if (cachedIcon && !refs.iconWrap.querySelector("img")) {
      refs.iconWrap.innerHTML = `<img src="${cachedIcon}" alt="" />`;
    }
  }

  function syncAppCards() {
    const apps = getVisibleApps();
    elActiveCount.textContent = `${apps.length} 来源`;
    elEmptyState.classList.toggle("hidden", apps.length > 0);

    const alive = new Set(apps.map((a) => a.id));

    for (const [id, refs] of state.cardEls) {
      if (!alive.has(id)) {
        refs.card.remove();
        state.cardEls.delete(id);
        state.fxMap.delete(id);
      }
    }

    for (const app of apps) {
      if (app.icon) state.icons.set(app.id, app.icon);
      let refs = state.cardEls.get(app.id);
      if (!refs) {
        const card = createAppCard(app);
        elAppsList.appendChild(card);
        refs = state.cardEls.get(app.id);
      }
      updateCardMeta(refs, app);
    }
  }

  // ---- Demo synthetic beat generator ----
  function updateDemoBeats(t) {
    if (!state.demoEnabled) return;
    state.demoApps.forEach((app, idx) => {
      if (app.muted) {
        app.rmsLeft = 0; app.rmsRight = 0; app.peak = 0;
        app.bands.fill(0);
        return;
      }
      const bpm = 1.6 + idx * 0.5;
      const pulse = Math.pow(0.5 + 0.5 * Math.sin(t * Math.PI * bpm + idx * 1.7), 2.4);
      const scale = Math.min(1.2, app.volume);
      app.rmsLeft = (0.12 + pulse * 0.52) * scale;
      app.rmsRight = (0.12 + pulse * 0.52) * scale;
      app.peak = Math.min(1, app.rmsLeft * 1.25);
      for (let b = 0; b < 8; b++) {
        const wave = 0.5 + 0.5 * Math.sin(t * (3.2 + b * 1.0) + idx * 2 + b * 0.8);
        app.bands[b] = Math.min(1, (0.1 + pulse * 0.5 * wave) * scale);
      }
    });
  }

  // ---- Main 60 FPS Animation Loop ----
  let lastFrame = performance.now();
  function tick(now) {
    const dt = Math.min(0.05, (now - lastFrame) / 1000);
    lastFrame = now;

    updateDemoBeats(now / 1000);
    const apps = getVisibleApps();

    const aggBands = new Float32Array(8);
    let maxEnergy = 0;
    for (const app of apps) {
      if (!app.muted) {
        for (let b = 0; b < 8; b++) {
          aggBands[b] = Math.min(1, aggBands[b] + (app.bands?.[b] || 0) * 0.65);
        }
        maxEnergy = Math.max(maxEnergy, app.rmsLeft || 0, app.rmsRight || 0);
      }
      const refs = state.cardEls.get(app.id);
      const fx = state.fxMap.get(app.id);
      if (refs && fx) {
        fx.render(refs.canvas, dt, {
          ...app,
          dragging: state.draggingAppId === app.id,
        });
      }
    }

    elBrandDot.style.transform = `scale(${1 + maxEnergy * 0.35})`;
    masterVis.render(dt, aggBands, state.master.volume, state.master.muted);
    requestAnimationFrame(tick);
  }

  // ---- Snapshot ingestion ----
  function applySnapshot(snap) {
    if (!snap) return;
    if (!state.draggingMaster && snap.master) {
      state.master = snap.master;
      renderMasterUI();
    }
    if (snap.devices) {
      state.devices = snap.devices;
      renderDevicesSelect();
    }
    if (Array.isArray(snap.apps)) {
      state.realApps = snap.apps;
      for (const a of snap.apps) {
        if (a.icon) state.icons.set(a.id, a.icon);
      }
      syncAppCards();
    }
  }

  async function init() {
    if (isMyGo()) {
      window.mygo.on("audio:update", (snap) => applySnapshot(snap));
      window.mygo.on("window:pin", (pinned) => updatePinUI(Boolean(pinned)));
      try {
        const [snap, pinned] = await Promise.all([api.getSnapshot(), api.isPinned()]);
        updatePinUI(Boolean(pinned));
        applySnapshot(snap);
      } catch (err) {
        console.error("Init error:", err);
      }
    } else {
      toggleDemo(true);
      renderMasterUI();
      renderDevicesSelect();
    }
    requestAnimationFrame(tick);
  }

  init();
})();
