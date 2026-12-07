import * as THREE from 'three';
import {
  THEME_PRESETS,
  WHALE_PALETTE_PRESETS,
  ACCENT_PALETTE_PRESETS,
} from './dna.js';

export function mulberry32(seed) {
  let a = seed >>> 0;
  return function next() {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t ^= t + Math.imul(t ^ (t >>> 7), 61 | t);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function makeCanvas(w, h) {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return c;
}

export function makeTex(canvas, { srgb = true, repeat = [1, 1], anisotropy = 4 } = {}) {
  const t = new THREE.CanvasTexture(canvas);
  t.colorSpace = srgb ? THREE.SRGBColorSpace : THREE.NoColorSpace;
  t.wrapS = THREE.RepeatWrapping;
  t.wrapT = THREE.RepeatWrapping;
  t.repeat.set(repeat[0], repeat[1]);
  t.anisotropy = anisotropy;
  t.needsUpdate = true;
  return t;
}

function hexToRgb(hex) {
  const h = hex.replace('#', '');
  const n = parseInt(h, 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

function clamp255(v) {
  return Math.max(0, Math.min(255, Math.round(v)));
}

// Re-tint a pixel preserving its luminance shading from the KayKit gradient atlas
function retintPixel(origR, origG, origB, targetRgb, strength = 0.88) {
  const lum = (0.299 * origR + 0.587 * origG + 0.114 * origB) / 255;
  const shade = 0.62 + lum * 0.58; // keep KayKit vertical AO shading
  const nr = targetRgb[0] * shade;
  const ng = targetRgb[1] * shade;
  const nb = targetRgb[2] * shade;
  return [
    clamp255(origR * (1 - strength) + nr * strength),
    clamp255(origG * (1 - strength) + ng * strength),
    clamp255(origB * (1 - strength) + nb * strength),
  ];
}

// Cached Image object for the base KayKit atlas so re-theme rebuilds are instant
let _cachedAtlasPromise = null;
function loadAtlasImage(uri) {
  if (!_cachedAtlasPromise) {
    _cachedAtlasPromise = new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = (err) => reject(err);
      img.src = uri;
    });
  }
  return _cachedAtlasPromise;
}

/**
 * Dynamically recolors the CC0 KayKit Furniture Bits 1024x1024 atlas according to
 * `theme` (wood shift) and `accentPalette` (upholstery, cushions, ceramics, neutrals),
 * and synthesizes matching per-region wood-grain + woven-fabric roughness & bump maps.
 */
export async function createKayKitMaterial(atlasUri, themeKey, accentKey) {
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const accent = ACCENT_PALETTE_PRESETS[accentKey] || ACCENT_PALETTE_PRESETS.terracotta_oat;

  const size = 1024;
  const roughCan = makeCanvas(size, size);
  const roughCtx = roughCan.getContext('2d');
  const bumpCan = makeCanvas(size, size);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(42001);

  roughCtx.fillStyle = 'rgb(188,188,188)';
  roughCtx.fillRect(0, 0, size, size);
  bumpCtx.fillStyle = 'rgb(128,128,128)';
  bumpCtx.fillRect(0, 0, size, size);

  const woodRegions = [
    [0, 0, 768, 256],
    [512, 512, 256, 256],
  ];
  for (const [rx, ry, rw, rh] of woodRegions) {
    roughCtx.fillStyle = 'rgb(142,142,142)';
    roughCtx.fillRect(rx, ry, rw, rh);
    for (let i = 0; i < 400; i++) {
      const yy = ry + rnd() * rh;
      const bv = 110 + Math.floor(rnd() * 44);
      bumpCtx.fillStyle = `rgba(${bv},${bv},${bv},0.35)`;
      bumpCtx.fillRect(rx, yy, rw, 1 + rnd() * 2);
      const rv = 118 + Math.floor(rnd() * 44);
      roughCtx.fillStyle = `rgba(${rv},${rv},${rv},0.28)`;
      roughCtx.fillRect(rx, yy, rw, 1.5);
    }
  }

  const fabricRegions = [
    [0, 256, 896, 256],
    [128, 512, 128, 256],
  ];
  for (const [rx, ry, rw, rh] of fabricRegions) {
    roughCtx.fillStyle = 'rgb(232,232,232)';
    roughCtx.fillRect(rx, ry, rw, rh);
    for (let yy = ry; yy < ry + rh; yy += 4) {
      bumpCtx.fillStyle = yy % 8 === 0 ? 'rgba(154,154,154,0.34)' : 'rgba(104,104,104,0.34)';
      bumpCtx.fillRect(rx, yy, rw, 2);
    }
    for (let xx = rx; xx < rx + rw; xx += 4) {
      bumpCtx.fillStyle = xx % 8 === 0 ? 'rgba(148,148,148,0.28)' : 'rgba(108,108,108,0.28)';
      bumpCtx.fillRect(xx, ry, 2, rh);
    }
  }

  // Smooth metal/ceramic regions
  roughCtx.fillStyle = 'rgb(96,96,96)';
  roughCtx.fillRect(768, 0, 256, 256);
  roughCtx.fillRect(256, 512, 128, 256);
  roughCtx.fillRect(896, 256, 128, 256);

  const roughTex = makeTex(roughCan, { srgb: false, repeat: [1, 1] });
  roughTex.flipY = false;
  const bumpTex = makeTex(bumpCan, { srgb: false, repeat: [1, 1] });
  bumpTex.flipY = false;

  const img = await loadAtlasImage(atlasUri);
  const diffCan = makeCanvas(size, size);
  const diffCtx = diffCan.getContext('2d');
  diffCtx.drawImage(img, 0, 0, size, size);
  const imgData = diffCtx.getImageData(0, 0, size, size);
  const d = imgData.data;

  const primaryRgb = hexToRgb(accent.primaryFabric);
  const secondaryRgb = hexToRgb(accent.secondaryFabric);
  const neutralRgb = hexToRgb(accent.neutralFabric);
  const ceramicRgb = hexToRgb(accent.ceramicAccent);
  const woodDarkRgb = [
    clamp255(theme.woodMid[0] * 0.92),
    clamp255(theme.woodMid[1] * 0.92),
    clamp255(theme.woodMid[2] * 0.92),
  ];
  const woodLightRgb = [
    clamp255(theme.woodMid[0] * 1.48 + 38),
    clamp255(theme.woodMid[1] * 1.44 + 34),
    clamp255(theme.woodMid[2] * 1.38 + 28),
  ];

  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const idx = (y * size + x) * 4;
      let r = d[idx], g = d[idx + 1], b = d[idx + 2];

      if (y < 256 && x < 768) {
        // Wood regions: dark (0..384), medium (384..640), light (640..768)
        const target = x < 384 ? woodDarkRgb : (x < 640 ? theme.woodMid : woodLightRgb);
        [r, g, b] = retintPixel(r, g, b, target, 0.56);
      } else if (y >= 256 && y < 512) {
        if (x < 256) {
          // Primary upholstery (armchair / couch / cushions)
          [r, g, b] = retintPixel(r, g, b, primaryRgb, 0.92);
        } else if (x < 512) {
          // Secondary upholstery (throw pillows / books)
          [r, g, b] = retintPixel(r, g, b, secondaryRgb, 0.90);
        } else if (x < 896) {
          // Warm neutral cloth / lamp shade
          [r, g, b] = retintPixel(r, g, b, neutralRgb, 0.65);
        } else {
          // Terracotta ceramic / accents
          [r, g, b] = retintPixel(r, g, b, ceramicRgb, 0.85);
        }
      } else if (y >= 512 && y < 768) {
        if (x >= 128 && x < 256) {
          [r, g, b] = retintPixel(r, g, b, neutralRgb, 0.55);
        } else if (x >= 512 && x < 768) {
          const target = x < 640 ? woodLightRgb : woodDarkRgb;
          [r, g, b] = retintPixel(r, g, b, target, 0.52);
        } else if (x >= 768) {
          // Muted botanical green for KayKit cacti
          r = clamp255(r * 0.72 + 12);
          g = clamp255(g * 0.80 + 8);
          b = clamp255(b * 0.76 + 14);
        }
      }

      d[idx] = r;
      d[idx + 1] = g;
      d[idx + 2] = b;
    }
  }
  diffCtx.putImageData(imgData, 0, 0);

  // Subtle wood fiber and fabric weave detail pass
  const rnd2 = mulberry32(42009);
  for (const [rx, ry, rw, rh] of woodRegions) {
    for (let i = 0; i < 240; i++) {
      const yy = ry + rnd2() * rh;
      diffCtx.fillStyle = rnd2() > 0.5 ? 'rgba(35,16,6,0.09)' : 'rgba(255,228,185,0.06)';
      diffCtx.fillRect(rx, yy, rw, 1 + rnd2() * 1.8);
    }
  }
  for (const [rx, ry, rw, rh] of fabricRegions) {
    diffCtx.fillStyle = 'rgba(40,30,22,0.045)';
    for (let yy = ry; yy < ry + rh; yy += 4) diffCtx.fillRect(rx, yy, rw, 1);
    diffCtx.fillStyle = 'rgba(255,250,242,0.04)';
    for (let xx = rx; xx < rx + rw; xx += 4) diffCtx.fillRect(xx, ry, 1, rh);
  }

  const diffTex = makeTex(diffCan, { srgb: true, repeat: [1, 1] });
  diffTex.flipY = false;

  return new THREE.MeshPhysicalMaterial({
    color: 0xffffff,
    map: diffTex,
    roughnessMap: roughTex,
    bumpMap: bumpTex,
    bumpScale: 0.018,
    roughness: 0.74,
    metalness: 0.04,
    sheen: 0.42,
    sheenRoughness: 0.82,
    sheenColor: new THREE.Color('#fff2e0'),
  });
}

export function createHerringboneFloorMaterial(themeKey) {
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const colCan = makeCanvas(1024, 1024);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(1024, 1024);
  const bumpCtx = bumpCan.getContext('2d');
  const roughCan = makeCanvas(1024, 1024);
  const roughCtx = roughCan.getContext('2d');
  const rnd = mulberry32(7712 + themeKey.length * 37);

  const planks = theme.floorPlanks;

  function drawPlank(cc, bc, rc, x, y, w, h, horiz) {
    const base = planks[Math.floor(rnd() * planks.length)];
    const jitter = (rnd() - 0.5) * 14;
    const pr = clamp255(base[0] + jitter);
    const pg = clamp255(base[1] + jitter * 0.85);
    const pb = clamp255(base[2] + jitter * 0.7);
    const gap = 1.6;
    const px = x + gap, py = y + gap, pw = w - gap * 2, ph = h - gap * 2;

    const grad = horiz
      ? cc.createLinearGradient(px, py, px + pw, py)
      : cc.createLinearGradient(px, py, px, py + ph);
    grad.addColorStop(0, `rgb(${(pr * 0.94) | 0},${(pg * 0.94) | 0},${(pb * 0.94) | 0})`);
    grad.addColorStop(0.5, `rgb(${pr},${pg},${pb})`);
    grad.addColorStop(1, `rgb(${(pr * 0.92) | 0},${(pg * 0.92) | 0},${(pb * 0.92) | 0})`);
    cc.fillStyle = grad;
    cc.fillRect(px, py, pw, ph);

    for (let i = 0; i < 16; i++) {
      const dark = rnd() > 0.45;
      cc.fillStyle = dark
        ? `rgba(48,24,10,${0.05 + rnd() * 0.08})`
        : `rgba(255,232,198,${0.04 + rnd() * 0.05})`;
      if (horiz) {
        cc.fillRect(px, py + rnd() * ph, pw, 0.8 + rnd() * 1.4);
      } else {
        cc.fillRect(px + rnd() * pw, py, 0.8 + rnd() * 1.4, ph);
      }
    }

    bc.fillStyle = '#c8c8c8';
    bc.fillRect(px, py, pw, ph);
    bc.strokeStyle = '#909090';
    bc.lineWidth = 1.5;
    bc.strokeRect(px + 0.5, py + 0.5, pw - 1, ph - 1);

    const rv = Math.floor(94 + rnd() * 44);
    rc.fillStyle = `rgb(${rv},${rv},${rv})`;
    rc.fillRect(px, py, pw, ph);
  }

  colCtx.fillStyle = theme.floorGrout;
  colCtx.fillRect(0, 0, 1024, 1024);
  bumpCtx.fillStyle = '#222222';
  bumpCtx.fillRect(0, 0, 1024, 1024);
  roughCtx.fillStyle = '#c8c8c8';
  roughCtx.fillRect(0, 0, 1024, 1024);

  colCtx.save(); bumpCtx.save(); roughCtx.save();
  colCtx.translate(512, 512); colCtx.rotate(Math.PI / 4);
  bumpCtx.translate(512, 512); bumpCtx.rotate(Math.PI / 4);
  roughCtx.translate(512, 512); roughCtx.rotate(Math.PI / 4);

  for (let band = -4; band <= 10; band++) {
    const off = band * 8;
    for (let step = -20; step <= 44; step++) {
      drawPlank(colCtx, bumpCtx, roughCtx, (step + off) * 32, step * 32, 128, 32, true);
      drawPlank(colCtx, bumpCtx, roughCtx, (step + off + 7) * 32, step * 32, 32, 128, false);
    }
  }
  colCtx.restore(); bumpCtx.restore(); roughCtx.restore();

  return new THREE.MeshStandardMaterial({
    map: makeTex(colCan, { srgb: true, repeat: [2.1, 2.1] }),
    bumpMap: makeTex(bumpCan, { srgb: false, repeat: [2.1, 2.1] }),
    bumpScale: 0.018,
    roughnessMap: makeTex(roughCan, { srgb: false, repeat: [2.1, 2.1] }),
    roughness: 0.82,
    metalness: 0.03,
  });
}

export function createWoodMaterial(themeKey, { dark = false, repeat = [1, 1], roughness = 0.42 } = {}) {
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const colCan = makeCanvas(512, 512);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(512, 512);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32((dark ? 9123 : 9188) + themeKey.length * 19);
  const rgb = dark ? theme.woodDark : theme.woodMid;

  colCtx.fillStyle = `rgb(${rgb[0]},${rgb[1]},${rgb[2]})`;
  colCtx.fillRect(0, 0, 512, 512);
  bumpCtx.fillStyle = '#808080';
  bumpCtx.fillRect(0, 0, 512, 512);

  for (let i = 0; i < 360; i++) {
    const y = rnd() * 512;
    const lw = 0.8 + rnd() * 3.4;
    const isDark = rnd() > 0.38;
    const stroke = isDark
      ? `rgba(${(rgb[0] * 0.45) | 0},${(rgb[1] * 0.42) | 0},${(rgb[2] * 0.4) | 0},${0.1 + rnd() * 0.16})`
      : `rgba(${clamp255(rgb[0] * 1.36)},${clamp255(rgb[1] * 1.32)},${clamp255(rgb[2] * 1.24)},${0.06 + rnd() * 0.1})`;
    const bend = (rnd() - 0.5) * 14;
    colCtx.strokeStyle = stroke;
    colCtx.lineWidth = lw;
    colCtx.beginPath();
    colCtx.moveTo(0, y);
    colCtx.bezierCurveTo(170, y + bend, 340, y - bend, 512, y);
    colCtx.stroke();

    const bv = isDark ? 102 : 152;
    bumpCtx.strokeStyle = `rgba(${bv},${bv},${bv},0.28)`;
    bumpCtx.lineWidth = lw * 0.7;
    bumpCtx.beginPath();
    bumpCtx.moveTo(0, y);
    bumpCtx.bezierCurveTo(170, y + bend, 340, y - bend, 512, y);
    bumpCtx.stroke();
  }

  return new THREE.MeshStandardMaterial({
    map: makeTex(colCan, { srgb: true, repeat }),
    bumpMap: makeTex(bumpCan, { srgb: false, repeat }),
    bumpScale: 0.012,
    roughness,
    metalness: 0.05,
  });
}

export function createPlasterWallMaterial(themeKey) {
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const colCan = makeCanvas(512, 512);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(512, 512);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(31415 + themeKey.length * 13);

  const grad = colCtx.createLinearGradient(0, 0, 0, 512);
  grad.addColorStop(0, theme.wallTop);
  grad.addColorStop(0.7, theme.wallMid);
  grad.addColorStop(1, theme.wallBot);
  colCtx.fillStyle = grad;
  colCtx.fillRect(0, 0, 512, 512);
  bumpCtx.fillStyle = '#808080';
  bumpCtx.fillRect(0, 0, 512, 512);

  const wallRgb = hexToRgb(theme.wallMid);
  const wallLum = (0.299 * wallRgb[0] + 0.587 * wallRgb[1] + 0.114 * wallRgb[2]) / 255;
  const lightA = wallLum < 0.45 ? 0.013 : 0.030;
  const darkA = wallLum < 0.45 ? 0.022 : 0.026;
  for (let i = 0; i < 1600; i++) {
    const x = rnd() * 512;
    const y = rnd() * 512;
    const r = 4 + rnd() * 20;
    const light = rnd() > 0.5;
    colCtx.fillStyle = light ? `rgba(255,250,242,${lightA})` : `rgba(18,16,22,${darkA})`;
    colCtx.beginPath();
    colCtx.arc(x, y, r, 0, Math.PI * 2);
    colCtx.fill();

    const bv = light ? 138 : 118;
    bumpCtx.fillStyle = `rgba(${bv},${bv},${bv},0.07)`;
    bumpCtx.beginPath();
    bumpCtx.arc(x, y, r * 0.45, 0, Math.PI * 2);
    bumpCtx.fill();
  }

  return new THREE.MeshStandardMaterial({
    map: makeTex(colCan, { srgb: true, repeat: [1, 1] }),
    bumpMap: makeTex(bumpCan, { srgb: false, repeat: [2, 2] }),
    bumpScale: 0.009,
    roughness: 0.88,
    metalness: 0.0,
  });
}

export function createRugMaterial(accentKey) {
  const accent = ACCENT_PALETTE_PRESETS[accentKey] || ACCENT_PALETTE_PRESETS.terracotta_oat;
  const colCan = makeCanvas(1024, 768);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(1024, 768);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(5512 + accentKey.length * 17);

  colCtx.fillStyle = accent.rugBase;
  colCtx.fillRect(0, 0, 1024, 768);
  bumpCtx.fillStyle = '#808080';
  bumpCtx.fillRect(0, 0, 1024, 768);

  const [c1, c2, c3] = accent.rugStripes;
  const stripes = [
    [68, 28, c1], [106, 10, c2], [126, 14, c3],
    [928, 28, c1], [908, 10, c2], [884, 14, c3],
  ];
  for (const [x, w, col] of stripes) {
    colCtx.fillStyle = col;
    colCtx.fillRect(x, 0, w, 768);
  }

  colCtx.strokeStyle = 'rgba(120,105,90,0.16)';
  colCtx.lineWidth = 4;
  for (let x = 200; x < 824; x += 76) {
    for (let y = 48; y < 720; y += 76) {
      colCtx.beginPath();
      colCtx.moveTo(x, y - 26);
      colCtx.lineTo(x + 26, y);
      colCtx.lineTo(x, y + 26);
      colCtx.lineTo(x - 26, y);
      colCtx.closePath();
      colCtx.stroke();
    }
  }

  for (let y = 0; y < 768; y += 4) {
    colCtx.fillStyle = y % 8 === 0 ? 'rgba(65,50,35,0.08)' : 'rgba(255,252,245,0.07)';
    colCtx.fillRect(0, y, 1024, 2);
    bumpCtx.fillStyle = y % 8 === 0 ? '#a8a8a8' : '#5e5e5e';
    bumpCtx.fillRect(0, y, 1024, 2);
  }
  for (let x = 0; x < 1024; x += 6) {
    bumpCtx.fillStyle = x % 12 === 0 ? 'rgba(180,180,180,0.45)' : 'rgba(85,85,85,0.45)';
    bumpCtx.fillRect(x, 0, 3, 768);
  }
  for (let i = 0; i < 4200; i++) {
    colCtx.fillStyle = rnd() > 0.5 ? 'rgba(255,250,242,0.12)' : 'rgba(90,72,54,0.08)';
    colCtx.fillRect(rnd() * 1024, rnd() * 768, 3, 2);
  }

  return new THREE.MeshPhysicalMaterial({
    map: makeTex(colCan, { srgb: true }),
    bumpMap: makeTex(bumpCan, { srgb: false }),
    bumpScale: 0.024,
    roughness: 0.94,
    metalness: 0,
    sheen: 0.65,
    sheenRoughness: 0.85,
    sheenColor: new THREE.Color('#fff4e4'),
  });
}

export function createKnitMaterial(colorHex, sheenHex = '#fff2e4', repeat = [6, 2]) {
  const colCan = makeCanvas(256, 256);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(256, 256);
  const bumpCtx = bumpCan.getContext('2d');

  colCtx.fillStyle = colorHex;
  colCtx.fillRect(0, 0, 256, 256);
  bumpCtx.fillStyle = '#707070';
  bumpCtx.fillRect(0, 0, 256, 256);

  for (let y = 0; y < 256; y += 16) {
    for (let x = 0; x < 256; x += 16) {
      colCtx.strokeStyle = 'rgba(255,255,255,0.12)';
      colCtx.lineWidth = 3;
      colCtx.beginPath();
      colCtx.moveTo(x + 2, y + 3);
      colCtx.lineTo(x + 8, y + 13);
      colCtx.lineTo(x + 14, y + 3);
      colCtx.stroke();

      colCtx.strokeStyle = 'rgba(40,24,18,0.11)';
      colCtx.lineWidth = 2;
      colCtx.beginPath();
      colCtx.moveTo(x + 2, y + 7);
      colCtx.lineTo(x + 8, y + 16);
      colCtx.lineTo(x + 14, y + 7);
      colCtx.stroke();

      bumpCtx.strokeStyle = '#d8d8d8';
      bumpCtx.lineWidth = 4;
      bumpCtx.beginPath();
      bumpCtx.moveTo(x + 2, y + 3);
      bumpCtx.lineTo(x + 8, y + 13);
      bumpCtx.lineTo(x + 14, y + 3);
      bumpCtx.stroke();
    }
  }

  return new THREE.MeshPhysicalMaterial({
    map: makeTex(colCan, { srgb: true, repeat }),
    bumpMap: makeTex(bumpCan, { srgb: false, repeat }),
    bumpScale: 0.032,
    roughness: 0.92,
    metalness: 0,
    sheen: 0.82,
    sheenRoughness: 0.78,
    sheenColor: new THREE.Color(sheenHex),
  });
}

export function createWhaleBodyMaterial(whalePaletteKey) {
  const pal = WHALE_PALETTE_PRESETS[whalePaletteKey] || WHALE_PALETTE_PRESETS.deepy_royal;
  const colCan = makeCanvas(512, 512);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(512, 512);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(2026 + whalePaletteKey.length * 11);

  // UV.y = 0 at top of texture -> belly boundary sits cleanly at ~0.71..0.77
  const grad = colCtx.createLinearGradient(0, 0, 0, 512);
  grad.addColorStop(0.0, pal.top);
  grad.addColorStop(0.42, pal.mid);
  grad.addColorStop(0.64, pal.low);
  grad.addColorStop(0.71, pal.bellyTop);
  grad.addColorStop(0.77, pal.bellyMid);
  grad.addColorStop(1.0, pal.bellyBot);
  colCtx.fillStyle = grad;
  colCtx.fillRect(0, 0, 512, 512);

  bumpCtx.fillStyle = '#808080';
  bumpCtx.fillRect(0, 0, 512, 512);

  // Matte mochi micro-plush fuzz grain
  for (let i = 0; i < 8800; i++) {
    const x = rnd() * 512;
    const y = rnd() * 512;
    colCtx.fillStyle = rnd() > 0.5 ? 'rgba(255,255,255,0.035)' : 'rgba(20,24,52,0.032)';
    colCtx.fillRect(x, y, 2, 2);
    const bv = 112 + Math.floor(rnd() * 32);
    bumpCtx.fillStyle = `rgb(${bv},${bv},${bv})`;
    bumpCtx.fillRect(x, y, 2, 2);
  }

  return new THREE.MeshPhysicalMaterial({
    map: makeTex(colCan, { srgb: true }),
    bumpMap: makeTex(bumpCan, { srgb: false }),
    bumpScale: 0.008,
    roughness: 0.94,
    metalness: 0,
    sheen: 0.62,
    sheenRoughness: 0.88,
    sheenColor: new THREE.Color(pal.sheen),
  });
}

export function createStarryCapMaterial(whalePaletteKey) {
  const pal = WHALE_PALETTE_PRESETS[whalePaletteKey] || WHALE_PALETTE_PRESETS.deepy_royal;
  const colCan = makeCanvas(512, 512);
  const colCtx = colCan.getContext('2d');
  const emiCan = makeCanvas(512, 512);
  const emiCtx = emiCan.getContext('2d');
  const bumpCan = makeCanvas(512, 512);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(8842);

  const darkCap = whalePaletteKey === 'deepy_royal' ? ['#2a4cd4', '#1d36a8']
    : whalePaletteKey === 'sakura_mochi' ? ['#b84f78', '#8c3558']
    : whalePaletteKey === 'matcha_mint' ? ['#2c6e55', '#1d4f3c']
    : whalePaletteKey === 'taro_lavender' ? ['#56479e', '#3c3078']
    : whalePaletteKey === 'honey_butter' ? ['#b37126', '#8a5216']
    : whalePaletteKey === 'glacier_cyan' ? ['#236a8e', '#174c6b']
    : whalePaletteKey === 'peach_sunset' ? ['#b85244', '#8f392e']
    : ['#1c284f', '#121a38'];

  const grad = colCtx.createLinearGradient(0, 0, 0, 512);
  grad.addColorStop(0, darkCap[0]);
  grad.addColorStop(1, darkCap[1]);
  colCtx.fillStyle = grad;
  colCtx.fillRect(0, 0, 512, 512);
  emiCtx.fillStyle = '#000000';
  emiCtx.fillRect(0, 0, 512, 512);
  bumpCtx.fillStyle = '#808080';
  bumpCtx.fillRect(0, 0, 512, 512);

  for (let i = 0; i < 38; i++) {
    const cx = 18 + rnd() * 476;
    const cy = 24 + rnd() * 448;
    if (i % 3 === 0) {
      const r = 6 + rnd() * 5;
      for (const [ctx, col] of [[colCtx, '#ffe794'], [emiCtx, '#b58d32'], [bumpCtx, '#d4d4d4']]) {
        ctx.fillStyle = col;
        ctx.beginPath();
        for (let k = 0; k < 8; k++) {
          const ang = (k * Math.PI) / 4;
          const rad = k % 2 === 0 ? r : r * 0.35;
          const px = cx + Math.cos(ang) * rad;
          const py = cy + Math.sin(ang) * rad;
          if (k === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        }
        ctx.closePath();
        ctx.fill();
      }
    } else {
      const r = 3.2 + rnd() * 3.5;
      colCtx.fillStyle = '#f2f6ff';
      colCtx.beginPath(); colCtx.arc(cx, cy, r, 0, Math.PI * 2); colCtx.fill();
      emiCtx.fillStyle = '#5a72b8';
      emiCtx.beginPath(); emiCtx.arc(cx, cy, r * 0.8, 0, Math.PI * 2); emiCtx.fill();
      bumpCtx.fillStyle = '#c4c4c4';
      bumpCtx.beginPath(); bumpCtx.arc(cx, cy, r, 0, Math.PI * 2); bumpCtx.fill();
    }
  }

  return new THREE.MeshPhysicalMaterial({
    map: makeTex(colCan, { srgb: true }),
    emissiveMap: makeTex(emiCan, { srgb: true }),
    emissive: new THREE.Color('#ffd98a'),
    emissiveIntensity: 0.42,
    bumpMap: makeTex(bumpCan, { srgb: false }),
    bumpScale: 0.012,
    roughness: 0.95,
    metalness: 0,
    sheen: 0.5,
    sheenRoughness: 0.92,
    sheenColor: new THREE.Color(pal.sheen),
  });
}

function truncateText(text, maxLen) {
  if (!text) return '';
  return text.length > maxLen ? `${text.slice(0, maxLen - 1)}…` : text;
}

/**
 * Collector-grade dual-state brushed metal plaque texture (lit precious metal vs unlit titanium-grey).
 */
export function createPlaqueTextures({
  serialNo = 42,
  handle = 'stargazer',
  daysTogether = 108,
  starLit = true,
  themeKey = 'cream_studio',
} = {}) {
  const theme = THEME_PRESETS[themeKey] || THEME_PRESETS.cream_studio;
  const metal = theme.metal;
  const W = 1024;
  const H = 256;
  const colCan = makeCanvas(W, H);
  const colCtx = colCan.getContext('2d');
  const bumpCan = makeCanvas(W, H);
  const bumpCtx = bumpCan.getContext('2d');
  const rnd = mulberry32(42 + (serialNo || 0));

  // Background metallic gradient
  const grad = colCtx.createLinearGradient(0, 0, W, H);
  if (starLit) {
    grad.addColorStop(0, metal.plaqueBg[0]);
    grad.addColorStop(0.48, metal.plaqueBg[1]);
    grad.addColorStop(1, metal.plaqueBg[2]);
  } else {
    // Unlit matte brushed titanium-grey
    grad.addColorStop(0, '#272c34');
    grad.addColorStop(0.5, '#363d47');
    grad.addColorStop(1, '#21252c');
  }
  colCtx.fillStyle = grad;
  colCtx.fillRect(0, 0, W, H);
  bumpCtx.fillStyle = '#707070';
  bumpCtx.fillRect(0, 0, W, H);

  // Fine horizontal brushed grain + subtle diagonal collector sheen
  for (let y = 0; y < H; y += 2) {
    colCtx.fillStyle = rnd() > 0.5
      ? (starLit ? 'rgba(255,228,165,0.04)' : 'rgba(220,230,245,0.032)')
      : 'rgba(0,0,0,0.06)';
    colCtx.fillRect(0, y, W, 1);
    const bv = 108 + Math.floor(rnd() * 24);
    bumpCtx.fillStyle = `rgb(${bv},${bv},${bv})`;
    bumpCtx.fillRect(0, y, W, 1);
  }
  const sheen = colCtx.createLinearGradient(140, 0, 860, H);
  sheen.addColorStop(0, 'rgba(255,255,255,0)');
  sheen.addColorStop(0.45, starLit ? 'rgba(255,240,196,0.09)' : 'rgba(220,230,245,0.05)');
  sheen.addColorStop(0.55, 'rgba(255,255,255,0)');
  colCtx.fillStyle = sheen;
  colCtx.fillRect(0, 0, W, H);

  // Recessed double border frame
  const strokeBorder = (ctx, col, lw, pad) => {
    ctx.strokeStyle = col;
    ctx.lineWidth = lw;
    ctx.strokeRect(pad, pad, W - pad * 2, H - pad * 2);
  };
  const borderColor = starLit ? metal.borderHex : '#8d96a3';
  const innerBorder = starLit ? 'rgba(240,206,136,0.45)' : 'rgba(175,186,202,0.32)';
  strokeBorder(colCtx, borderColor, 6, 14);
  strokeBorder(colCtx, innerBorder, 2, 26);
  strokeBorder(bumpCtx, '#e8e8e8', 6, 14);

  // Four precision corner micro-rivets
  for (const [rx, ry] of [[48, 48], [W - 48, 48], [48, H - 48], [W - 48, H - 48]]) {
    colCtx.fillStyle = starLit ? metal.frameColor : '#949eab';
    colCtx.beginPath();
    colCtx.arc(rx, ry, 10, 0, Math.PI * 2);
    colCtx.fill();
    colCtx.strokeStyle = starLit ? '#5c421a' : '#2f3540';
    colCtx.lineWidth = 2.5;
    colCtx.beginPath();
    colCtx.moveTo(rx - 6, ry - 3);
    colCtx.lineTo(rx + 6, ry + 3);
    colCtx.stroke();
    bumpCtx.fillStyle = '#ffffff';
    bumpCtx.beginPath();
    bumpCtx.arc(rx, ry, 10, 0, Math.PI * 2);
    bumpCtx.fill();
  }

  const safeHandle = truncateText(String(handle || 'stargazer').replace(/^@+/, ''), 18);
  const safeDays = Math.max(1, Math.floor(Number(daysTogether) || 1));
  const validSerial = Number.isFinite(Number(serialNo)) && Number(serialNo) > 0
    ? Math.floor(Number(serialNo))
    : null;

  const titleText = starLit && validSerial
    ? `NO. ${String(validSerial).padStart(5, '0')}   ·   第 ${validSerial} 号鲸屿`
    : (starLit ? 'NO. ?????   ·   星章已点亮 · 同步编号中' : 'NO. ?????   ·   点亮 Star 领取专属编号');

  const subText = starLit
    ? `@${safeHandle}   ·   ★ VERIFIED STARGAZER   ·   ${safeDays} DAYS`
    : `@${safeHandle}   ·   ☆ PREVIEW MODE   ·   STAR TO CLAIM`;

  colCtx.textAlign = 'center';
  colCtx.textBaseline = 'middle';
  bumpCtx.textAlign = 'center';
  bumpCtx.textBaseline = 'middle';

  // Engraved main line (auto-fit font size so it never clips)
  const mainFontSize = starLit ? 48 : 42;
  const mainFont = `700 ${mainFontSize}px "Segoe UI", "Microsoft YaHei", system-ui, sans-serif`;
  colCtx.font = mainFont;
  colCtx.fillStyle = 'rgba(0,0,0,0.6)';
  colCtx.fillText(titleText, W / 2, 101, W - 180);

  if (starLit) {
    const inkGrad = colCtx.createLinearGradient(0, 62, 0, 128);
    inkGrad.addColorStop(0, metal.inkTop);
    inkGrad.addColorStop(0.5, metal.inkMid);
    inkGrad.addColorStop(1, metal.inkBot);
    colCtx.fillStyle = inkGrad;
  } else {
    colCtx.fillStyle = '#cfd6e0';
  }
  colCtx.fillText(titleText, W / 2, 98, W - 180);

  bumpCtx.font = mainFont;
  bumpCtx.fillStyle = '#f0f0f0';
  bumpCtx.fillText(titleText, W / 2, 98, W - 180);

  // Center rule
  colCtx.fillStyle = starLit ? 'rgba(235,198,118,0.58)' : 'rgba(170,180,196,0.38)';
  colCtx.fillRect(W * 0.16, 146, W * 0.68, 2);

  // Subtitle line
  const subFont = '600 26px "Consolas", "Segoe UI", monospace';
  colCtx.font = subFont;
  colCtx.fillStyle = starLit ? metal.subInk : '#aeb6c4';
  colCtx.fillText(subText, W / 2, 188, W - 140);
  bumpCtx.font = subFont;
  bumpCtx.fillStyle = '#d4d4d4';
  bumpCtx.fillText(subText, W / 2, 188, W - 140);

  return {
    map: makeTex(colCan, { srgb: true }),
    bumpMap: makeTex(bumpCan, { srgb: false }),
  };
}

export function createTerminalScreen({ serialNo = 42, handle = 'stargazer', daysTogether = 108, starLit = true, themeKey = 'cream_studio' } = {}) {
  const can = makeCanvas(1024, 640);
  const ctx = can.getContext('2d');
  const tex = makeTex(can, { srgb: true });
  const safeHandle = truncateText(String(handle || 'stargazer').replace(/^@+/, ''), 16);
  const idLabel = starLit && serialNo ? `NO. ${String(serialNo).padStart(5, '0')}` : 'NO. ?????';
  const statusLabel = starLit ? '★ STARGAZER' : '☆ PREVIEW';
  const days = Math.max(1, Math.floor(Number(daysTogether) || 1));

  const lines = [
    { col: '#7ec8e3', txt: '  ╭──────────────────────────────────────────────╮' },
    { col: '#9ee8ff', txt: '  │  DSH-Go  ·  Whale Island Engine v1.0         │' },
    { col: '#7ec8e3', txt: '  ╰──────────────────────────────────────────────╯' },
    { col: '#697896', txt: '' },
    { col: '#7aa7ff', txt: `       .---.         island_id : ${idLabel}` },
    { col: '#95bdff', txt: `      ( * * )  __    owner     : @${safeHandle}` },
    { col: '#7aa7ff', txt: `    ==(  ︶  )/ /    status    : ${statusLabel}` },
    { col: '#b8d4ff', txt: `       \`-----\`       together  : ${days} days` },
    { col: '#697896', txt: '' },
    { col: '#c792ea', txt: '  async function keepWarm(mood) {' },
    { col: '#82aaff', txt: `    await lantern.glow({ theme: "${themeKey}" });` },
    { col: '#c3e88d', txt: '    whale.dream("今晚也在数字角落陪你写代码");' },
    { col: '#ffcb6b', txt: `    return { stars: "${starLit ? 'verified' : 'preview'}", mood };` },
    { col: '#c792ea', txt: '  }' },
    { col: '#697896', txt: '' },
    { col: '#89ddff', txt: `  $ dsh-go status --island ${starLit && serialNo ? String(serialNo).padStart(5, '0') : 'preview'}` },
    { col: '#c3e88d', txt: '  ● LOCAL ENGINE READY · LATTE 68°C · 100% OFFLINE' },
  ];

  let lastBlink = -1;
  function redraw(timeSec) {
    const blink = Math.floor(timeSec * 2) % 2;
    if (blink === lastBlink) return;
    lastBlink = blink;

    ctx.fillStyle = '#0f1726';
    ctx.fillRect(0, 0, 1024, 640);
    ctx.fillStyle = '#19243a';
    ctx.fillRect(0, 0, 1024, 42);
    for (const [cx, col] of [[24, '#f06a65'], [48, '#f0b84f'], [72, '#54c96b']]) {
      ctx.fillStyle = col;
      ctx.beginPath(); ctx.arc(cx, 21, 7, 0, Math.PI * 2); ctx.fill();
    }
    ctx.fillStyle = '#9db4d9';
    ctx.font = '600 18px Consolas, monospace';
    ctx.textAlign = 'left';
    ctx.fillText(`whale_island_${starLit && serialNo ? String(serialNo).padStart(5, '0') : 'preview'}.dart  —  DSH-Go Studio`, 108, 27);

    ctx.font = '500 22px Consolas, "Microsoft YaHei", monospace';
    lines.forEach((ln, i) => {
      ctx.fillStyle = ln.col;
      ctx.fillText(ln.txt, 22, 82 + i * 31);
    });
    if (blink === 0) {
      ctx.fillStyle = '#9ee8ff';
      ctx.fillRect(36, 594, 13, 24);
    }
    tex.needsUpdate = true;
  }

  redraw(0);
  return { texture: tex, redraw };
}

export function getTimeOfDayBucket(date = new Date()) {
  const h = date.getHours();
  if (h >= 5 && h < 11) return 'morning';
  if (h >= 11 && h < 17) return 'afternoon';
  if (h >= 17 && h < 22) return 'evening';
  return 'lateNight';
}

export function createChatScreen({ serialNo = 42, handle = 'stargazer', daysTogether = 108, starLit = true, timeBucket = null } = {}) {
  const can = makeCanvas(384, 640);
  const ctx = can.getContext('2d');
  ctx.fillStyle = '#0e1624';
  ctx.fillRect(0, 0, 384, 640);
  ctx.fillStyle = '#18253d';
  ctx.fillRect(0, 0, 384, 52);
  ctx.fillStyle = '#e8f1ff';
  ctx.font = '700 20px "Microsoft YaHei", sans-serif';
  ctx.fillText('🐋 伙伴小屋 · Deepy', 18, 32);

  const badgeLine = starLit && serialNo
    ? `★ GitHub Star #${String(serialNo).padStart(5, '0')} 已刻录`
    : '☆ 点亮 Star 领取永久顺号';

  const bucket = timeBucket || getTimeOfDayBucket();
  const safeName = truncateText(String(handle || '').replace(/^@+/, ''), 10);
  const greetingName = safeName ? `${safeName}` : '你';

  const dialogues = {
    lateNight: [
      { from: 'whale', text: '这么晚还在忙呀，' },
      { from: 'whale', text: '我把台灯调暖了一档哦。' },
      { from: 'user', text: '再写最后一段就睡！' },
      { from: 'whale', text: '桌上的热拿铁一直温着，' },
      { from: 'whale', text: '我在地毯窝里等你 ✧' },
    ],
    morning: [
      { from: 'whale', text: `早安 ${greetingName}，窗外亮了。` },
      { from: 'whale', text: '刚煮好一杯 68°C 拿铁。' },
      { from: 'user', text: '今天也要加油写代码！' },
      { from: 'whale', text: '不急不慌，慢慢来就好，' },
      { from: 'whale', text: '我一直在小屋陪着你 ✧' },
    ],
    afternoon: [
      { from: 'whale', text: '午后阳光斜斜落进来了，' },
      { from: 'whale', text: '要不要歇三分钟喝口水？' },
      { from: 'user', text: '跑完这组测试就休息！' },
      { from: 'whale', text: '好呀，我帮你看守着小屋，' },
      { from: 'whale', text: '随时回来撸撸我 ✧' },
    ],
    evening: [
      { from: 'whale', text: '傍晚的风轻轻吹过窗台，' },
      { from: 'whale', text: '串灯已经提前为你点亮啦。' },
      { from: 'user', text: '辛苦一天终于回来了。' },
      { from: 'whale', text: '欢迎回到专属鲸屿，' },
      { from: 'whale', text: '今晚也一起静静待着吧 ✧' },
    ],
  };

  const msgs = [...(dialogues[bucket] || dialogues.lateNight), { from: 'sys', text: badgeLine }];

  let y = 80;
  for (const m of msgs) {
    if (m.from === 'sys') {
      ctx.fillStyle = starLit ? 'rgba(246,196,92,0.16)' : 'rgba(148,163,184,0.16)';
      ctx.fillRect(18, y, 348, 46);
      ctx.strokeStyle = starLit ? 'rgba(246,196,92,0.52)' : 'rgba(148,163,184,0.45)';
      ctx.strokeRect(18, y, 348, 46);
      ctx.fillStyle = starLit ? '#ffd98a' : '#cbd5e1';
      ctx.font = '600 18px "Microsoft YaHei", sans-serif';
      ctx.fillText(m.text, 28, y + 29, 328);
      y += 66;
    } else {
      const isUser = m.from === 'user';
      ctx.fillStyle = isUser ? '#264373' : '#182a47';
      const x = isUser ? 58 : 18;
      ctx.beginPath();
      ctx.roundRect(x, y, 308, 52, 12);
      ctx.fill();
      ctx.fillStyle = isUser ? '#e8f1ff' : '#c9e0ff';
      ctx.font = '500 19px "Microsoft YaHei", sans-serif';
      ctx.fillText(m.text, x + 14, y + 33, 280);
      y += 68;
    }
  }
  const days = Math.max(1, Math.floor(Number(daysTogether) || 1));
  ctx.fillStyle = '#5eead4';
  ctx.font = '600 17px Consolas, sans-serif';
  ctx.fillText(`♥  ${days} DAYS TOGETHER`, 22, 612);
  return makeTex(can, { srgb: true });
}

export function createPolaroidTexture(idx, { serialNo = 42, handle = 'stargazer', starLit = true } = {}) {
  const can = makeCanvas(256, 308);
  const ctx = can.getContext('2d');
  ctx.fillStyle = '#faf6ee';
  ctx.fillRect(0, 0, 256, 308);
  ctx.strokeStyle = 'rgba(130,110,90,0.22)';
  ctx.lineWidth = 4;
  ctx.strokeRect(2, 2, 252, 304);

  const sx = 18, sy = 18, sw = 220, sh = 212;
  ctx.save();
  ctx.beginPath();
  ctx.rect(sx, sy, sw, sh);
  ctx.clip();

  if (idx === 0) {
    const g = ctx.createLinearGradient(0, sy, 0, sy + sh);
    g.addColorStop(0, '#445896'); g.addColorStop(0.45, '#e89578');
    g.addColorStop(0.65, '#ffcf8f'); g.addColorStop(0.66, '#39619c');
    g.addColorStop(1, '#1d3560');
    ctx.fillStyle = g; ctx.fillRect(sx, sy, sw, sh);
    ctx.fillStyle = '#fff1cc';
    ctx.beginPath(); ctx.arc(sx + 110, sy + 128, 28, 0, Math.PI * 2); ctx.fill();
    ctx.fillStyle = '#2d4ba0';
    ctx.beginPath(); ctx.ellipse(sx + 110, sy + 165, 34, 20, 0, 0, Math.PI * 2); ctx.fill();
  } else if (idx === 1) {
    const g = ctx.createLinearGradient(0, sy, 0, sy + sh);
    g.addColorStop(0, '#0f1b38'); g.addColorStop(1, '#203868');
    ctx.fillStyle = g; ctx.fillRect(sx, sy, sw, sh);
    ctx.fillStyle = starLit ? '#ffd670' : '#94a3b8';
    ctx.beginPath();
    for (let k = 0; k < 10; k++) {
      const a = -Math.PI / 2 + (k * Math.PI) / 5;
      const rad = k % 2 === 0 ? 48 : 21;
      const px = sx + 110 + Math.cos(a) * rad;
      const py = sy + 106 + Math.sin(a) * rad;
      if (k === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py);
    }
    ctx.closePath(); ctx.fill();
  } else if (idx === 2) {
    ctx.fillStyle = '#18243a'; ctx.fillRect(sx, sy, sw, sh);
    const g = ctx.createRadialGradient(sx + 135, sy + 115, 8, sx + 135, sy + 115, 110);
    g.addColorStop(0, 'rgba(255,205,120,0.95)');
    g.addColorStop(0.5, 'rgba(240,145,75,0.42)');
    g.addColorStop(1, 'rgba(24,36,58,0)');
    ctx.fillStyle = g; ctx.fillRect(sx, sy, sw, sh);
    ctx.fillStyle = '#ffe5a3';
    ctx.beginPath(); ctx.arc(sx + 135, sy + 110, 22, 0, Math.PI * 2); ctx.fill();
    ctx.fillStyle = '#5a82f5';
    ctx.beginPath(); ctx.arc(sx + 82, sy + 148, 28, 0, Math.PI * 2); ctx.fill();
  } else {
    const g = ctx.createLinearGradient(0, sy, 0, sy + sh);
    g.addColorStop(0, '#16284c'); g.addColorStop(0.65, '#355c8e'); g.addColorStop(1, '#1d3b5c');
    ctx.fillStyle = g; ctx.fillRect(sx, sy, sw, sh);
    ctx.fillStyle = '#fff5cc';
    ctx.beginPath(); ctx.arc(sx + 158, sy + 62, 18, 0, Math.PI * 2); ctx.fill();
    ctx.fillStyle = '#f2e8d8'; ctx.fillRect(sx + 86, sy + 92, 22, 74);
    ctx.fillStyle = '#c84b44'; ctx.fillRect(sx + 82, sy + 82, 30, 14);
    ctx.fillStyle = 'rgba(255,228,138,0.45)';
    ctx.beginPath();
    ctx.moveTo(sx + 105, sy + 95); ctx.lineTo(sx + 220, sy + 60); ctx.lineTo(sx + 220, sy + 125);
    ctx.closePath(); ctx.fill();
  }
  ctx.restore();

  const idStr = starLit && serialNo ? `NO. ${String(serialNo).padStart(5, '0')}` : 'NO. ?????';
  const safeHandle = truncateText(String(handle || 'stargazer').replace(/^@+/, ''), 12);
  const captions = [
    `@${safeHandle} · 初见`,
    `★ ${idStr}`,
    '02:14 · 深夜伴行',
    'WHALE ISLAND',
  ];
  ctx.fillStyle = '#473c33';
  ctx.font = '600 18px "Microsoft YaHei", sans-serif';
  ctx.textAlign = 'center';
  ctx.fillText(captions[idx % captions.length], 128, 276, 224);
  return makeTex(can, { srgb: true });
}

export function createCalendarTexture(daysTogether = 108, now = new Date()) {
  const can = makeCanvas(256, 320);
  const ctx = can.getContext('2d');
  const days = Math.max(1, Math.floor(Number(daysTogether) || 1));
  const months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
  const dateLabel = `${months[now.getMonth()]} ${String(now.getDate()).padStart(2, '0')} · 鲸屿历`;

  ctx.fillStyle = '#fcf8f0';
  ctx.fillRect(0, 0, 256, 320);
  // 24px top clearance below the brass binder rings so date text is completely unclipped
  ctx.fillStyle = '#b84c3e';
  ctx.fillRect(0, 0, 256, 80);
  ctx.fillStyle = '#fff6ea';
  ctx.font = '700 22px "Microsoft YaHei", sans-serif';
  ctx.textAlign = 'center';
  ctx.fillText(dateLabel, 128, 57, 232);

  ctx.fillStyle = '#2c221b';
  const numSize = days >= 1000 ? 82 : 104;
  ctx.font = `800 ${numSize}px "Segoe UI", system-ui, sans-serif`;
  ctx.fillText(String(days), 128, 200);

  ctx.fillStyle = '#8b735c';
  ctx.font = '700 21px "Segoe UI", sans-serif';
  ctx.fillText('DAYS TOGETHER', 128, 266);

  ctx.fillStyle = '#c45b4a';
  ctx.font = '600 18px "Microsoft YaHei", sans-serif';
  ctx.fillText('♥ 与大飞鱼同行', 128, 298);

  return makeTex(can, { srgb: true });
}

export function createLatteArtTexture() {
  const can = makeCanvas(256, 256);
  const ctx = can.getContext('2d');
  const g = ctx.createRadialGradient(128, 128, 16, 128, 128, 128);
  g.addColorStop(0, '#9c6239');
  g.addColorStop(0.78, '#7a4725');
  g.addColorStop(1, '#583016');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 256, 256);
  ctx.fillStyle = '#f6ead7';
  ctx.beginPath();
  ctx.moveTo(128, 178);
  ctx.bezierCurveTo(60, 134, 62, 74, 102, 74);
  ctx.bezierCurveTo(120, 74, 128, 92, 128, 98);
  ctx.bezierCurveTo(128, 92, 136, 74, 154, 74);
  ctx.bezierCurveTo(194, 74, 196, 134, 128, 178);
  ctx.fill();
  return makeTex(can, { srgb: true });
}

export function createNotebookTexture() {
  const can = makeCanvas(512, 320);
  const ctx = can.getContext('2d');
  ctx.fillStyle = '#f6efe2';
  ctx.fillRect(0, 0, 512, 320);
  const spine = ctx.createLinearGradient(234, 0, 278, 0);
  spine.addColorStop(0, 'rgba(60,40,20,0)');
  spine.addColorStop(0.5, 'rgba(60,40,20,0.22)');
  spine.addColorStop(1, 'rgba(60,40,20,0)');
  ctx.fillStyle = spine;
  ctx.fillRect(234, 0, 44, 320);
  ctx.fillStyle = 'rgba(130,115,98,0.32)';
  for (let x = 24; x < 492; x += 22) {
    for (let y = 26; y < 300; y += 22) {
      if (Math.abs(x - 256) < 20) continue;
      ctx.beginPath(); ctx.arc(x, y, 1.8, 0, Math.PI * 2); ctx.fill();
    }
  }
  ctx.strokeStyle = '#5c4b3b';
  ctx.lineWidth = 3;
  ctx.beginPath();
  ctx.moveTo(46, 92); ctx.lineTo(196, 92);
  ctx.moveTo(46, 132); ctx.lineTo(170, 132);
  ctx.moveTo(46, 172); ctx.lineTo(206, 172);
  ctx.stroke();
  return makeTex(can, { srgb: true });
}

export function createVinylLabelTexture({ serialNo = 42, starLit = true, accentKey = 'terracotta_oat' } = {}) {
  const accent = ACCENT_PALETTE_PRESETS[accentKey] || ACCENT_PALETTE_PRESETS.terracotta_oat;
  const can = makeCanvas(512, 512);
  const ctx = can.getContext('2d');
  ctx.fillStyle = '#121318';
  ctx.fillRect(0, 0, 512, 512);
  for (let r = 95; r < 246; r += 3) {
    ctx.strokeStyle = r % 9 === 0 ? 'rgba(255,255,255,0.09)' : 'rgba(255,255,255,0.03)';
    ctx.lineWidth = 1;
    ctx.beginPath(); ctx.arc(256, 256, r, 0, Math.PI * 2); ctx.stroke();
  }
  ctx.fillStyle = accent.ceramicAccent;
  ctx.beginPath(); ctx.arc(256, 256, 86, 0, Math.PI * 2); ctx.fill();
  ctx.fillStyle = '#f8e6c4';
  ctx.beginPath(); ctx.arc(256, 256, 62, 0, Math.PI * 2); ctx.fill();
  ctx.fillStyle = '#2d241e';
  ctx.font = '700 18px Consolas, sans-serif';
  ctx.textAlign = 'center';
  ctx.fillText('WHALE LO-FI', 256, 234);
  const tag = starLit && serialNo ? `#${String(serialNo).padStart(3, '0')}` : 'DEMO';
  ctx.fillText(`SIDE A · ${tag}`, 256, 290);
  ctx.fillStyle = '#111111';
  ctx.beginPath(); ctx.arc(256, 256, 11, 0, Math.PI * 2); ctx.fill();
  return makeTex(can, { srgb: true });
}

export function createContactShadowMaterial(opacity = 0.38) {
  const can = makeCanvas(256, 256);
  const ctx = can.getContext('2d');
  const g = ctx.createRadialGradient(128, 128, 10, 128, 128, 128);
  g.addColorStop(0, 'rgba(18, 12, 8, 1.0)');
  g.addColorStop(0.48, 'rgba(18, 12, 8, 0.56)');
  g.addColorStop(0.82, 'rgba(18, 12, 8, 0.14)');
  g.addColorStop(1, 'rgba(18, 12, 8, 0.0)');
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 256, 256);
  return new THREE.MeshBasicMaterial({
    map: makeTex(can, { srgb: true }),
    transparent: true,
    opacity,
    depthWrite: false,
    polygonOffset: true,
    polygonOffsetFactor: -1,
  });
}

export function createRainGlassMaterial() {
  return new THREE.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    side: THREE.DoubleSide,
    uniforms: {
      uTime: { value: 0 },
      uRainAmount: { value: 1 },
      uTint: { value: new THREE.Color('#9ec5ff') },
    },
    vertexShader: `
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }
    `,
    fragmentShader: `
      uniform float uTime;
      uniform float uRainAmount;
      uniform vec3 uTint;
      varying vec2 vUv;

      float hash21(vec2 p) {
        p = fract(p * vec2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
      }

      float rainLayer(vec2 uv, float t, float scale) {
        vec2 aspect = vec2(2.0, 1.0);
        vec2 st = uv * scale * aspect;
        st.y += t * 0.28;
        vec2 id = floor(st);
        vec2 gv = fract(st) - 0.5;
        float n = hash21(id);
        float dropT = t * (0.45 + n * 0.55) + n * 6.2831;
        float xOff = (n - 0.5) * 0.45 + sin(dropT * 1.4 + gv.y * 4.0) * 0.07;
        float yOff = -sin(dropT + sin(dropT) * 0.5) * 0.38;
        vec2 dropPos = (gv - vec2(xOff, yOff)) / aspect;
        float drop = smoothstep(0.055, 0.015, length(dropPos));
        vec2 trailPos = (gv - vec2(xOff, yOff + 0.14)) / vec2(aspect.x, 1.0);
        float trail = smoothstep(0.025, 0.004, abs(trailPos.x))
                    * smoothstep(0.32, 0.0, abs(gv.y - yOff - 0.14))
                    * step(yOff, gv.y);
        return clamp(drop + trail * 0.42, 0.0, 1.0);
      }

      void main() {
        float edge = smoothstep(0.45, 0.98, length((vUv - 0.5) * 1.9));
        float diagShine = smoothstep(0.18, 0.0, abs((vUv.x * 0.8 + vUv.y * 0.55) - 0.68)) * 0.14;
        float r1 = rainLayer(vUv, uTime, 7.0);
        float r2 = rainLayer(vUv + vec2(0.37, 0.19), uTime * 1.25, 11.5);
        float drops = clamp((r1 + r2 * 0.65) * uRainAmount, 0.0, 1.0);
        float mist = edge * 0.18 * uRainAmount;
        vec3 col = mix(uTint * 0.85, vec3(0.95, 0.98, 1.0), drops * 0.85 + diagShine);
        float alpha = clamp(0.07 + diagShine + mist + drops * 0.52, 0.0, 0.78);
        gl_FragColor = vec4(col, alpha);
      }
    `,
  });
}

export function createLightShaftMaterial() {
  return new THREE.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    blending: THREE.AdditiveBlending,
    side: THREE.DoubleSide,
    uniforms: {
      uColor: { value: new THREE.Color('#6f9cff') },
      uOpacity: { value: 0.14 },
      uTime: { value: 0 },
    },
    vertexShader: `
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }
    `,
    fragmentShader: `
      uniform vec3 uColor;
      uniform float uOpacity;
      uniform float uTime;
      varying vec2 vUv;
      void main() {
        float across = pow(max(0.0, sin(vUv.x * 3.14159)), 1.9);
        float along = smoothstep(0.0, 0.18, vUv.y) * smoothstep(1.0, 0.08, vUv.y);
        float shimmer = 0.88 + 0.12 * sin(vUv.x * 11.0 + uTime * 0.55);
        gl_FragColor = vec4(uColor, across * along * shimmer * uOpacity);
      }
    `,
  });
}

export function createSteamMaterial() {
  return new THREE.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    side: THREE.DoubleSide,
    uniforms: {
      uTime: { value: 0 },
      uPhase: { value: 0 },
    },
    vertexShader: `
      uniform float uTime;
      uniform float uPhase;
      varying vec2 vUv;
      void main() {
        vUv = uv;
        vec3 p = position;
        p.x += sin(uv.y * 5.2 - uTime * 1.9 + uPhase) * 0.032 * uv.y;
        p.z += cos(uv.y * 4.1 - uTime * 1.6 + uPhase) * 0.022 * uv.y;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(p, 1.0);
      }
    `,
    fragmentShader: `
      uniform float uTime;
      uniform float uPhase;
      varying vec2 vUv;
      void main() {
        float w = sin(vUv.x * 3.14159);
        float vertical = smoothstep(0.0, 0.18, vUv.y) * smoothstep(1.0, 0.25, vUv.y);
        float pulse = 0.62 + 0.38 * sin(vUv.y * 6.0 - uTime * 2.1 + uPhase);
        gl_FragColor = vec4(1.0, 0.96, 0.90, pow(w, 2.2) * vertical * pulse * 0.38);
      }
    `,
  });
}

/**
 * Animated metallic diagonal specular sweep overlay for the front collector plaque.
 */
export function createPlaqueSheenMaterial() {
  return new THREE.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    blending: THREE.AdditiveBlending,
    uniforms: {
      uTime: { value: 0 },
      uBoost: { value: 0 },
      uColor: { value: new THREE.Color('#ffe9b0') },
      uLit: { value: 1.0 },
    },
    vertexShader: `
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }
    `,
    fragmentShader: `
      uniform float uTime;
      uniform float uBoost;
      uniform vec3 uColor;
      uniform float uLit;
      varying vec2 vUv;
      void main() {
        float cycle = fract(uTime * 0.16);
        float bandCenter = -0.35 + cycle * 1.7;
        float diag = vUv.x * 0.85 + vUv.y * 0.22;
        float sweep = smoothstep(0.14, 0.0, abs(diag - bandCenter));
        float burstSweep = uBoost * smoothstep(0.32, 0.0, abs(diag - (1.0 - uBoost)));
        float a = (sweep * (0.14 * uLit + 0.04) + burstSweep * 0.65);
        gl_FragColor = vec4(uColor, clamp(a, 0.0, 0.85));
      }
    `,
  });
}

/**
 * Theme-aware animated window vista (6 distinct vistas across 3 moods!).
 */
export function createWindowVista(vistaType = 'lighthouse_sea') {
  const can = makeCanvas(512, 640);
  const ctx = can.getContext('2d');
  const tex = makeTex(can, { srgb: true });
  const rnd = mulberry32(9901 + vistaType.length * 41);

  const stars = Array.from({ length: 82 }, () => ({
    x: rnd() * 512,
    y: rnd() * 410,
    r: 0.9 + rnd() * 2.1,
    ph: rnd() * Math.PI * 2,
  }));
  const rainDrops = Array.from({ length: 60 }, () => ({
    x: rnd() * 512,
    y: rnd() * 640,
    len: 26 + rnd() * 44,
    spd: 230 + rnd() * 180,
  }));
  const bubbles = Array.from({ length: 28 }, () => ({
    x: 40 + rnd() * 432,
    y: rnd() * 640,
    r: 3 + rnd() * 8,
    spd: 24 + rnd() * 38,
    ph: rnd() * Math.PI * 2,
  }));
  const petals = Array.from({ length: 34 }, () => ({
    x: rnd() * 512,
    y: rnd() * 640,
    sz: 5 + rnd() * 6,
    spd: 28 + rnd() * 36,
    ph: rnd() * Math.PI * 2,
  }));

  function redraw(mood, t) {
    if (vistaType === 'deepsea_ocean') {
      // Underwater abyss vista with sun rays, silhouette whale & rising bubbles!
      const g = ctx.createLinearGradient(0, 0, 0, 640);
      if (mood === 'night') {
        g.addColorStop(0, '#0a2540'); g.addColorStop(0.55, '#071c33'); g.addColorStop(1, '#04101f');
      } else if (mood === 'sunset') {
        g.addColorStop(0, '#1e425e'); g.addColorStop(0.5, '#102d47'); g.addColorStop(1, '#081729');
      } else {
        g.addColorStop(0, '#2a85ab'); g.addColorStop(0.55, '#185c82'); g.addColorStop(1, '#0c3352');
      }
      ctx.fillStyle = g;
      ctx.fillRect(0, 0, 512, 640);

      // Caustic water shafts
      ctx.save();
      for (let i = 0; i < 4; i++) {
        const bx = 95 + i * 110 + Math.sin(t * 0.45 + i) * 18;
        const rg = ctx.createLinearGradient(bx, 0, bx - 60, 520);
        const alpha = mood === 'morning' ? 0.22 : 0.11;
        rg.addColorStop(0, `rgba(140,235,255,${alpha})`);
        rg.addColorStop(1, 'rgba(140,235,255,0)');
        ctx.fillStyle = rg;
        ctx.beginPath();
        ctx.moveTo(bx - 24, 0); ctx.lineTo(bx + 24, 0);
        ctx.lineTo(bx - 20, 540); ctx.lineTo(bx - 95, 540);
        ctx.closePath(); ctx.fill();
      }
      ctx.restore();

      // Distant swimming whale silhouette
      const wx = ((t * 16) % 680) - 90;
      const wy = 240 + Math.sin(t * 0.7) * 16;
      ctx.fillStyle = mood === 'morning' ? 'rgba(12,48,74,0.46)' : 'rgba(110,205,235,0.20)';
      ctx.beginPath();
      ctx.ellipse(wx, wy, 64, 24, -0.06, 0, Math.PI * 2);
      ctx.fill();
      ctx.beginPath();
      ctx.moveTo(wx - 56, wy); ctx.lineTo(wx - 92, wy - 20); ctx.lineTo(wx - 84, wy + 2);
      ctx.lineTo(wx - 92, wy + 22); ctx.closePath();
      ctx.fill();

      // Rising air bubbles & bioluminescent specks
      for (const b of bubbles) {
        const by = 660 - ((b.y + t * b.spd) % 680);
        const bx = b.x + Math.sin(t * 1.4 + b.ph) * 12;
        ctx.strokeStyle = 'rgba(195,242,255,0.48)';
        ctx.lineWidth = 1.6;
        ctx.beginPath(); ctx.arc(bx, by, b.r, 0, Math.PI * 2); ctx.stroke();
        ctx.fillStyle = 'rgba(235,252,255,0.55)';
        ctx.beginPath(); ctx.arc(bx - b.r * 0.3, by - b.r * 0.3, b.r * 0.25, 0, Math.PI * 2); ctx.fill();
      }
      tex.needsUpdate = true;
      return;
    }

    // Sky gradient
    const sky = ctx.createLinearGradient(0, 0, 0, 460);
    if (vistaType === 'nebula_stars') {
      if (mood === 'night') {
        sky.addColorStop(0, '#090924'); sky.addColorStop(0.5, '#191a4d'); sky.addColorStop(1, '#2b2466');
      } else if (mood === 'sunset') {
        sky.addColorStop(0, '#211547'); sky.addColorStop(0.5, '#7c3c73'); sky.addColorStop(1, '#e68c6a');
      } else {
        sky.addColorStop(0, '#3e6ec4'); sky.addColorStop(0.6, '#7ba4e8'); sky.addColorStop(1, '#d9e7ff');
      }
    } else if (vistaType === 'sakura_hills') {
      if (mood === 'night') {
        sky.addColorStop(0, '#131630'); sky.addColorStop(0.55, '#2b234a'); sky.addColorStop(1, '#4f355c');
      } else if (mood === 'sunset') {
        sky.addColorStop(0, '#3a244f'); sky.addColorStop(0.5, '#c76985'); sky.addColorStop(1, '#ffd4b8');
      } else {
        sky.addColorStop(0, '#72aee6'); sky.addColorStop(0.58, '#bddcf5'); sky.addColorStop(1, '#fcebf0');
      }
    } else if (mood === 'night') {
      sky.addColorStop(0, '#071128'); sky.addColorStop(0.55, '#12264d'); sky.addColorStop(1, '#223e6d');
    } else if (mood === 'sunset') {
      sky.addColorStop(0, '#2c2c5c'); sky.addColorStop(0.45, '#b65b5b');
      sky.addColorStop(0.78, '#f0a060'); sky.addColorStop(1, '#ffdb99');
    } else {
      sky.addColorStop(0, '#599be0'); sky.addColorStop(0.62, '#99cff7'); sky.addColorStop(1, '#e6f4ff');
    }
    ctx.fillStyle = sky;
    ctx.fillRect(0, 0, 512, 640);

    // Nebula glow for midnight_galaxy
    if (vistaType === 'nebula_stars' && mood !== 'morning') {
      const nb1 = ctx.createRadialGradient(210, 230, 12, 210, 230, 220);
      nb1.addColorStop(0, 'rgba(148,118,255,0.45)');
      nb1.addColorStop(0.55, 'rgba(72,148,255,0.18)');
      nb1.addColorStop(1, 'rgba(20,20,60,0)');
      ctx.fillStyle = nb1;
      ctx.fillRect(0, 0, 512, 500);
    }

    // Stars
    if (mood === 'night' || mood === 'sunset' || vistaType === 'nebula_stars') {
      const starMul = mood === 'night' ? 1 : (vistaType === 'nebula_stars' ? 0.55 : 0.35);
      for (const s of stars) {
        const a = (0.45 + 0.55 * Math.sin(t * 2.1 + s.ph)) * starMul;
        ctx.fillStyle = `rgba(244,248,255,${a.toFixed(3)})`;
        ctx.beginPath(); ctx.arc(s.x, s.y, s.r, 0, Math.PI * 2); ctx.fill();
      }
    }

    // Constellation lines in nebula vista
    if (vistaType === 'nebula_stars' && mood !== 'morning') {
      const pts = [[120, 175], [188, 145], [248, 185], [295, 160], [346, 210], [268, 250]];
      ctx.strokeStyle = 'rgba(255,228,155,0.42)';
      ctx.lineWidth = 2;
      ctx.beginPath();
      pts.forEach(([x, y], i) => (i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y)));
      ctx.stroke();
      for (const [x, y] of pts) {
        ctx.fillStyle = '#fff3c4';
        ctx.beginPath(); ctx.arc(x, y, 4.2, 0, Math.PI * 2); ctx.fill();
      }
    }

    // Celestial body (crescent moon / sunset sun / morning clouds)
    if (mood === 'night') {
      const mg = ctx.createRadialGradient(356, 205, 12, 356, 205, 115);
      mg.addColorStop(0, 'rgba(255,244,205,0.68)');
      mg.addColorStop(0.45, 'rgba(155,195,255,0.24)');
      mg.addColorStop(1, 'rgba(155,195,255,0)');
      ctx.fillStyle = mg;
      ctx.fillRect(231, 80, 250, 250);
      ctx.fillStyle = '#fff5d1';
      ctx.beginPath(); ctx.arc(356, 205, 34, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = vistaType === 'nebula_stars' ? '#161742' : '#0e2044';
      ctx.beginPath(); ctx.arc(370, 198, 30, 0, Math.PI * 2); ctx.fill();
    } else if (mood === 'sunset') {
      const sg = ctx.createRadialGradient(246, 360, 18, 246, 360, 185);
      sg.addColorStop(0, 'rgba(255,246,204,0.95)');
      sg.addColorStop(0.4, 'rgba(255,168,94,0.48)');
      sg.addColorStop(1, 'rgba(255,130,80,0)');
      ctx.fillStyle = sg;
      ctx.fillRect(0, 140, 512, 340);
      ctx.fillStyle = '#fff5cc';
      ctx.beginPath(); ctx.arc(246, 360, 46, 0, Math.PI * 2); ctx.fill();
    } else {
      ctx.fillStyle = 'rgba(255,255,255,0.82)';
      const cx = ((t * 8) % 692) - 90;
      for (const [x, y, r] of [[cx, 175, 42], [cx + 36, 168, 34], [cx - 34, 178, 28], [((cx + 250) % 692) - 90, 255, 34]]) {
        ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
      }
    }

    // Horizon terrain by vistaType
    const hy = 392;
    if (vistaType === 'rainy_pine_forest') {
      ctx.fillStyle = mood === 'night' ? '#0c1c17' : (mood === 'sunset' ? '#241e26' : '#254a3c');
      ctx.fillRect(0, hy, 512, 640 - hy);
      // Pine silhouettes
      for (let i = 0; i < 11; i++) {
        const px = 22 + i * 48;
        const h = 85 + (i % 3) * 34;
        ctx.fillStyle = i % 2 === 0
          ? (mood === 'night' ? '#0f241c' : (mood === 'sunset' ? '#2c2229' : '#2c5947'))
          : (mood === 'night' ? '#163328' : (mood === 'sunset' ? '#3a2c32' : '#356b56'));
        ctx.beginPath();
        ctx.moveTo(px, hy - h);
        ctx.lineTo(px - 34, hy + 20);
        ctx.lineTo(px + 34, hy + 20);
        ctx.closePath();
        ctx.fill();
      }
      // Forest fireflies at night
      if (mood !== 'morning') {
        for (let i = 0; i < 14; i++) {
          const fx = 40 + ((i * 73) % 440) + Math.sin(t * 1.1 + i) * 14;
          const fy = hy - 20 + (i % 4) * 38 + Math.cos(t * 1.4 + i) * 10;
          const fa = 0.45 + 0.55 * Math.sin(t * 2.5 + i * 1.7);
          ctx.fillStyle = `rgba(255,232,140,${fa.toFixed(2)})`;
          ctx.beginPath(); ctx.arc(fx, fy, 3.2, 0, Math.PI * 2); ctx.fill();
        }
      }
    } else if (vistaType === 'sakura_hills') {
      // Soft layered hills + sakura canopy + drifting petals
      ctx.fillStyle = mood === 'night' ? '#281d38' : (mood === 'sunset' ? '#633450' : '#7ea690');
      ctx.beginPath();
      ctx.moveTo(0, hy + 30); ctx.quadraticCurveTo(160, hy - 42, 340, hy + 18);
      ctx.quadraticCurveTo(440, hy + 40, 512, hy - 10);
      ctx.lineTo(512, 640); ctx.lineTo(0, 640); ctx.closePath(); ctx.fill();

      ctx.fillStyle = mood === 'night' ? '#3b2547' : (mood === 'sunset' ? '#8c4462' : '#9cc2ab');
      ctx.beginPath();
      ctx.moveTo(0, hy + 72); ctx.quadraticCurveTo(256, hy + 8, 512, hy + 68);
      ctx.lineTo(512, 640); ctx.lineTo(0, 640); ctx.closePath(); ctx.fill();

      // Drifting sakura petals
      for (const p of petals) {
        const py = (p.y + t * p.spd) % 660 - 10;
        const px = (p.x + Math.sin(t * 1.2 + p.ph) * 28 + 512) % 512;
        ctx.save();
        ctx.translate(px, py);
        ctx.rotate(t * 0.9 + p.ph);
        ctx.fillStyle = mood === 'night' ? 'rgba(255,196,216,0.68)' : 'rgba(255,176,204,0.85)';
        ctx.beginPath();
        ctx.ellipse(0, 0, p.sz, p.sz * 0.55, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.restore();
      }
    } else {
      // Ocean + sweeping lighthouse (lighthouse_sea, golden_coast, nebula_stars)
      const sea = ctx.createLinearGradient(0, hy, 0, 640);
      if (mood === 'night') {
        sea.addColorStop(0, '#132a4f'); sea.addColorStop(1, '#081429');
      } else if (mood === 'sunset') {
        sea.addColorStop(0, '#c86a56'); sea.addColorStop(1, '#362d54');
      } else {
        sea.addColorStop(0, '#4495d6'); sea.addColorStop(1, '#1f64a3');
      }
      ctx.fillStyle = sea;
      ctx.fillRect(0, hy, 512, 640 - hy);

      const rx = mood === 'night' ? 342 : 246;
      ctx.fillStyle = mood === 'night'
        ? 'rgba(220,235,255,0.34)'
        : (mood === 'sunset' ? 'rgba(255,222,145,0.52)' : 'rgba(255,255,255,0.34)');
      for (let i = 0; i < 14; i++) {
        const y = hy + 10 + i * 13;
        const w = 64 - i * 2.5 + Math.sin(t * 2.5 + i) * 14;
        ctx.fillRect(rx - w / 2, y, w, 3);
      }

      // Island + Lighthouse + sweeping beam
      ctx.fillStyle = mood === 'night' ? '#081124' : (mood === 'sunset' ? '#2c223c' : '#2d516e');
      ctx.beginPath();
      ctx.moveTo(45, hy + 4); ctx.quadraticCurveTo(132, hy - 34, 212, hy + 4);
      ctx.closePath(); ctx.fill();

      const lx = 148, ly = hy - 56;
      ctx.fillStyle = mood === 'night' ? '#1c2b46' : '#f2e8d8';
      ctx.fillRect(lx - 6, ly, 12, 34);
      ctx.fillStyle = '#c4493f';
      ctx.fillRect(lx - 8, ly - 6, 16, 7);

      const sweep = Math.sin(t * 0.75);
      const beamAlpha = mood === 'morning' ? 0.14 : 0.28 + 0.25 * Math.max(0, Math.cos(t * 0.75));
      const bg = ctx.createLinearGradient(lx, ly, lx + sweep * 260, ly - 24);
      bg.addColorStop(0, `rgba(255,234,162,${(beamAlpha * 1.4).toFixed(3)})`);
      bg.addColorStop(1, 'rgba(255,234,162,0)');
      ctx.fillStyle = bg;
      ctx.beginPath();
      ctx.moveTo(lx, ly);
      ctx.lineTo(lx + sweep * 260, ly - 52);
      ctx.lineTo(lx + sweep * 260, ly + 18);
      ctx.closePath();
      ctx.fill();
      ctx.fillStyle = '#fff5bd';
      ctx.beginPath(); ctx.arc(lx, ly - 1, 4.5, 0, Math.PI * 2); ctx.fill();
    }

    // Night rain streaks (for lighthouse_sea, rainy_pine_forest, golden_coast)
    if (mood === 'night' && vistaType !== 'nebula_stars' && vistaType !== 'sakura_hills') {
      ctx.strokeStyle = 'rgba(180,215,255,0.22)';
      ctx.lineWidth = 1.6;
      for (const r of rainDrops) {
        const ry = ((r.y + t * r.spd) % 700) - 30;
        const rx = ((r.x - t * r.spd * 0.18) % 512 + 512) % 512;
        ctx.beginPath();
        ctx.moveTo(rx, ry);
        ctx.lineTo(rx - r.len * 0.18, ry + r.len);
        ctx.stroke();
      }
    }

    tex.needsUpdate = true;
  }

  redraw('night', 0);
  return { texture: tex, redraw };
}
