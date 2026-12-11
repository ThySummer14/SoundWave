// SoundWave Unified Natural Physics FX Engine (Light & Airy Palette)
// Combines shallow-water fluid waves, drag droplets, spring handle physics,
// unity-cross ripples, frost-mute freeze wave, and warm overdrive pulse — all naturally triggered.

window.SoundWaveFX = (() => {
  // Fresh, harmonious Apple-inspired light-mode palettes
  const PALETTES = [
    { hex: "#3b9eff", hex2: "#6cd4ff", soft: "rgba(59, 158, 255, 0.22)" },  // Sky Blue
    { hex: "#34c785", hex2: "#6ee7c8", soft: "rgba(52, 199, 133, 0.22)" },  // Fresh Mint
    { hex: "#8b7bff", hex2: "#b99aff", soft: "rgba(139, 123, 255, 0.22)" }, // Soft Lavender
    { hex: "#ff6b8b", hex2: "#ffa4b6", soft: "rgba(255, 107, 139, 0.22)" }, // Rose Coral
    { hex: "#f59e0b", hex2: "#fcd34d", soft: "rgba(245, 158, 11, 0.22)" },  // Warm Amber
    { hex: "#0ea5e9", hex2: "#7dd3fc", soft: "rgba(14, 165, 233, 0.22)" },  // Azure Mist
  ];

  function hashColor(str) {
    let h = 2166136261;
    for (let i = 0; i < str.length; i++) {
      h ^= str.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return PALETTES[Math.abs(h) % PALETTES.length];
  }

  // ---- Master Card: Subtle Silk Ribbon Wave ----
  class MasterVisualizer {
    constructor(canvas) {
      this.canvas = canvas;
      this.ctx = canvas.getContext("2d");
      this.phase = 0;
      this.smoothBands = new Float32Array(8);
      this.energy = 0;
    }

    resize() {
      const rect = this.canvas.getBoundingClientRect();
      const dpr = window.devicePixelRatio || 1;
      const w = Math.max(1, Math.floor(rect.width * dpr));
      const h = Math.max(1, Math.floor(rect.height * dpr));
      if (this.canvas.width !== w || this.canvas.height !== h) {
        this.canvas.width = w;
        this.canvas.height = h;
      }
      return { w: rect.width, h: rect.height, dpr };
    }

    render(dt, aggregateBands, masterVol, masterMuted) {
      const { w, h, dpr } = this.resize();
      const ctx = this.ctx;
      ctx.save();
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, w, h);

      let sum = 0;
      for (let i = 0; i < 8; i++) {
        const target = masterMuted ? 0 : (aggregateBands[i] || 0) * masterVol;
        this.smoothBands[i] += (target - this.smoothBands[i]) * Math.min(1, dt * 10);
        sum += this.smoothBands[i];
      }
      const avg = sum / 8;
      this.energy += (avg - this.energy) * Math.min(1, dt * 8);
      this.phase += dt * (1.1 + this.energy * 3.2);

      // Two airy translucent pastel silk waves at the bottom of the master card
      const layers = [
        { color: "rgba(0, 122, 255, 0.085)", freq: 1.7, amp: 9, speed: 1.0, offset: 0 },
        { color: "rgba(90, 200, 250, 0.11)", freq: 2.4, amp: 7, speed: -1.25, offset: 1.8 },
      ];

      for (const layer of layers) {
        ctx.beginPath();
        ctx.moveTo(0, h);
        const steps = 40;
        for (let i = 0; i <= steps; i++) {
          const t = i / steps;
          const x = t * w;
          const b = this.smoothBands[Math.min(7, Math.floor(t * 8))];
          const env = Math.sin(t * Math.PI);
          const wave =
            Math.sin(t * Math.PI * layer.freq + this.phase * layer.speed + layer.offset) *
            (2.5 + layer.amp * (0.28 + b * 2.1)) *
            env;
          const y = h * 0.78 - wave - b * h * 0.22 * env;
          ctx.lineTo(x, y);
        }
        ctx.lineTo(w, h);
        ctx.closePath();
        ctx.fillStyle = layer.color;
        ctx.fill();
      }

      ctx.restore();
    }
  }

  // ---- Per-App Unified Natural Physics Slider ----
  class AppFXState {
    constructor(id) {
      this.palette = hashColor(id);
      this.displayNorm = 1 / 1.5;
      this.velNorm = 0;
      this.time = Math.random() * 10;

      // 1D shallow-water spring surface (28 nodes)
      this.waterN = 28;
      this.waterY = new Float32Array(this.waterN);
      this.waterV = new Float32Array(this.waterN);
      this.bubbles = [];

      // Drag droplets & ripples
      this.droplets = [];
      this.ripples = [];

      // Elastic thumb spring stretch
      this.thumbStretch = 0;
      this.thumbStretchVel = 0;

      // Freeze / thaw transition factor (0 = fluid, 1 = frozen)
      this.freezeFactor = 0;
      this.flashPulse = 0;
    }

    spawnDroplets(xNorm, count, isOverdrive, isFrost) {
      for (let i = 0; i < count; i++) {
        const angle = (Math.random() - 0.5) * Math.PI * 1.3 - Math.PI * 0.5;
        const speed = 28 + Math.random() * 88;
        this.droplets.push({
          x: xNorm,
          y: 0.45 + (Math.random() - 0.5) * 0.4,
          vx: Math.cos(angle) * speed * (Math.random() > 0.5 ? 1 : -1) * 0.65,
          vy: Math.sin(angle) * speed * 0.65,
          r: 1.5 + Math.random() * 2.3,
          life: 1.0,
          decay: 1.35 + Math.random() * 1.1,
          color: isFrost
            ? "#38bdf8"
            : isOverdrive
            ? (Math.random() > 0.4 ? "#ff6b2c" : "#fbbf24")
            : (Math.random() > 0.45 ? this.palette.hex : this.palette.hex2),
        });
      }
      if (this.droplets.length > 64) {
        this.droplets.splice(0, this.droplets.length - 64);
      }
    }

    triggerRipple(xNorm, color) {
      this.ripples.push({
        x: xNorm,
        r: 4,
        life: 1.0,
        color: color || this.palette.hex,
      });
    }

    triggerMuteEffect(muted) {
      this.flashPulse = muted ? 1.0 : -0.85;
      this.triggerRipple(this.displayNorm, muted ? "#38bdf8" : this.palette.hex);
      this.spawnDroplets(this.displayNorm, 14, false, muted);
      // Splash the whole surface on thaw
      if (!muted) {
        for (let i = 0; i < this.waterN; i++) {
          this.waterV[i] += (Math.random() - 0.5) * 28;
        }
      }
    }

    splashAt(xNorm, strength) {
      const idx = Math.max(0, Math.min(this.waterN - 1, Math.floor(xNorm * (this.waterN - 1))));
      this.waterV[idx] += Math.max(-22, Math.min(22, strength));
      this.thumbStretchVel += Math.max(-14, Math.min(14, strength * 0.5));
    }

    render(canvas, dt, data) {
      const rect = canvas.getBoundingClientRect();
      const dpr = window.devicePixelRatio || 1;
      const cw = Math.max(1, Math.floor(rect.width * dpr));
      const ch = Math.max(1, Math.floor(rect.height * dpr));
      if (canvas.width !== cw || canvas.height !== ch) {
        canvas.width = cw;
        canvas.height = ch;
      }

      const w = rect.width;
      const h = rect.height;
      const ctx = canvas.getContext("2d");
      ctx.save();
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, w, h);

      this.time += dt;

      // Smooth spring-like value tracking
      const targetNorm = Math.max(0, Math.min(1, data.volume / 1.5));
      const smoothRate = data.dragging ? 26 : 13;
      const prev = this.displayNorm;
      this.displayNorm += (targetNorm - this.displayNorm) * Math.min(1, dt * smoothRate);
      const delta = this.displayNorm - prev;
      this.velNorm = delta / Math.max(0.001, dt);

      // Freeze transition (smoothly freezes waves when muted)
      const targetFreeze = data.muted ? 1 : 0;
      this.freezeFactor += (targetFreeze - this.freezeFactor) * Math.min(1, dt * 8);

      const isOverdrive = !data.muted && data.volume > 1.005;
      const energy = data.muted ? 0 : Math.max(data.rmsLeft || 0, data.rmsRight || 0, (data.peak || 0) * 0.7);
      const bands = data.bands || [0, 0, 0, 0, 0, 0, 0, 0];

      // Interaction physics: splash & spawn subtle droplets while moving
      if (Math.abs(delta) > 0.0025) {
        this.splashAt(this.displayNorm, delta * 240);
        if (Math.random() < (isOverdrive ? 0.85 : 0.55)) {
          this.spawnDroplets(this.displayNorm, isOverdrive ? 2 : 1, isOverdrive, false);
        }
      }
      // Subtle ambient spark in overdrive
      if (isOverdrive && Math.random() < 0.16) {
        this.spawnDroplets(this.displayNorm, 1, true, false);
      }

      // Update thumb elastic spring
      const sf = -180 * this.thumbStretch - 14 * this.thumbStretchVel;
      this.thumbStretchVel += sf * dt;
      this.thumbStretch += this.thumbStretchVel * dt;
      this.thumbStretch = Math.max(-5, Math.min(5, this.thumbStretch));

      // Update 1D shallow-water physics
      const N = this.waterN;
      const fluidness = 1 - this.freezeFactor;
      const k = 105;
      const damp = 0.90;
      for (let i = 0; i < N; i++) {
        const audioKick =
          fluidness > 0.05
            ? Math.sin(this.time * 6.5 + i * 0.5) * (energy * 13 + (bands[i % 8] || 0) * 16) * fluidness
            : 0;
        const accel = -k * this.waterY[i] + audioKick;
        this.waterV[i] = (this.waterV[i] + accel * dt) * damp;
      }
      for (let pass = 0; pass < 2; pass++) {
        for (let i = 0; i < N; i++) {
          if (i > 0) this.waterV[i - 1] += (this.waterY[i] - this.waterY[i - 1]) * 0.2;
          if (i < N - 1) this.waterV[i + 1] += (this.waterY[i] - this.waterY[i + 1]) * 0.2;
        }
      }
      for (let i = 0; i < N; i++) {
        this.waterY[i] = Math.max(-12, Math.min(12, this.waterY[i] + this.waterV[i] * dt)) * (0.25 + 0.75 * fluidness);
      }

      const fillW = this.displayNorm * w;

      // Subtle overdrive danger-zone tint on the right 1/3 track
      const unityX = w * (1 / 1.5);
      if (isOverdrive) {
        const odGrad = ctx.createLinearGradient(unityX, 0, w, 0);
        odGrad.addColorStop(0, "rgba(255, 107, 44, 0.04)");
        odGrad.addColorStop(1, "rgba(255, 107, 44, 0.14)");
        ctx.fillStyle = odGrad;
        ctx.fillRect(unityX, 0, w - unityX, h);
      }

      // Liquid fluid body gradient
      const grad = ctx.createLinearGradient(0, 0, Math.max(24, fillW), h);
      if (data.muted) {
        grad.addColorStop(0, "rgba(125, 211, 252, 0.45)");
        grad.addColorStop(1, "rgba(186, 230, 253, 0.55)");
      } else if (isOverdrive) {
        grad.addColorStop(0, this.palette.hex);
        grad.addColorStop(0.62, "#fb923c");
        grad.addColorStop(1, "#ff6b2c");
      } else {
        grad.addColorStop(0, this.palette.hex);
        grad.addColorStop(1, this.palette.hex2);
      }

      // Draw primary liquid wave body
      if (fillW > 1) {
        ctx.save();
        ctx.beginPath();
        const tilt = Math.max(-11, Math.min(11, this.velNorm * 5)) * fluidness;
        const baseLevel = h * 0.28;
        ctx.moveTo(0, h);
        ctx.lineTo(0, baseLevel + this.waterY[0]);
        for (let i = 0; i < N; i++) {
          const t = i / (N - 1);
          const x = t * fillW;
          const slosh = (t - 0.5) * tilt;
          const y = Math.max(3, Math.min(h - 4, baseLevel + this.waterY[i] * 0.72 + slosh));
          ctx.lineTo(x, y);
        }
        ctx.lineTo(fillW, h);
        ctx.closePath();
        ctx.globalAlpha = data.muted ? 0.65 : 0.86;
        ctx.fillStyle = grad;
        ctx.fill();

        // Soft glossy inner highlight wave
        ctx.beginPath();
        ctx.moveTo(0, h);
        for (let i = 0; i <= 24; i++) {
          const t = i / 24;
          const x = t * fillW;
          const y = h * 0.54 + Math.sin(t * 8 - this.time * 3.6) * (2.5 + energy * 7) * fluidness;
          ctx.lineTo(x, y);
        }
        ctx.lineTo(fillW, h);
        ctx.closePath();
        ctx.globalAlpha = data.muted ? 0.28 : 0.26;
        ctx.fillStyle = "#ffffff";
        ctx.fill();

        // Delicate real-time EQ shimmer ticks inside the fluid when audio is active
        if (!data.muted && energy > 0.04 && fillW > 30) {
          ctx.globalAlpha = 0.28;
          ctx.fillStyle = "#ffffff";
          const bars = 12;
          const step = fillW / bars;
          for (let i = 0; i < bars; i++) {
            const b = bands[Math.floor((i / bars) * 8)] || 0;
            const bh = Math.max(2, b * (h * 0.55));
            ctx.beginPath();
            ctx.roundRect(i * step + step * 0.3, h - 4 - bh, Math.max(2, step * 0.32), bh, 2);
            ctx.fill();
          }
        }

        // Rising bubbles inside fluid
        if (!data.muted && fillW > 20 && Math.random() < 0.14 + energy * 0.42) {
          this.bubbles.push({
            x: Math.random() * (fillW - 6) + 3,
            y: h - 3,
            r: 1.2 + Math.random() * 2.1,
            vy: 15 + Math.random() * 22,
            alpha: 0.58,
          });
        }
        ctx.globalAlpha = 1;
        for (let i = this.bubbles.length - 1; i >= 0; i--) {
          const b = this.bubbles[i];
          b.y -= b.vy * dt * (0.2 + 0.8 * fluidness);
          b.x += Math.sin(this.time * 4.5 + i) * 5 * dt;
          b.alpha -= 0.6 * dt;
          if (b.alpha <= 0 || b.y < 6 || b.x > fillW) {
            this.bubbles.splice(i, 1);
            continue;
          }
          ctx.beginPath();
          ctx.arc(b.x, b.y, b.r, 0, Math.PI * 2);
          ctx.fillStyle = `rgba(255, 255, 255, ${b.alpha})`;
          ctx.fill();
        }
        ctx.restore();
      }

      // Overdrive subtle pulsing arc right next to the thumb
      if (isOverdrive) {
        const pulse = 0.5 + 0.5 * Math.sin(this.time * 10);
        ctx.save();
        ctx.beginPath();
        ctx.arc(Math.min(w - 8, fillW), h / 2, 10 + pulse * 6, -Math.PI * 0.45, Math.PI * 0.45);
        ctx.strokeStyle = `rgba(255, 107, 44, ${0.45 - pulse * 0.25})`;
        ctx.lineWidth = 2;
        ctx.lineCap = "round";
        ctx.stroke();
        ctx.restore();
      }

      // Expanding ripples (unity cross, mute, reset)
      for (let i = this.ripples.length - 1; i >= 0; i--) {
        const rp = this.ripples[i];
        rp.r += 140 * dt;
        rp.life -= 2.2 * dt;
        if (rp.life <= 0) {
          this.ripples.splice(i, 1);
          continue;
        }
        ctx.beginPath();
        ctx.arc(rp.x * w, h / 2, rp.r, 0, Math.PI * 2);
        ctx.strokeStyle = rp.color;
        ctx.globalAlpha = rp.life * 0.45;
        ctx.lineWidth = 1.8;
        ctx.stroke();
      }

      // Floating droplets
      for (let i = this.droplets.length - 1; i >= 0; i--) {
        const d = this.droplets[i];
        d.x += (d.vx * dt) / Math.max(1, w);
        d.y += (d.vy * dt) / Math.max(1, h);
        d.vy += 125 * dt;
        d.life -= d.decay * dt;
        if (d.life <= 0) {
          this.droplets.splice(i, 1);
          continue;
        }
        ctx.beginPath();
        ctx.arc(d.x * w, d.y * h, d.r * d.life, 0, Math.PI * 2);
        ctx.fillStyle = d.color;
        ctx.globalAlpha = d.life * 0.85;
        ctx.fill();
      }
      ctx.globalAlpha = 1;

      // Crisp floating white pill thumb with elastic spring height
      const tx = Math.max(6, Math.min(w - 6, fillW));
      const thumbH = Math.max(18, Math.min(h - 8, 24 + Math.abs(this.thumbStretch) * 1.4 + (data.dragging ? 3 : 0)));
      const thumbW = data.dragging ? 6 : 5;
      ctx.save();
      ctx.shadowColor = "rgba(15, 23, 42, 0.22)";
      ctx.shadowBlur = 7;
      ctx.shadowOffsetY = 1.5;
      ctx.fillStyle = "#ffffff";
      ctx.beginPath();
      ctx.roundRect(tx - thumbW / 2, (h - thumbH) / 2, thumbW, thumbH, 99);
      ctx.fill();
      ctx.restore();

      // Gentle flash on mute/unmute
      if (Math.abs(this.flashPulse) > 0.01) {
        ctx.fillStyle =
          this.flashPulse > 0
            ? `rgba(56, 189, 248, ${this.flashPulse * 0.22})`
            : `rgba(255, 255, 255, ${Math.abs(this.flashPulse) * 0.35})`;
        ctx.fillRect(0, 0, w, h);
        this.flashPulse *= Math.pow(0.06, dt);
      }

      ctx.restore();
    }
  }

  return { MasterVisualizer, AppFXState, hashColor };
})();
