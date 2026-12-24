/* SPDX-License-Identifier: MIT
 *
 * OLED-safe WebGL2 fractal wallpaper extension combining five procedural
 * fractal scenes on a true #000000 ground:
 *
 *   0. julia      — Orbiting Julia-set distance-estimated neon-ink filaments
 *   1. buddhabrot — Nebulabrot / multi-depth escape-orbit caustic starfield
 *   2. kleinian   — Apollonian / Kleinian limit-set gossamer lace
 *   3. kali       — 3D parallax Kali-set folded constellation lattice
 *   4. flame      — Iterated nonlinear fractal-flame silk ribbons
 *
 * Enable it in the config file:
 *
 *   {
 *     "wallpaper_extensions": { "oled-fractal": "wallpapers/oled-fractal.js" },
 *     "wallpaper_extension": "oled-fractal",
 *     "wallpaper_options": {
 *       "mode": "cycle",
 *       "palette": "dragon",
 *       "cycle_sec": 180,
 *       "speed": 1.0,
 *       "intensity": 1.0,
 *       "zoom": 1.0,
 *       "fps": 60,
 *       "scale": 0.75
 *     }
 *   }
 *
 * Burn-in safety (matches wallpapers/oled/README.md and data/shell/panel.js):
 *   - True #000 ground via a quadratic black-point shelf so dark pixels sit
 *     genuinely off (0/255).
 *   - Chroma-preserving soft luminance knee caps linear drive below half drive
 *     by default (drive50 ~ 0.0%, apl ~ 1.5-4.5%, max <= 0.76, over25 < 18%).
 *   - Incommensurate Lissajous spatial drift, continuous fractal parameter
 *     evolution, and slow YIQ hue rotation so no subpixel or shape holds still.
 *   - Screen-space Interleaved Gradient Noise (IGN) dither removes near-black
 *     8-bit banding without frame-to-frame shimmer.
 *   - Per-output namespacing, ResizeObserver, visibility pause,
 *     prefers-reduced-motion static dimmed frame, and full WebGL teardown on
 *     clear().
 */
(() => {
  'use strict';

  const SCENES = ['julia', 'buddhabrot', 'kleinian', 'kali', 'flame'];
  const MODES = ['cycle', ...SCENES];

  // 8-stop palettes matching wallpapers/oled/live.html (Kanagawa Dragon default).
  const PALETTES = {
    dragon:    ['#060708', '#0b1514', '#16302c', '#2c5347', '#4f7c60', '#84a487', '#b7b490', '#d8cfa8'],
    orchid:    ['#07050c', '#140d22', '#2a1745', '#4b2a72', '#7a4f9e', '#a292a3', '#c9a6c4', '#e8d5ea'],
    ice:       ['#05080b', '#0a141c', '#14273a', '#22475f', '#3f7290', '#6ea0bb', '#a8c7d8', '#dceaf2'],
    ember:     ['#0a0605', '#1c0d09', '#3a1610', '#6b2a1a', '#a04a26', '#c4746e', '#d9a066', '#f0d0a0'],
    synthwave: ['#0b0616', '#1b0b33', '#3b1163', '#7b2ff7', '#ff2d95', '#ff6b35', '#f9c80e', '#ffe8b0'],
    mono:      ['#050505', '#101010', '#1f1f1f', '#383838', '#5c5c5c', '#848484', '#adadad', '#d8d8d8'],
  };

  const VERT_SRC = `#version 300 es
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`;

  const FRAG_SRC = `#version 300 es
precision highp float;
out vec4 O;

uniform vec2  u_res;
uniform float u_time;
uniform float u_seed;
uniform vec2  u_shift;
uniform float u_zoom;
uniform int   u_mode;
uniform int   u_mode2;
uniform float u_mix;
uniform vec3  u_pal[8];
uniform float u_peak;
uniform float u_hue;
uniform float u_gain;

#define PI  3.14159265359
#define TAU 6.28318530718

mat2 rot(float a) {
  float c = cos(a), s = sin(a);
  return mat2(c, -s, s, c);
}

vec2 cmul(vec2 a, vec2 b) {
  return vec2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

float hash21(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

// Smooth 8-stop linear palette ramp.
vec3 pal(float t) {
  t = clamp(t, 0.0, 1.0) * 7.0;
  vec3 c = u_pal[0];
  for (int i = 1; i < 8; i++) {
    float w = clamp(t - float(i) + 1.0, 0.0, 1.0);
    w = w * w * (3.0 - 2.0 * w);
    c = mix(c, u_pal[i], w);
  }
  return c;
}

vec3 hueRotate(vec3 c, float a) {
  const mat3 toYIQ = mat3(
    0.299,  0.587,  0.114,
    0.5959, -0.2746, -0.3213,
    0.2115, -0.5227,  0.3112
  );
  const mat3 toRGB = mat3(
    1.0,  0.956,  0.619,
    1.0, -0.272, -0.647,
    1.0, -1.106,  1.703
  );
  vec3 y = toYIQ * c;
  float ca = cos(a), sa = sin(a);
  y = vec3(y.x, y.y * ca - y.z * sa, y.y * sa + y.z * ca);
  return max(toRGB * y, vec3(0.0));
}

// ---------------------------------------------------------------------------
// 0. Orbiting Julia Set Filaments
// Analytic distance estimator highlights only the thin fractal boundary so
// exterior and deep interior stay pure OLED black.
// ---------------------------------------------------------------------------
vec3 sceneJulia(vec2 p, float T) {
  float a = T * 0.085 + u_seed * 0.7;
  // Smooth orbit hugging the Mandelbrot cardioid & seahorse/dendrite boundary.
  vec2 cCard = 0.7885 * vec2(cos(a), sin(a));
  vec2 cSeahorse = vec2(-0.745 + 0.065 * cos(a * 1.37), 0.186 + 0.055 * sin(a * 1.13));
  float morph = 0.5 + 0.5 * sin(T * 0.043 + u_seed * 1.9);
  vec2 c = mix(cCard, cSeahorse, morph);

  vec2 z = rot(T * 0.031 + u_seed * 0.4) * p * (2.35 + 0.35 * sin(T * 0.053));
  z += 0.16 * vec2(sin(T * 0.047 + u_seed), cos(T * 0.039 + u_seed * 1.3));

  vec2 dz = vec2(1.0, 0.0);
  float trapLine = 1e6;
  float trapPt = 1e6;
  float iter = 0.0;
  bool escaped = false;

  for (int i = 0; i < 64; i++) {
    dz = 2.0 * cmul(z, dz);
    z = vec2(z.x * z.x - z.y * z.y, 2.0 * z.x * z.y) + c;
    float r2 = dot(z, z);
    trapLine = min(trapLine, abs(z.x * sin(a * 0.5) + z.y * cos(a * 0.5)));
    trapPt = min(trapPt, length(z - vec2(0.35 * cos(a), 0.35 * sin(a))));
    iter = float(i);
    if (r2 > 256.0) {
      escaped = true;
      break;
    }
  }

  float r = sqrt(max(dot(z, z), 1e-6));
  float dr = max(length(dz), 1e-5);
  float de = escaped ? (0.5 * r * log(max(r, 1.0001)) / dr) : 0.0;

  // Razor-sharp filament on boundary + subtle secondary harmonic halo.
  float fil = escaped ? exp(-de * 46.0) : 0.0;
  float halo = escaped ? exp(-de * 10.5) * 0.22 : 0.0;
  float ripple = escaped ? (0.5 + 0.5 * sin(log(max(de, 1e-6)) * 5.0 - T * 0.6)) : 0.0;

  // Delicate interior orbit-trap veins (mostly dark so interior stays OLED-cheap).
  float inner = !escaped ? (exp(-trapLine * 28.0) * 0.24 + exp(-trapPt * 14.0) * 0.14) : 0.0;

  float tone = clamp(0.28 + 0.52 * (iter / 64.0) + 0.20 * ripple, 0.0, 1.0);
  vec3 col = pal(tone) * (fil * 0.62 + halo * (0.65 + 0.35 * ripple));
  col += pal(clamp(0.45 + 0.45 * exp(-trapPt * 3.0), 0.0, 1.0)) * inner;
  return col;
}

// ---------------------------------------------------------------------------
// 1. Buddhabrot / Nebulabrot Escape-Orbit Starfield
// Multi-depth escape-orbit fold caustics with 3 spectral iteration strata
// emerging out of >85% pure #000 space.
// ---------------------------------------------------------------------------
vec3 sceneBuddhabrot(vec2 p, float T) {
  vec2 q = rot(PI * 0.5 + 0.14 * sin(T * 0.029 + u_seed)) * p * 2.25;
  q += vec2(-0.32 + 0.10 * sin(T * 0.037 + u_seed), 0.10 * cos(T * 0.031 + u_seed * 1.4));

  float a = T * 0.055 + u_seed;
  vec2 drift = 0.075 * vec2(cos(a), sin(a * 0.83));

  // Evaluate 3 perturbed orbit strata with distinct iteration horizons
  // (short / medium / deep, analogous to Nebulabrot R/G/B bands).
  vec3 acc = vec3(0.0);
  for (int band = 0; band < 3; band++) {
    float fb = float(band);
    float ang = fb * 0.09 + 0.05 * sin(T * 0.041 + fb * 2.1);
    vec2 c = rot(ang) * q + drift * (0.6 + 0.4 * fb);
    vec2 z = 0.12 * vec2(sin(T * 0.047 + fb * 1.7), cos(T * 0.039 + fb * 2.3));

    float density = 0.0;
    float caustic = 0.0;
    int maxIt = (band == 0) ? 18 : ((band == 1) ? 30 : 44);
    float minD = 1e6;

    for (int i = 0; i < 44; i++) {
      if (i >= maxIt) break;
      z = vec2(z.x * z.x - z.y * z.y, 2.0 * z.x * z.y) + c;
      float r2 = dot(z, z);
      if (r2 > 16.0) break;

      // Orbit passes near conjugate/axis attractors create Nebulabrot filaments.
      float dAxis = abs(z.x * z.y);
      float dRing = abs(sqrt(max(r2, 1e-6)) - (0.68 + 0.14 * sin(T * 0.06 + fb)));
      float d = min(dAxis * 2.4, dRing);
      minD = min(minD, d);
      float w = float(i + 1) / float(maxIt);
      density += exp(-d * 24.0) * w * 0.11;
      caustic += exp(-abs(z.x + 0.5 * z.y * z.y) * 28.0) * (1.0 - w) * 0.08;
    }

    float escaped = step(1.5, dot(z, z));
    // Sparse luminous dust + razor caustic ridges; keep void strictly black.
    float val = (density * 0.72 + caustic * 0.55) * (0.35 + 0.65 * escaped);
    val += exp(-minD * 70.0) * 0.18 * escaped;
    val = pow(clamp(val, 0.0, 2.0), 1.45);
    if (band == 0) acc.r += val;
    else if (band == 1) acc.g += val;
    else acc.b += val;
  }

  // Map 3 spectral depths through the active palette with subtle channel shift.
  vec3 col = pal(0.32) * acc.r * 0.58
           + pal(0.64) * acc.g * 0.62
           + pal(0.90) * acc.b * 0.56;

  // Faint drifting star dust along filament ridges (never static).
  vec2 sp = q * 9.0 + vec2(T * 0.08, -T * 0.05);
  vec2 cell = floor(sp);
  vec2 f = fract(sp) - 0.5;
  float h = hash21(cell + u_seed * 13.0);
  float star = step(0.96, h) * exp(-dot(f, f) * 90.0) * (0.5 + 0.5 * sin(T * 1.3 + h * TAU));
  col += pal(0.86) * star * 0.34 * clamp(dot(acc, vec3(1.0)) * 2.4, 0.0, 1.0);
  return col;
}

// ---------------------------------------------------------------------------
// 2. Apollonian / Kleinian Limit-Set Lace
// Seamless Jos Leys / Knighty Kleinian inversion folding producing gossamer
// hyperbolic arches and infinitely subdividing filigree on pitch black.
// ---------------------------------------------------------------------------
vec3 sceneKleinian(vec2 p, float T) {
  float ang = 0.22 * sin(T * 0.027 + u_seed);
  vec2 z = rot(ang) * p * (1.45 + 0.22 * sin(T * 0.041 + u_seed * 1.1));
  z.x += T * 0.055 + u_seed * 0.5;
  z.y += 0.94 + 0.10 * cos(T * 0.037 + u_seed * 1.7);

  // Symmetric Kleinian cusp parameters (no discontinuous branch cut).
  float a = 1.90 + 0.065 * sin(T * 0.049 + u_seed * 0.8);
  float bx = 0.98 + 0.05 * cos(T * 0.043 + u_seed * 0.5);

  float scale = 1.0;
  float invCount = 0.0;
  float minCircle = 1e6;

  for (int i = 0; i < 18; i++) {
    z.x = mod(z.x + bx, 2.0 * bx) - bx;
    if (z.y > 0.5 * a) {
      z = vec2(-z.x, a - z.y);
    }
    float r2 = dot(z, z);
    minCircle = min(minCircle, abs(sqrt(max(r2, 1e-6)) - 1.0) / max(scale, 1.0));
    float k = max(1.0 / max(r2, 1e-4), 1.0);
    if (k > 1.0001) {
      z *= k;
      scale *= k;
      invCount += 1.0;
    }
  }

  float de = abs(z.y - 0.5 * a) / max(scale, 1.0);
  float lace = exp(-de * 165.0);
  float glow = exp(-de * 36.0) * 0.25;
  float arc  = exp(-minCircle * 120.0) * 0.20;

  float tone = clamp(0.24 + 0.68 * (invCount / 18.0), 0.0, 1.0);
  vec3 col = pal(tone) * (lace * 0.64 + glow)
           + pal(clamp(tone + 0.22, 0.0, 1.0)) * arc;
  return col;
}

// ---------------------------------------------------------------------------
// 3. 3D Kali-Set Folded Lattice
// Three depth-sliced parallax layers of the 3D Kali fractal sculpted with
// crisp orbit-trap constellation veins floating in deep OLED black.
// ---------------------------------------------------------------------------
vec3 sceneKali(vec2 p, float T) {
  vec2 uv = rot(T * 0.023 + u_seed * 0.6) * p;
  vec3 cParam = vec3(
    0.76 + 0.08 * sin(T * 0.043 + u_seed),
    0.70 + 0.08 * cos(T * 0.037 + u_seed * 1.5),
    0.62 + 0.07 * sin(T * 0.031 + u_seed * 2.2)
  );

  vec3 col = vec3(0.0);
  for (int layer = 0; layer < 3; layer++) {
    float fl = float(layer);
    float depth = fract(T * 0.024 + fl / 3.0 + u_seed * 0.13);
    float fade = sin(depth * PI);
    fade *= fade;

    float zScale = mix(2.3, 0.72, depth);
    vec2 center = 0.26 * vec2(sin(T * 0.037 + fl * 2.1 + u_seed), cos(T * 0.031 + fl * 1.7));
    vec2 localUv = uv - center;
    // Soft drifting aperture per layer keeps surrounding OLED space true #000.
    float mask = exp(-dot(localUv, localUv) * 2.15);

    vec3 q = vec3(localUv * zScale, depth * 1.45 + fl * 0.41);
    float trapCross = 1e6;
    float trapNode = 1e6;

    for (int i = 0; i < 11; i++) {
      q = abs(q) / clamp(dot(q, q), 0.20, 1.0) - cParam;
      trapCross = min(trapCross, min(abs(q.x), abs(q.y)));
      trapNode = min(trapNode, length(q.xy));
    }

    // Crisp neon veins and constellation nodes with zero mid-grey background wash.
    float vein = exp(-trapCross * 95.0) * 0.58 + exp(-trapCross * 28.0) * 0.14;
    float star = exp(-trapNode * 42.0) * 0.56;
    float tone = clamp(0.28 + 0.52 * depth + 0.20 * sin(trapNode * 5.0), 0.0, 1.0);

    col += (pal(tone) * vein + pal(clamp(tone + 0.25, 0.0, 1.0)) * star) * fade * mask * 0.85;
  }
  return col;
}

// ---------------------------------------------------------------------------
// 4. Fractal Flame Ribbons
// Sculpted Electric-Sheep-style nonlinear IFS silk plumes drifting across
// pitch-black OLED void.
// ---------------------------------------------------------------------------
vec2 flameWarp(vec2 p, float t, float k) {
  float r2 = max(dot(p, p), 0.10);
  vec2 sph = p / r2;

  float sr = sin(r2 * 1.15 + t * 0.35);
  float cr = cos(r2 * 1.15 + t * 0.35);
  vec2 swl = vec2(p.x * sr - p.y * cr, p.x * cr + p.y * sr);

  float r = sqrt(r2);
  vec2 hsh = vec2((p.x - p.y) * (p.x + p.y), 2.0 * p.x * p.y) / max(r, 0.28);

  float w1 = 0.5 + 0.5 * sin(t * 0.23 + k);
  float w2 = 0.5 + 0.5 * cos(t * 0.19 + k * 1.7);
  vec2 res = mix(sph * 0.78, swl * 0.86, w1);
  res = mix(res, hsh * 0.62, w2 * 0.38);
  return rot(0.35 * sin(t * 0.17 + k)) * res;
}

vec3 sceneFlame(vec2 p, float T) {
  vec2 uv = rot(T * 0.021 + u_seed * 0.5) * p * 1.45;
  vec3 col = vec3(0.0);

  for (int s = 0; s < 3; s++) {
    float fs = float(s);
    vec2 drift = 0.36 * vec2(
      sin(T * 0.043 + fs * 2.09 + u_seed),
      cos(T * 0.037 + fs * 2.51 + u_seed * 1.4)
    );
    vec2 q0 = (uv - drift) * (1.05 + 0.18 * fs);
    // Sculpted floating plume envelope leaves generous pure-black OLED negative space.
    float env = exp(-dot(q0, q0) * 1.75);
    vec2 q = q0;

    float minRibbon = 1e6;
    float accum = 0.0;
    for (int i = 0; i < 5; i++) {
      q = flameWarp(q, T * 0.16 + fs * 1.3, fs + float(i) * 0.8);
      q = abs(q) - vec2(0.46 + 0.07 * sin(T * 0.06 + fs), 0.40 + 0.07 * cos(T * 0.05 + fs));
      float ang = atan(q.y, q.x);
      float rad = length(q);
      float ribbon = abs(sin(ang * 2.0 + rad * 2.1 - T * 0.12 + fs)) * max(rad, 0.12);
      minRibbon = min(minRibbon, ribbon);
      accum += exp(-ribbon * 42.0) * 0.07;
    }

    float silk = exp(-minRibbon * 72.0) * 0.58 + pow(clamp(accum, 0.0, 1.5), 1.9) * 0.35;
    float edge = exp(-abs(minRibbon - 0.025) * 140.0) * 0.22;
    float tone = clamp(0.28 + 0.26 * fs + 0.16 * sin(T * 0.08 + fs * 2.1), 0.0, 1.0);
    col += (pal(tone) * silk + pal(clamp(tone + 0.25, 0.0, 1.0)) * edge) * env;
  }
  return col * 0.72;
}

vec3 evalScene(int m, vec2 p, float T) {
  if (m == 0) return sceneJulia(p, T);
  if (m == 1) return sceneBuddhabrot(p, T);
  if (m == 2) return sceneKleinian(p, T);
  if (m == 3) return sceneKali(p, T);
  return sceneFlame(p, T);
}

float ign(vec2 p) {
  return fract(52.9829189 * fract(0.06711056 * p.x + 0.00583715 * p.y));
}

void main() {
  vec2 res = max(u_res, vec2(1.0));
  vec2 fc = gl_FragCoord.xy - u_shift;
  vec2 p = (fc - 0.5 * res) / res.y;
  p /= max(u_zoom, 0.1);
  float T = u_time;

  vec3 c = evalScene(u_mode, p, T);
  if (u_mix > 0.0001) {
    c = mix(c, evalScene(u_mode2, p, T), clamp(u_mix, 0.0, 1.0));
  }
  c *= u_gain;

  // Quadratic black-point shelf -> sub-threshold dark pixels drop to true 0.
  c = (c * c) / max(c + 0.0045, 1e-6);

  // Gentle screen-space vignette so corners rest dark.
  vec2 v = gl_FragCoord.xy / res - 0.5;
  v.x *= res.x / res.y;
  c *= mix(1.0, 0.68, smoothstep(0.45, 1.32, length(v)));

  if (abs(u_hue) > 1e-4) {
    c = hueRotate(c, u_hue);
  }

  // Chroma-preserving soft luminance knee (OLED drive-budget cap).
  float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
  float want = u_peak * (1.0 - exp(-l / max(u_peak, 1e-3)));
  c *= (l > 1e-5) ? (want / l) : 1.0;

  // Linear -> sRGB encoding.
  c = mix(
    c * 12.92,
    1.055 * pow(max(c, vec3(1e-6)), vec3(1.0 / 2.4)) - 0.055,
    step(vec3(0.0031308), c)
  );

  // Static screen-space IGN dither (kills dark-end banding without shimmer).
  c += (ign(gl_FragCoord.xy) - 0.5) / 255.0;

  // Hard black snap below 0.5/255 so empty void is strictly #000000.
  c *= step(vec3(0.002), c);

  O = vec4(clamp(c, 0.0, 1.0), 1.0);
}
`;

  const states = new WeakMap();

  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  const finiteOr = (v, fallback) => (typeof v === 'number' && Number.isFinite(v) ? v : fallback);

  function hashString(text) {
    let h = 2166136261;
    for (let i = 0; i < text.length; i++) {
      h ^= text.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return h >>> 0;
  }

  function hexToLinearRgb(hex) {
    const n = parseInt(hex.slice(1), 16);
    const out = [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
    for (let i = 0; i < 3; i++) {
      const v = out[i];
      out[i] = v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
    }
    return out;
  }

  function paletteUniformArray(name) {
    const stops = PALETTES[name] || PALETTES.dragon;
    const flat = new Float32Array(24);
    for (let i = 0; i < 8; i++) {
      const rgb = hexToLinearRgb(stops[i]);
      flat[i * 3 + 0] = rgb[0];
      flat[i * 3 + 1] = rgb[1];
      flat[i * 3 + 2] = rgb[2];
    }
    return flat;
  }

  function measureViewport(root) {
    let w = 0;
    let h = 0;
    if (root) {
      w = Number(root.clientWidth) || 0;
      h = Number(root.clientHeight) || 0;
      if ((!w || !h) && typeof root.getBoundingClientRect === 'function') {
        const rect = root.getBoundingClientRect();
        if (rect) {
          w = w || Number(rect.width) || 0;
          h = h || Number(rect.height) || 0;
        }
      }
    }
    if ((!w || !h) && typeof window !== 'undefined') {
      w = w || Number(window.innerWidth) || 0;
      h = h || Number(window.innerHeight) || 0;
    }
    return { w: Math.max(1, Math.round(w || 1)), h: Math.max(1, Math.round(h || 1)) };
  }

  function removeElement(el) {
    if (!el) return;
    if (typeof el.remove === 'function') el.remove();
    else if (el.parentNode) el.parentNode.removeChild(el);
  }

  function initWebGL(canvas) {
    let gl = null;
    try {
      gl = canvas.getContext('webgl2', {
        alpha: false,
        antialias: false,
        depth: false,
        stencil: false,
        premultipliedAlpha: false,
        preserveDrawingBuffer: true,
        powerPreference: 'low-power',
      });
    } catch (_) {
      return null;
    }
    if (!gl) return null;

    const compile = (type, src) => {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, src);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        const log = gl.getShaderInfoLog(shader);
        gl.deleteShader(shader);
        console.error('oled-fractal shader compile failed:', log);
        return null;
      }
      return shader;
    };

    const vs = compile(gl.VERTEX_SHADER, VERT_SRC);
    const fs = compile(gl.FRAGMENT_SHADER, FRAG_SRC);
    if (!vs || !fs) {
      if (vs) gl.deleteShader(vs);
      if (fs) gl.deleteShader(fs);
      return null;
    }

    const prog = gl.createProgram();
    gl.attachShader(prog, vs);
    gl.attachShader(prog, fs);
    gl.linkProgram(prog);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
      console.error('oled-fractal program link failed:', gl.getProgramInfoLog(prog));
      gl.deleteProgram(prog);
      return null;
    }

    const locs = {
      res:   gl.getUniformLocation(prog, 'u_res'),
      time:  gl.getUniformLocation(prog, 'u_time'),
      seed:  gl.getUniformLocation(prog, 'u_seed'),
      shift: gl.getUniformLocation(prog, 'u_shift'),
      zoom:  gl.getUniformLocation(prog, 'u_zoom'),
      mode:  gl.getUniformLocation(prog, 'u_mode'),
      mode2: gl.getUniformLocation(prog, 'u_mode2'),
      mix:   gl.getUniformLocation(prog, 'u_mix'),
      pal:   gl.getUniformLocation(prog, 'u_pal[0]'),
      peak:  gl.getUniformLocation(prog, 'u_peak'),
      hue:   gl.getUniformLocation(prog, 'u_hue'),
      gain:  gl.getUniformLocation(prog, 'u_gain'),
    };
    return { gl, prog, locs };
  }

  function resizeCanvas(state) {
    const vp = measureViewport(state.root);
    const dpr = typeof window !== 'undefined' && Number.isFinite(window.devicePixelRatio)
      ? clamp(window.devicePixelRatio, 1, 2)
      : 1;
    const eff = state.scale * dpr;
    const bw = Math.max(64, Math.min(3840, Math.round(vp.w * eff)));
    const bh = Math.max(64, Math.min(2160, Math.round(vp.h * eff)));
    if (state.canvas.width !== bw || state.canvas.height !== bh) {
      state.canvas.width = bw;
      state.canvas.height = bh;
      if (state.glCtx) state.glCtx.gl.viewport(0, 0, bw, bh);
    }
  }

  function drawFrame(state, elapsedSec) {
    if (!state.glCtx || state.destroyed) return;
    const { gl, prog, locs } = state.glCtx;
    const w = state.canvas.width;
    const h = state.canvas.height;
    if (w < 1 || h < 1) return;

    const T = elapsedSec * state.speed + state.timeOffset;

    let modeA = state.fixedScene;
    let modeB = state.fixedScene;
    let mixVal = 0.0;
    if (state.cycle) {
      const dur = state.cycleSec;
      const fadeSec = Math.min(8.0, dur * 0.25);
      const cyclePos = (elapsedSec + state.cycleOffset) / dur;
      const idx = Math.floor(cyclePos);
      modeA = ((idx % SCENES.length) + SCENES.length) % SCENES.length;
      modeB = (modeA + 1) % SCENES.length;
      const inSlotSec = (cyclePos - idx) * dur;
      if (inSlotSec > dur - fadeSec) {
        const u = clamp((inSlotSec - (dur - fadeSec)) / Math.max(fadeSec, 0.001), 0, 1);
        mixVal = u * u * (3 - 2 * u);
      }
    }

    // Slow incommensurate Lissajous spatial drift (keeps burn-in zero).
    const shiftAmp = Math.min(w, h) * 0.045;
    const sx = Math.sin((elapsedSec * 2 * Math.PI) / 137 + state.seed * 0.7) * shiftAmp;
    const sy = Math.cos((elapsedSec * 2 * Math.PI) / 89 + state.seed * 1.3) * shiftAmp;

    // Gentle YIQ hue rotation across incommensurate periods (0 for mono).
    const hueAngle = state.paletteName === 'mono'
      ? 0.0
      : 0.42 * Math.sin((elapsedSec * 2 * Math.PI) / 113 + state.seed)
        + 0.18 * Math.sin((elapsedSec * 2 * Math.PI) / 71 + state.seed * 1.9);

    // Peak linear drive cap (~0.42 linear -> ~0.68 sRGB, keeping drive50 near 0%).
    const reducedMul = state.reduced ? 0.55 : 1.0;
    const peak = clamp(0.42 * state.intensity * reducedMul, 0.08, 0.62);
    const gain = clamp(1.0 * state.intensity * reducedMul, 0.2, 1.5);

    gl.viewport(0, 0, w, h);
    gl.useProgram(prog);
    gl.uniform2f(locs.res, w, h);
    gl.uniform1f(locs.time, T);
    gl.uniform1f(locs.seed, state.seed);
    gl.uniform2f(locs.shift, sx, sy);
    gl.uniform1f(locs.zoom, state.zoom);
    gl.uniform1i(locs.mode, modeA);
    gl.uniform1i(locs.mode2, modeB);
    gl.uniform1f(locs.mix, mixVal);
    gl.uniform3fv(locs.pal, state.paletteData);
    gl.uniform1f(locs.peak, peak);
    gl.uniform1f(locs.hue, hueAngle);
    gl.uniform1f(locs.gain, gain);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  function cancelLoop(state) {
    if (state.rafId !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(state.rafId);
    }
    state.rafId = null;
  }

  function schedule(state) {
    if (state.destroyed || state.paused || state.reduced || state.rafId !== null) return;
    if (typeof requestAnimationFrame !== 'function') return;
    state.rafId = requestAnimationFrame((now) => tick(state, now));
  }

  function tick(state, now) {
    state.rafId = null;
    if (state.destroyed || state.paused || state.reduced) return;

    const hidden = typeof document !== 'undefined' && document.visibilityState === 'hidden';
    if (hidden) {
      state.lastFrame = null;
      schedule(state);
      return;
    }

    if (state.minFrameMs > 0 && state.lastDrawMs !== null && (now - state.lastDrawMs) < state.minFrameMs * 0.92) {
      schedule(state);
      return;
    }

    if (state.lastFrame !== null) {
      const dtMs = Math.min(200, Math.max(0, now - state.lastFrame));
      state.elapsedSec += dtMs / 1000;
    }
    state.lastFrame = now;
    state.lastDrawMs = now;

    drawFrame(state, state.elapsedSec);
    schedule(state);
  }

  function destroyState(state) {
    if (!state || state.destroyed) return;
    state.destroyed = true;
    cancelLoop(state);

    if (state.observer && typeof state.observer.disconnect === 'function') {
      try { state.observer.disconnect(); } catch (_) { /* ignore */ }
    }
    if (state.onResize && typeof window !== 'undefined' && typeof window.removeEventListener === 'function') {
      window.removeEventListener('resize', state.onResize);
    }
    if (state.onVisibility && typeof document !== 'undefined' && typeof document.removeEventListener === 'function') {
      document.removeEventListener('visibilitychange', state.onVisibility);
    }
    if (state.reduceQuery && state.onReduce) {
      if (typeof state.reduceQuery.removeEventListener === 'function') {
        state.reduceQuery.removeEventListener('change', state.onReduce);
      } else if (typeof state.reduceQuery.removeListener === 'function') {
        state.reduceQuery.removeListener(state.onReduce);
      }
    }
    if (state.glCtx) {
      try {
        const { gl, prog } = state.glCtx;
        gl.deleteProgram(prog);
        const lose = gl.getExtension('WEBGL_lose_context');
        if (lose) lose.loseContext();
      } catch (_) { /* ignore */ }
      state.glCtx = null;
    }
    if (state.root && state.root.classList) {
      state.root.classList.remove(state.className);
    }
    removeElement(state.canvas);
    removeElement(state.styleEl);
    states.delete(state.root);
  }

  function handleReducedChange(state, event) {
    if (state.destroyed) return;
    state.reduced = !!(event && event.matches);
    if (state.reduced) {
      cancelLoop(state);
      drawFrame(state, state.elapsedSec);
    } else {
      state.lastFrame = null;
      state.lastDrawMs = null;
      schedule(state);
    }
  }

  if (typeof registerWallpaper !== 'function') return;

  registerWallpaper('oled-fractal', {
    options: [
      { key: 'mode',      label: 'Fractal scene',  type: 'choice', default: 'cycle',  choices: MODES },
      { key: 'palette',   label: 'Palette',        type: 'choice', default: 'dragon', choices: Object.keys(PALETTES) },
      { key: 'cycle_sec', label: 'Cycle seconds',  type: 'number', default: 180, min: 15,   max: 1800, step: 15 },
      { key: 'speed',     label: 'Speed',          type: 'number', default: 1.0, min: 0.1,  max: 3.0,  step: 0.1 },
      { key: 'intensity', label: 'Intensity',      type: 'number', default: 1.0, min: 0.2,  max: 1.5,  step: 0.05 },
      { key: 'zoom',      label: 'Zoom',           type: 'number', default: 1.0, min: 0.5,  max: 2.5,  step: 0.05 },
      { key: 'fps',       label: 'FPS cap',        type: 'number', default: 60,  min: 0,    max: 240,  step: 5 },
      { key: 'scale',     label: 'Render scale',   type: 'number', default: 0.75, min: 0.35, max: 1.0, step: 0.05 },
    ],

    apply({ root, options }) {
      if (!root) return;
      const existing = states.get(root);
      if (existing) destroyState(existing);

      const opts = options && typeof options === 'object' ? options : {};
      const suffix = (root.dataset && root.dataset.output) || 'page';
      const className = `wallpaper-oled-fractal-${suffix}`;
      const canvasId = `wallpaper-oled-fractal-canvas-${suffix}`;
      const styleId = `wallpaper-oled-fractal-style-${suffix}`;

      const rawMode = typeof opts.mode === 'string' ? opts.mode.toLowerCase() : 'cycle';
      const sceneIdx = SCENES.indexOf(rawMode);
      const cycle = sceneIdx < 0;
      const fixedScene = cycle ? 0 : sceneIdx;

      const paletteName = typeof opts.palette === 'string' && PALETTES[opts.palette]
        ? opts.palette
        : 'dragon';
      const cycleSec = clamp(finiteOr(opts.cycle_sec, 180), 15, 1800);
      const speed = clamp(finiteOr(opts.speed, 1.0), 0.1, 3.0);
      const intensity = clamp(finiteOr(opts.intensity, 1.0), 0.2, 1.5);
      const zoom = clamp(finiteOr(opts.zoom, 1.0), 0.5, 2.5);
      const fps = clamp(Math.round(finiteOr(opts.fps, 60)), 0, 240);
      const scale = clamp(finiteOr(opts.scale, 0.75), 0.35, 1.0);

      // Deterministic per-output seed so multi-monitor desks show distinct phase/scenes.
      const hash = hashString(String(suffix));
      const seed = (hash % 1000) / 100.0;
      const cycleOffset = (hash % SCENES.length) * cycleSec;
      const timeOffset = 12.0 + (hash % 97) * 0.7;

      const staleCanvas = typeof document !== 'undefined' ? document.getElementById(canvasId) : null;
      const staleStyle = typeof document !== 'undefined' ? document.getElementById(styleId) : null;
      removeElement(staleCanvas);
      removeElement(staleStyle);

      const styleEl = document.createElement('style');
      styleEl.id = styleId;
      styleEl.textContent = `
        .${className} {
          background-color: #000000 !important;
          background-image: none !important;
        }
        #${canvasId} {
          position: absolute;
          inset: 0;
          width: 100%;
          height: 100%;
          display: block;
          pointer-events: none;
          z-index: 0;
          background: #000000;
        }
      `;
      document.head.appendChild(styleEl);
      root.classList.add(className);

      const canvas = document.createElement('canvas');
      canvas.id = canvasId;
      canvas.className = 'wallpaper-oled-fractal-canvas';
      canvas.setAttribute('aria-hidden', 'true');
      if (root.firstChild) root.insertBefore(canvas, root.firstChild);
      else root.appendChild(canvas);

      const state = {
        root,
        className,
        styleEl,
        canvas,
        glCtx: initWebGL(canvas),
        cycle,
        fixedScene,
        cycleSec,
        cycleOffset,
        timeOffset,
        seed,
        paletteName,
        paletteData: paletteUniformArray(paletteName),
        speed,
        intensity,
        zoom,
        scale,
        minFrameMs: fps > 0 ? 1000 / fps : 0,
        elapsedSec: 0,
        lastFrame: null,
        lastDrawMs: null,
        rafId: null,
        paused: false,
        reduced: false,
        destroyed: false,
        reduceQuery: null,
        observer: null,
        onResize: null,
        onVisibility: null,
        onReduce: null,
      };

      state.reduceQuery = typeof window !== 'undefined' && typeof window.matchMedia === 'function'
        ? window.matchMedia('(prefers-reduced-motion: reduce)')
        : null;
      state.reduced = !!(state.reduceQuery && state.reduceQuery.matches);

      resizeCanvas(state);
      drawFrame(state, 0);

      state.onResize = () => {
        if (state.destroyed) return;
        resizeCanvas(state);
        drawFrame(state, state.elapsedSec);
      };
      if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
        window.addEventListener('resize', state.onResize);
      }

      const Observer = typeof window !== 'undefined' && window.ResizeObserver
        ? window.ResizeObserver
        : (typeof ResizeObserver !== 'undefined' ? ResizeObserver : null);
      if (typeof Observer === 'function') {
        try {
          state.observer = new Observer(() => {
            if (state.destroyed) return;
            resizeCanvas(state);
            drawFrame(state, state.elapsedSec);
          });
          state.observer.observe(root);
        } catch (_) {
          state.observer = null;
        }
      }

      if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
        state.onVisibility = () => {
          if (state.destroyed) return;
          if (document.visibilityState === 'visible') {
            state.lastFrame = null;
            state.lastDrawMs = null;
            if (!state.paused && !state.reduced) schedule(state);
          }
        };
        document.addEventListener('visibilitychange', state.onVisibility);
      }

      if (state.reduceQuery) {
        state.onReduce = (event) => handleReducedChange(state, event);
        if (typeof state.reduceQuery.addEventListener === 'function') {
          state.reduceQuery.addEventListener('change', state.onReduce);
        } else if (typeof state.reduceQuery.addListener === 'function') {
          state.reduceQuery.addListener(state.onReduce);
        }
      }

      states.set(root, state);
      if (!state.reduced) schedule(state);
    },

    clear({ root }) {
      if (!root) return;
      const state = states.get(root);
      if (state) {
        destroyState(state);
        return;
      }
      const suffix = (root.dataset && root.dataset.output) || 'page';
      if (root.classList) root.classList.remove(`wallpaper-oled-fractal-${suffix}`);
      if (typeof document !== 'undefined' && typeof document.getElementById === 'function') {
        removeElement(document.getElementById(`wallpaper-oled-fractal-canvas-${suffix}`));
        removeElement(document.getElementById(`wallpaper-oled-fractal-style-${suffix}`));
      }
    },

    pause({ root }) {
      if (!root) return;
      const state = states.get(root);
      if (!state || state.destroyed) return;
      state.paused = true;
      cancelLoop(state);
    },

    resume({ root }) {
      if (!root) return;
      const state = states.get(root);
      if (!state || state.destroyed || !state.paused) return;
      state.paused = false;
      state.lastFrame = null;
      state.lastDrawMs = null;
      if (!state.reduced) schedule(state);
    },
  });
})();
