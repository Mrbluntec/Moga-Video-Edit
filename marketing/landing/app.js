/* ==========================================================================
   MOGA VIDEO EDIT — Cinematic GSAP + Lenis + Dual Three.js Interactive Engine
   Strict safeguards:
   - Single smooth-scroll engine (Lenis lerp:0.08) synced to GSAP ScrollTrigger
   - Bypassed completely under prefers-reduced-motion: reduce
   - Dual Three.js WebGL scenes (Hero 3D field + Section 02 Orbitable 3D Viewport)
     with DPR cap, IntersectionObserver offscreen pause, visibilitychange pause & full disposal
   ========================================================================== */

(() => {
  const prefersReduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const isCoarsePointer = window.matchMedia('(pointer: coarse)').matches;

  let lenis = null;
  const cleanups = [];

  /* -------------------- 1. HEADER & GLOBAL SCROLL TIMECODE -------------------- */
  const header = document.getElementById('site-header');
  const progressBar = document.getElementById('scroll-progress-bar');
  const globalTc = document.getElementById('global-tc');

  const updateScrollHUD = () => {
    const sy = window.scrollY;
    if (header) header.classList.toggle('scrolled', sy > 24);
    const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    const pct = Math.min(1, Math.max(0, sy / maxScroll));
    if (progressBar) progressBar.style.width = `${(pct * 100).toFixed(2)}%`;
    if (globalTc) {
      const totalFrames = Math.round(pct * 1800); // 60s @ 30fps
      const mins = Math.floor(totalFrames / 1800);
      const secs = Math.floor((totalFrames % 1800) / 30);
      const frames = totalFrames % 30;
      globalTc.textContent = `00:${String(mins).padStart(2, '0')}:${String(secs).padStart(2, '0')}:${String(frames).padStart(2, '0')}`;
    }
  };
  window.addEventListener('scroll', updateScrollHUD, { passive: true });
  updateScrollHUD();

  /* -------------------- 2. SPOTLIGHT CARDS & MAGNETIC BUTTONS -------------------- */
  if (!prefersReduced && !isCoarsePointer) {
    document.querySelectorAll('.spotlight-card').forEach((card) => {
      card.addEventListener('pointermove', (e) => {
        const r = card.getBoundingClientRect();
        card.style.setProperty('--mx', `${e.clientX - r.left}px`);
        card.style.setProperty('--my', `${e.clientY - r.top}px`);
      }, { passive: true });
    });

    if (typeof window.gsap !== 'undefined') {
      document.querySelectorAll('[data-magnetic]').forEach((btn) => {
        const xTo = window.gsap.quickTo(btn, 'x', { duration: 0.4, ease: 'power3.out' });
        const yTo = window.gsap.quickTo(btn, 'y', { duration: 0.4, ease: 'power3.out' });
        btn.addEventListener('pointermove', (e) => {
          const r = btn.getBoundingClientRect();
          xTo((e.clientX - (r.left + r.width / 2)) * 0.18);
          yTo((e.clientY - (r.top + r.height / 2)) * 0.22);
        });
        btn.addEventListener('pointerleave', () => { xTo(0); yTo(0); });
      });

      // Custom Cinema Cursor with lag + contextual micro-label
      const cursor = document.getElementById('cinema-cursor');
      if (cursor) {
        const labelEl = cursor.querySelector('span');
        const cx = window.gsap.quickTo(cursor, 'x', { duration: 0.28, ease: 'power3.out' });
        const cy = window.gsap.quickTo(cursor, 'y', { duration: 0.28, ease: 'power3.out' });
        window.addEventListener('pointermove', (e) => {
          cx(e.clientX - cursor.offsetWidth / 2);
          cy(e.clientY - cursor.offsetHeight / 2);
        }, { passive: true });
        document.querySelectorAll('[data-cursor-label]').forEach((el) => {
          el.addEventListener('pointerenter', () => {
            if (labelEl) labelEl.textContent = el.dataset.cursorLabel;
            cursor.classList.add('has-label');
          });
          el.addEventListener('pointerleave', () => {
            cursor.classList.remove('has-label');
          });
        });
      }
    }
  }

  /* -------------------- 3. LIVE PLAY/PAUSE AE TIMELINE -------------------- */
  const aeProps = {
    U: { name: '◆ Keyframes activos (U)', val: 'posZ: −120 → 0 · Easy Ease' },
    P: { name: '◆ Position X / Y / Z (P)', val: '960.0, 540.0, −40.0 px' },
    S: { name: '◆ Scale (S)', val: '100.0% → 112.5% (Bezier 75%)' },
    R: { name: '◆ Rotation X / Y / Z (R)', val: '0.0°, +18.5°, 0.0° (Euler AE)' },
    T: { name: '◆ Opacity (T)', val: '0% → 100% (12 frames)' },
  };
  const aeNameEl = document.getElementById('ae-prop-name');
  const aeValEl = document.getElementById('ae-prop-val');
  document.querySelectorAll('[data-ae-key]').forEach((btn) => {
    btn.addEventListener('click', () => {
      document.querySelectorAll('[data-ae-key]').forEach((b) => {
        b.classList.remove('active');
        b.setAttribute('aria-pressed', 'false');
      });
      btn.classList.add('active');
      btn.setAttribute('aria-pressed', 'true');
      const data = aeProps[btn.dataset.aeKey];
      if (data && aeNameEl && aeValEl) {
        aeNameEl.textContent = data.name;
        aeValEl.textContent = data.val;
      }
    });
  });

  const mbToggle = document.getElementById('mb-toggle');
  const mbInd = document.getElementById('mb-ind');
  if (mbToggle && mbInd) {
    mbToggle.addEventListener('click', () => {
      const on = mbToggle.getAttribute('aria-pressed') === 'true';
      mbToggle.setAttribute('aria-pressed', String(!on));
      mbToggle.classList.toggle('active', !on);
      mbInd.textContent = !on ? '◉' : '○';
      mbInd.style.color = !on ? 'var(--lime)' : 'var(--faint)';
    });
  }

  document.querySelectorAll('.tl-tab').forEach((tab) => {
    tab.addEventListener('click', () => {
      document.querySelectorAll('.tl-tab').forEach((t) => {
        t.classList.remove('active');
        t.setAttribute('aria-selected', 'false');
      });
      tab.classList.add('active');
      tab.setAttribute('aria-selected', 'true');
    });
  });

  const tlRange = document.getElementById('tl-range');
  const tlPlayhead = document.getElementById('tl-playhead');
  const tlTc = document.getElementById('tl-tc');
  const heroTc = document.getElementById('hero-timecode');
  const clipTitle = document.getElementById('clip-title');
  const clipVideo = document.getElementById('clip-video');
  const clipAudio = document.getElementById('clip-audio');
  const tlPlayBtn = document.getElementById('tl-play-btn');
  const tlPlayIco = document.getElementById('tl-play-ico');
  const tlPlayLbl = document.getElementById('tl-play-lbl');

  let tlPlaying = false;
  let tlRaf = null;
  let tlPos = 34;

  const syncScrub = (val) => {
    tlPos = val;
    if (tlRange) tlRange.value = String(Math.round(val));
    if (tlPlayhead) tlPlayhead.style.left = `${val}%`;
    const totalFrames = Math.round((val / 100) * 450);
    const secs = Math.floor(totalFrames / 30);
    const frames = totalFrames % 30;
    const tc = `00:00:${String(secs).padStart(2, '0')}:${String(frames).padStart(2, '0')}`;
    if (tlTc) tlTc.textContent = tc;
    if (heroTc) heroTc.textContent = `${tc} · 4K 60fps · METAL`;
    if (clipTitle) clipTitle.classList.toggle('is-active', val >= 8 && val <= 56);
    if (clipVideo) clipVideo.classList.toggle('is-active', val >= 2 && val <= 90);
  };

  if (tlRange) {
    tlRange.addEventListener('input', () => syncScrub(Number(tlRange.value)));
    syncScrub(34);
  }
  if (tlPlayBtn) {
    const tickPlay = () => {
      if (!tlPlaying) return;
      tlPos += 0.28;
      if (tlPos > 94) tlPos = 4;
      syncScrub(tlPos);
      tlRaf = requestAnimationFrame(tickPlay);
    };
    tlPlayBtn.addEventListener('click', () => {
      tlPlaying = !tlPlaying;
      tlPlayBtn.setAttribute('aria-pressed', String(tlPlaying));
      if (tlPlayIco) tlPlayIco.textContent = tlPlaying ? '⏸' : '▶';
      if (tlPlayLbl) tlPlayLbl.textContent = tlPlaying ? 'Pause' : 'Play';
      if (clipAudio) clipAudio.classList.toggle('is-playing', tlPlaying);
      if (tlPlaying) tickPlay();
      else if (tlRaf) cancelAnimationFrame(tlRaf);
    });
    cleanups.push(() => { tlPlaying = false; if (tlRaf) cancelAnimationFrame(tlRaf); });
  }

  /* -------------------- 4. LIVE FX OPTICAL PREVIEW + 59 FX CATALOG -------------------- */
  const FX_DATA = {
    light: [
      ['Deep Glow', '5 octavas · Chromatic · Tint', 'glow'],
      ['Light Wrap', 'Intensity · Width · Colour', 'bright'],
      ['CC Light Rays', 'Intensity · Radius · Center', 'rays'],
      ['Glow', 'Radius · Intensity', 'glow'],
      ['Neon Outline', 'Colour · Edges · Glow', 'neon'],
      ['Light Sweep', 'Speed · Width · Angle', 'bright'],
      ['Edge Detect', 'Strength 0–100%', 'contrast'],
      ['Gradient Ramp', 'Start · End · Angle · Blend', 'hue'],
      ['Lens Flare', 'Brightness · Center · Tint', 'rays'],
    ],
    distort: [
      ['Bulge', 'Strength −100…100 · Radius', 'zoom'],
      ['Twirl', 'Angle −720°…720° · Radius', 'hue'],
      ['Wave Warp', 'Strength · Wavelength · Speed', 'contrast'],
      ['Heat Haze', 'Strength · Scale · Speed', 'blur'],
      ['Kaleidoscope', 'Segments 2–24 · Angle', 'neon'],
      ['Motion Tile', 'Tiles 1–8 · Scroll', 'zoom'],
      ['Chromatic Aberration', 'Amount · Angle', 'neon'],
      ['Turbulent Displace', 'Amount · Size · Evolution', 'contrast'],
      ['Optics Compensation', 'Field of View −100…100', 'zoom'],
      ['Spherize', 'Radius · Strength · Center', 'zoom'],
      ['Mirror', 'Angle · Center X', 'bright'],
      ['RGB Split', 'Split · Angle (Deathcore)', 'neon'],
      ['Echo Trails', '1–8 Ecos · Decay · 4 Modos', 'glow'],
      ['Roughen', 'Grain · Strength', 'contrast'],
    ],
    color: [
      ['Black & White', 'Contrast −50…100', 'bw'],
      ['Invert', 'Amount 0–100%', 'invert'],
      ['Channel Mixer', 'Matriz 9 canales RGB', 'hue'],
      ['Duo Tone', 'Shadows · Lights 0–360°', 'hue'],
      ['Tritone', 'Shadows · Mid · High', 'hue'],
      ['Threshold', 'Level 0–100%', 'contrast'],
      ['Unmult', 'Negro → Alfa · Boost', 'glow'],
      ['Fill', 'Hue · Sat · Bright · Opac', 'hue'],
      ['Tint', 'Map Black · White · Amt', 'sepia'],
      ['Sepia', 'LUT 32³ Deathcore', 'sepia'],
      ['Film Portra', 'LUT 32³ Deathcore', 'sepia'],
      ['Day to Night', 'LUT 32³ Deathcore', 'night'],
      ['Infrared', 'LUT 32³ Deathcore', 'invert'],
      ['Cinematic', 'LUT 32³ Deathcore', 'contrast'],
      ['Anime', 'LUT 32³ Deathcore', 'neon'],
      ['Channel Shuffle', 'RGB Reorder', 'hue'],
    ],
    stylize: [
      ['Brush Strokes', 'Brush size · Flatten', 'contrast'],
      ['Drop Shadow', 'Respeta alfa · Softness', 'glow'],
      ['Mosaic', 'Block Size 1–100', 'blur'],
      ['Posterize', 'Levels 2–32', 'contrast'],
      ['Emboss', 'Relief 0–100', 'bw'],
      ['Linear Wipe', 'Completion · Angle · Feather', 'bright'],
      ['Venetian Blinds', 'Completion · Width · Dir', 'contrast'],
      ['Fractal Noise', 'Contrast · Scale · Evolution', 'bw'],
      ['Round Corners', 'Radius · Feather', 'bright'],
      ['CRT TV', 'Scanlines · Curvature', 'neon'],
      ['Old Film', 'Sepia · Grain · Flicker', 'sepia'],
      ['Bleach Bypass', 'Contrast 0–100', 'contrast'],
      ['VHS', 'Split · Lines (Retro)', 'neon'],
    ],
    blur: [
      ['Gaussian Blur', 'Radius 0–100', 'blur'],
      ['Directional Blur', 'Length · Angle −180°…180°', 'blur'],
      ['Dream Blur', 'Softness · Glow', 'glow'],
      ['Sharpen', 'Strength 0–100', 'contrast'],
      ['Lens Blur', 'Focus size · Blur', 'blur'],
      ['CC Radial Blur', 'Amount · Center X/Y', 'blur'],
      ['Unsharp Mask', 'Radius 1–50 · Amount 200%', 'contrast'],
    ],
    transitions: [
      ['Fade (2)', 'Dissolve (⌘D) · Dip to Black', 'bright'],
      ['Motion (8)', 'Slide · Push · Drop · Zoom · Cross Zoom · Vertigo · Whip Pan · Spin', 'zoom'],
      ['Effect (8)', 'Flash · Blur · Glitch · Neon · Mosaic · Shatter · Kaleidoscope · Burn', 'neon'],
      ['Reveal · Wipes (8)', 'Wipe · Diagonal Wipe · Blinds V/H · Color Push · Page Peel · Curtain · Wave Curtain', 'contrast'],
      ['Reveal · Shapes (8)', 'Heart · Star · Roll · Iris · Pixel Dissolve · Pinwheel · Diamond · Checkerboard', 'hue'],
      ['Reveal · Geo (8)', 'Spiral · Clock · Stripes · Bricks · Aperture · Box · Zigzag · Noise', 'glow'],
    ],
  };

  const fxPreviewImg = document.getElementById('fx-preview-img');
  const fxActiveTag = document.getElementById('fx-active-tag');
  const fxActiveName = document.getElementById('fx-active-name');
  const fxActiveDesc = document.getElementById('fx-active-desc');
  const fxAmount = document.getElementById('fx-amount');
  const fxAmountVal = document.getElementById('fx-amount-val');
  let activeFx = { name: 'Deep Glow', meta: '5 octavas · Chromatic · Tint', filter: 'glow' };

  const applyFxPreview = () => {
    const amt = Number(fxAmount ? fxAmount.value : 75) / 100;
    if (fxAmountVal) fxAmountVal.textContent = `${Math.round(amt * 100)}%`;
    if (fxActiveTag) fxActiveTag.textContent = `FX ACTIVO: ${activeFx.name.toUpperCase()} · ${Math.round(amt * 100)}%`;
    if (fxActiveName) fxActiveName.textContent = activeFx.name;
    if (fxActiveDesc) fxActiveDesc.textContent = `${activeFx.meta} · Preserva el canal alfa real y admite keyframes.`;
    if (!fxPreviewImg) return;

    const map = {
      glow: `brightness(${1 + amt * 0.45}) contrast(${1 + amt * 0.25}) saturate(${1 + amt * 0.6})`,
      bright: `brightness(${1 + amt * 0.55}) saturate(${1 + amt * 0.2})`,
      rays: `brightness(${1 + amt * 0.4}) contrast(${1 + amt * 0.45})`,
      neon: `saturate(${1 + amt * 1.6}) hue-rotate(${Math.round(amt * 55)}deg) contrast(${1 + amt * 0.3})`,
      contrast: `contrast(${1 + amt * 0.9})`,
      hue: `hue-rotate(${Math.round(amt * 150)}deg) saturate(${1 + amt * 0.5})`,
      blur: `blur(${(amt * 5.5).toFixed(1)}px)`,
      bw: `grayscale(${amt}) contrast(${1 + amt * 0.35})`,
      invert: `invert(${amt})`,
      sepia: `sepia(${amt}) contrast(${1 + amt * 0.15})`,
      night: `brightness(${1 - amt * 0.35}) hue-rotate(${Math.round(amt * -45)}deg) saturate(${1 + amt * 0.4})`,
      zoom: `contrast(${1 + amt * 0.2}) saturate(${1 + amt * 0.3})`,
    };
    fxPreviewImg.style.filter = map[activeFx.filter] || 'none';
    fxPreviewImg.style.transform = activeFx.filter === 'zoom' ? `scale(${(1 + amt * 0.16).toFixed(2)})` : 'scale(1)';
  };

  const fxGrid = document.getElementById('fx-grid');
  const bindFxClicks = () => {
    if (!fxGrid) return;
    fxGrid.querySelectorAll('.fx-item').forEach((btn) => {
      btn.addEventListener('click', () => {
        fxGrid.querySelectorAll('.fx-item').forEach((b) => b.classList.remove('selected'));
        btn.classList.add('selected');
        activeFx = { name: btn.dataset.fxName, meta: btn.dataset.fxMeta, filter: btn.dataset.fxFilter };
        applyFxPreview();
      });
    });
  };
  const renderFx = (cat) => {
    if (!fxGrid || !FX_DATA[cat]) return;
    fxGrid.innerHTML = FX_DATA[cat]
      .map(([name, meta, filter], idx) =>
        `<button class="fx-item${idx === 0 ? ' selected' : ''}" data-fx-name="${name}" data-fx-meta="${meta}" data-fx-filter="${filter}"><strong>${name}</strong><span>${meta}</span></button>`
      ).join('');
    const first = FX_DATA[cat][0];
    activeFx = { name: first[0], meta: first[1], filter: first[2] };
    bindFxClicks();
    applyFxPreview();
  };
  if (fxAmount) fxAmount.addEventListener('input', applyFxPreview);
  bindFxClicks();
  applyFxPreview();

  document.querySelectorAll('[data-fx-cat]').forEach((tab) => {
    tab.addEventListener('click', () => {
      document.querySelectorAll('[data-fx-cat]').forEach((t) => {
        t.classList.remove('active');
        t.setAttribute('aria-selected', 'false');
      });
      tab.classList.add('active');
      tab.setAttribute('aria-selected', 'true');
      renderFx(tab.dataset.fxCat);
    });
  });

  /* -------------------- 5. ANIMATED MCP LIVE STREAM -------------------- */
  const MCP_LOGS = {
    reel: [
      `<span class="ok">→</span> <span class="fn">set_sequence</span>({ width: 1080, height: 1920, fps: 30 })`,
      `<span class="ok">→</span> <span class="fn">analyze_media</span>({ asset: "beat.wav", beats: true })`,
      `<span class="ok">→</span> <span class="fn">auto_edit</span>({ sync_to_beat: true, draft: "MCPDraft" })`,
      `<span class="ok">→</span> <span class="fn">set_effects</span>({ clip: "@playhead", fx: "deepGlow", chromatic: 25 })`,
      `<span class="ok">→</span> <span class="fn">export</span>({ format: "mp4", codec: "hevc", loudness: -14 })`,
      `<span class="ok">✓</span> Aplicado al timeline en <strong>1 paso de Undo (⌘Z)</strong>`,
    ],
    '3d': [
      `<span class="ok">→</span> <span class="fn">add_title</span>({ text: "MOGA", is3D: true, extrusion_depth: 36 })`,
      `<span class="ok">→</span> <span class="fn">set_transform</span>({ mat_metal: 0.85, mat_rough: 0.22 })`,
      `<span class="ok">→</span> <span class="fn">add_null_3d</span>({ name: "Orbit_Rig" })`,
      `<span class="ok">→</span> <span class="fn">add_camera_layer</span>({ lens: "50mm", dof: true, parent: "Orbit_Rig" })`,
      `<span class="ok">→</span> <span class="fn">add_light_layer</span>({ type: "spot", casts_shadows: true })`,
      `<span class="ok">→</span> <span class="fn">set_keyframes</span>({ target: "Orbit_Rig", prop: "rotY", curve: "ease" })`,
      `<span class="ok">✓</span> Escena 3D lista · verificable con <span class="fn">get_frame</span>`,
    ],
    color: [
      `<span class="ok">→</span> <span class="fn">color_match</span>({ reference: "@camA", mode: "full_lut_33" })`,
      `<span class="ok">→</span> <span class="fn">set_audio</span>({ voice_isolation: 0.85 })`,
      `<span class="ok">→</span> <span class="fn">even_out_levels</span>({ target_db: -20 })`,
      `<span class="ok">→</span> <span class="fn">set_captions</span>({ from_transcript: true, highlight_word: true })`,
      `<span class="ok">✓</span> 100% local en Apple Silicon · LUT .cube guardada`,
    ],
  };
  const mcpLog = document.getElementById('mcp-log');
  let mcpTimer = null;
  document.querySelectorAll('[data-mcp-case]').forEach((btn) => {
    btn.addEventListener('click', () => {
      document.querySelectorAll('[data-mcp-case]').forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      const lines = MCP_LOGS[btn.dataset.mcpCase] || [];
      if (!mcpLog) return;
      if (mcpTimer) clearInterval(mcpTimer);
      if (prefersReduced) { mcpLog.innerHTML = lines.join('\n'); return; }
      mcpLog.innerHTML = '';
      let idx = 0;
      mcpTimer = setInterval(() => {
        if (idx >= lines.length) { clearInterval(mcpTimer); return; }
        mcpLog.innerHTML += (idx ? '\n' : '') + lines[idx];
        idx += 1;
      }, 95);
    });
  });

  /* -------------------- 6. LOUDNESS TARGET SELECTOR -------------------- */
  const lufsDesc = document.getElementById('lufs-desc');
  document.querySelectorAll('[data-lufs]').forEach((btn) => {
    btn.addEventListener('click', () => {
      document.querySelectorAll('[data-lufs]').forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      if (lufsDesc) lufsDesc.textContent = btn.dataset.lufs;
    });
  });

  /* -------------------- 7. CINEMATIC MOTION STACK (LENIS + GSAP) -------------------- */
  if (!prefersReduced && typeof window.gsap !== 'undefined') {
    const { gsap, ScrollTrigger } = window;
    if (ScrollTrigger) gsap.registerPlugin(ScrollTrigger);
    gsap.defaults({ ease: 'power3.out', duration: 0.85 });

    // Accessible split-word headings
    document.querySelectorAll('[data-split]').forEach((el) => {
      const walk = (node) => {
        if (node.nodeType === Node.TEXT_NODE) {
          const text = node.textContent;
          if (!text.trim()) return;
          const frag = document.createDocumentFragment();
          text.split(/(\s+)/).forEach((part) => {
            if (!part) return;
            if (/^\s+$/.test(part)) frag.appendChild(document.createTextNode(part));
            else {
              const outer = document.createElement('span');
              outer.className = 'split-word';
              outer.setAttribute('aria-hidden', 'true');
              const inner = document.createElement('span');
              inner.textContent = part;
              outer.appendChild(inner);
              frag.appendChild(outer);
            }
          });
          node.parentNode.replaceChild(frag, node);
        } else if (node.nodeType === Node.ELEMENT_NODE && node.tagName !== 'BR') {
          Array.from(node.childNodes).forEach(walk);
        }
      };
      Array.from(el.childNodes).forEach(walk);
    });

    // Sole smooth-scroll engine: Lenis (lerp: 0.08) synced to ScrollTrigger
    if (typeof window.Lenis !== 'undefined') {
      lenis = new window.Lenis({ lerp: 0.08, smoothWheel: true, wheelMultiplier: 0.92 });
      if (ScrollTrigger) {
        lenis.on('scroll', ScrollTrigger.update);
        gsap.ticker.add((time) => lenis && lenis.raf(time * 1000));
        gsap.ticker.lagSmoothing(0);
      }
      document.querySelectorAll('a[href^="#"]').forEach((anchor) => {
        anchor.addEventListener('click', (e) => {
          const target = document.querySelector(anchor.getAttribute('href'));
          if (target && lenis) { e.preventDefault(); lenis.scrollTo(target, { offset: -74 }); }
        });
      });
    }

    // Hero intro choreography
    gsap.from('#hero-heading .split-word > span', {
      yPercent: 68, opacity: 0, duration: 0.85, stagger: 0.042, ease: 'power4.out', clearProps: 'transform,opacity',
    });

    // Animated KPI counters
    document.querySelectorAll('.count-val').forEach((el) => {
      const target = Number(el.dataset.count);
      const decimals = Number(el.dataset.decimals || 0);
      const obj = { val: 0 };
      gsap.to(obj, {
        val: target, duration: 1.35, delay: 0.25, ease: 'power3.out',
        onUpdate: () => { el.textContent = obj.val.toFixed(decimals); },
      });
    });

    if (ScrollTrigger) {
      // Hero 3D Product Stage scroll-scrubbed glide
      const heroStage = document.getElementById('hero-stage');
      if (heroStage) {
        gsap.fromTo(heroStage,
          { rotateX: 11, scale: 0.93, y: 24 },
          {
            rotateX: 0, scale: 1, y: 0, ease: 'none',
            scrollTrigger: { trigger: '.hero-stage-wrap', start: 'top 90%', end: 'top 25%', scrub: 1.0 },
          }
        );
      }

      // Section headings
      document.querySelectorAll('section.band .section-title[data-split]').forEach((title) => {
        const words = title.querySelectorAll('.split-word > span');
        if (!words.length) return;
        gsap.from(words, {
          yPercent: 60, opacity: 0, duration: 0.78, stagger: 0.038, ease: 'power3.out', clearProps: 'transform,opacity',
          scrollTrigger: { trigger: title, start: 'top 84%', once: true },
        });
      });

      // Single reveal blocks
      document.querySelectorAll('[data-reveal]').forEach((el) => {
        gsap.from(el, {
          y: 34, opacity: 0, duration: 0.85, ease: 'power3.out', clearProps: 'transform,opacity',
          scrollTrigger: { trigger: el, start: 'top 84%', once: true },
        });
      });

      // Staggered card groups
      document.querySelectorAll('[data-reveal-group]').forEach((group) => {
        const items = group.querySelectorAll('[data-reveal-item]');
        if (!items.length) return;
        gsap.from(items, {
          y: 32, opacity: 0, duration: 0.78, stagger: 0.08, ease: 'power3.out', clearProps: 'transform,opacity',
          scrollTrigger: { trigger: group, start: 'top 82%', once: true },
        });
      });

      if (document.fonts && document.fonts.ready) {
        document.fonts.ready.then(() => ScrollTrigger.refresh());
      }
    }
  }

  /* -------------------- 8. THREE.JS SCENE A: HERO 3D SPATIAL FIELD -------------------- */
  const heroCanvas = document.getElementById('hero-webgl');
  if (heroCanvas && !prefersReduced && typeof window.THREE !== 'undefined') {
    try {
      const THREE = window.THREE;
      const renderer = new THREE.WebGLRenderer({ canvas: heroCanvas, alpha: true, antialias: true, powerPreference: 'high-performance' });
      renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.75));
      const scene = new THREE.Scene();
      const camera = new THREE.PerspectiveCamera(42, 16 / 9, 0.1, 100);
      camera.position.set(0, 0, 9);

      const l1 = new THREE.PointLight('#8B5CF6', 35, 25); l1.position.set(-5, 3, 4); scene.add(l1);
      const l2 = new THREE.PointLight('#A3E635', 28, 22); l2.position.set(5, -2, 4); scene.add(l2);
      scene.add(new THREE.AmbientLight('#24163D', 1.2));

      const rig = new THREE.Group();
      const ringA = new THREE.Mesh(
        new THREE.TorusGeometry(4.2, 0.015, 16, 120),
        new THREE.MeshBasicMaterial({ color: '#C4B5FD', transparent: true, opacity: 0.22 })
      );
      ringA.rotation.set(1.15, 0.25, 0);
      rig.add(ringA);

      const ringB = new THREE.Mesh(
        new THREE.TorusGeometry(5.1, 0.01, 16, 120),
        new THREE.MeshBasicMaterial({ color: '#A3E635', transparent: true, opacity: 0.28 })
      );
      ringB.rotation.set(1.4, -0.35, 0.2);
      rig.add(ringB);

      // Subtle floating obsidian crystal shards
      const shardGeo = new THREE.OctahedronGeometry(0.18, 0);
      const shardMat = new THREE.MeshPhysicalMaterial({ color: '#1B1033', metalness: 0.9, roughness: 0.15, emissive: '#4E2178', emissiveIntensity: 0.4 });
      const shards = [];
      for (let i = 0; i < 18; i++) {
        const m = new THREE.Mesh(shardGeo, i % 4 === 0 ? new THREE.MeshBasicMaterial({ color: '#A3E635', wireframe: true }) : shardMat);
        const a = (i / 18) * Math.PI * 2;
        m.position.set(Math.cos(a) * (3.6 + (i % 3) * 1.1), Math.sin(a) * (1.8 + (i % 2) * 1.2), -2 + (i % 4) * 0.8);
        m.scale.setScalar(0.5 + (i % 3) * 0.45);
        rig.add(m);
        shards.push(m);
      }
      scene.add(rig);

      const resize = () => {
        const w = heroCanvas.clientWidth || window.innerWidth;
        const h = heroCanvas.clientHeight || window.innerHeight;
        camera.aspect = w / Math.max(h, 1);
        camera.updateProjectionMatrix();
        renderer.setSize(w, h, false);
      };
      resize();
      window.addEventListener('resize', resize, { passive: true });

      let mx = 0; let my = 0;
      const onPointer = (e) => {
        mx = (e.clientX / window.innerWidth - 0.5) * 2;
        my = (e.clientY / window.innerHeight - 0.5) * 2;
      };
      if (!isCoarsePointer) window.addEventListener('pointermove', onPointer, { passive: true });

      let visible = true;
      const io = new IntersectionObserver((entries) => { visible = entries[0]?.isIntersecting ?? true; });
      io.observe(heroCanvas);

      let raf = null;
      const clock = new THREE.Clock();
      const tick = () => {
        raf = requestAnimationFrame(tick);
        if (!visible || document.hidden) return;
        const t = clock.getElapsedTime();
        rig.rotation.y += (mx * 0.25 - rig.rotation.y) * 0.04;
        rig.rotation.x += (my * 0.15 - rig.rotation.x) * 0.04;
        ringA.rotation.z = t * 0.08;
        ringB.rotation.z = -t * 0.06;
        shards.forEach((s, idx) => { s.rotation.x = t * 0.35 + idx; s.rotation.y = t * 0.28 + idx; });
        renderer.render(scene, camera);
      };
      tick();

      cleanups.push(() => {
        if (raf) cancelAnimationFrame(raf);
        io.disconnect();
        window.removeEventListener('resize', resize);
        window.removeEventListener('pointermove', onPointer);
        shardGeo.dispose(); shardMat.dispose();
        renderer.dispose();
      });
    } catch {
      heroCanvas.style.display = 'none';
    }
  }

  /* -------------------- 9. THREE.JS SCENE B: LIVE ORBITABLE 3D VIEWPORT -------------------- */
  const vpCanvas = document.getElementById('viewport-3d');
  const vpWrap = document.getElementById('viewport-3d-wrap');
  const lensHud = document.getElementById('lens-hud');

  if (vpCanvas && typeof window.THREE !== 'undefined') {
    try {
      const THREE = window.THREE;
      const renderer = new THREE.WebGLRenderer({ canvas: vpCanvas, alpha: true, antialias: true, powerPreference: 'high-performance' });
      renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.75));
      renderer.toneMapping = THREE.ACESFilmicToneMapping;
      renderer.toneMappingExposure = 1.25;

      const scene = new THREE.Scene();
      const camera = new THREE.PerspectiveCamera(38, 1.6, 0.1, 100);
      camera.position.set(0, 0.8, 5.4);
      camera.lookAt(0, 0, 0);

      const lLime = new THREE.PointLight('#A3E635', 42, 18); lLime.position.set(3.2, 2.8, 3.0); scene.add(lLime);
      const lPurp = new THREE.PointLight('#7C3AED', 52, 20); lPurp.position.set(-3.5, 1.2, 3.2); scene.add(lPurp);
      const lCyan = new THREE.PointLight('#38BDF8', 22, 16); lCyan.position.set(0, -2.5, 2.5); scene.add(lCyan);
      scene.add(new THREE.AmbientLight('#201336', 1.4));

      const subject = new THREE.Group();
      const knotGeo = new THREE.TorusKnotGeometry(1.05, 0.3, 180, 32, 2, 3);
      const knotMat = new THREE.MeshPhysicalMaterial({
        color: '#19102B', metalness: 0.94, roughness: 0.12, clearcoat: 1.0, clearcoatRoughness: 0.06,
        emissive: '#3B156E', emissiveIntensity: 0.42,
      });
      subject.add(new THREE.Mesh(knotGeo, knotMat));

      const cageGeo = new THREE.IcosahedronGeometry(1.82, 1);
      const cageMat = new THREE.MeshBasicMaterial({ color: '#C4B5FD', wireframe: true, transparent: true, opacity: 0.22 });
      subject.add(new THREE.Mesh(cageGeo, cageMat));

      // Glowing 3D Axis Gizmo X / Y / Z
      const axis = (v, col) => new THREE.Line(
        new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(0, 0, 0), new THREE.Vector3(...v)]),
        new THREE.LineBasicMaterial({ color: col })
      );
      subject.add(axis([2.4, 0, 0], '#EF4444'));
      subject.add(axis([0, 2.4, 0], '#22C55E'));
      subject.add(axis([0, 0, 2.4], '#38BDF8'));
      scene.add(subject);

      const grid = new THREE.GridHelper(16, 20, '#A3E635', '#4E2178');
      grid.position.y = -1.75; grid.material.opacity = 0.3; grid.material.transparent = true;
      scene.add(grid);

      const resize = () => {
        const w = vpCanvas.clientWidth || 540;
        const h = vpCanvas.clientHeight || 320;
        camera.aspect = w / Math.max(h, 1);
        camera.updateProjectionMatrix();
        renderer.setSize(w, h, false);
      };
      resize();
      window.addEventListener('resize', resize, { passive: true });

      // Drag to orbit
      let dragging = false; let px = 0; let py = 0;
      let rotY = 0.4; let rotX = 0.2;
      if (vpWrap) {
        vpWrap.addEventListener('pointerdown', (e) => { dragging = true; px = e.clientX; py = e.clientY; });
        window.addEventListener('pointermove', (e) => {
          if (!dragging) return;
          rotY += (e.clientX - px) * 0.008;
          rotX = Math.max(-1.1, Math.min(1.1, rotX + (e.clientY - py) * 0.008));
          px = e.clientX; py = e.clientY;
        }, { passive: true });
        window.addEventListener('pointerup', () => { dragging = false; });
      }

      // Lens 36mm FOV Switcher
      document.querySelectorAll('[data-lens]').forEach((btn) => {
        btn.addEventListener('click', () => {
          document.querySelectorAll('[data-lens]').forEach((b) => b.classList.remove('active'));
          btn.classList.add('active');
          const targetFov = Number(btn.dataset.fov || 38);
          if (lensHud) lensHud.textContent = `${btn.textContent.toUpperCase()} · FOV ${targetFov}° · Z-BUFFER 32-BIT`;
          if (!prefersReduced && typeof window.gsap !== 'undefined') {
            window.gsap.to(camera, {
              fov: targetFov, duration: 0.65, ease: 'power3.out',
              onUpdate: () => camera.updateProjectionMatrix(),
            });
          } else {
            camera.fov = targetFov;
            camera.updateProjectionMatrix();
          }
        });
      });

      let visible = true;
      const io = new IntersectionObserver((entries) => { visible = entries[0]?.isIntersecting ?? true; });
      io.observe(vpCanvas);

      let raf = null;
      const tick = () => {
        raf = requestAnimationFrame(tick);
        if (!visible || document.hidden) return;
        if (!dragging && !prefersReduced) rotY += 0.0055;
        subject.rotation.y += (rotY - subject.rotation.y) * 0.12;
        subject.rotation.x += (rotX - subject.rotation.x) * 0.12;
        renderer.render(scene, camera);
      };
      tick();

      cleanups.push(() => {
        if (raf) cancelAnimationFrame(raf);
        io.disconnect();
        window.removeEventListener('resize', resize);
        knotGeo.dispose(); knotMat.dispose(); cageGeo.dispose(); cageMat.dispose();
        renderer.dispose();
      });
    } catch {
      /* fallback background stays visible */
    }
  }

  /* -------------------- 10. CLEANUP ON UNLOAD -------------------- */
  window.addEventListener('pagehide', () => {
    if (lenis) { lenis.destroy(); lenis = null; }
    cleanups.forEach((fn) => fn());
  });
})();
