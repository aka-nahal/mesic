// Aurora: three soft curtains of light over a dark sky, from domain-warped noise.
// Lows lift the curtains, mids speed up the drift, highs add a faint shimmer, and the
// slow "glow" signal moves the brightness by at most 8 %. No strobing, capped brightness.
#version 460 core

#include <flutter/runtime_effect.glsl>

precision mediump float;

uniform vec2 uSize;
uniform float uTime;
uniform float uBass;
uniform float uMid;
uniform float uTreble;
uniform float uGlow;
uniform vec3 uC1;
uniform vec3 uC2;
uniform vec3 uC3;
uniform vec3 uBase;
uniform float uCalm;

out vec4 fragColor;

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

float noise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

float fbm(vec2 p) {
  float v = 0.0;
  float a = 0.5;
  for (int i = 0; i < 4; i++) {
    v += a * noise(p);
    p = p * 2.03 + vec2(1.7, 9.2);
    a *= 0.5;
  }
  return v;
}

vec3 curtain(vec2 p, vec2 uv, float aspect, float t, float k, vec3 color, vec2 warp, float n) {
  float cx = (0.2 + 0.3 * k) * aspect + 0.18 * sin(t * 0.05 + k * 2.1) + 0.35 * (warp.x - 0.5);
  float dx = p.x - cx + 0.45 * (n - 0.5) + 0.12 * sin(uv.y * 3.0 + t * 0.07 + k);
  float band = exp(-dx * dx * 16.0);
  // Vertical rays inside the curtain.
  float streak = 0.25 + 0.75 * fbm(vec2(p.x * 9.0 + 0.8 * n + k * 3.1, t * 0.05 + k));
  streak = 1.5 * streak * streak;
  // Hanging from the sky: a bright lower edge that the lows lift, fading upwards.
  float edge = 0.8 - 0.1 * uBass - 0.14 * (n - 0.5) - 0.06 * k;
  float below = smoothstep(edge + 0.03, edge - 0.04, uv.y);
  float fade = exp(-max(0.0, edge - uv.y) * (1.8 + 0.4 * k));
  // A brighter rim along the lower edge, as real curtains have.
  float rim = exp(-pow((uv.y - edge) * 16.0, 2.0));
  return color * band * (streak * below * fade + 0.6 * rim * streak);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 uv = frag / uSize;
  float aspect = uSize.x / uSize.y;
  vec2 p = vec2(uv.x * aspect, uv.y);
  // uTime is already integrated with the mids (warp speed) on the CPU, so it never jumps.
  float t = uTime * 6.0;

  // Domain warp.
  vec2 q = vec2(fbm(p * 1.4 + vec2(0.0, t * 0.05)), fbm(p * 1.4 + vec2(5.2, -t * 0.04)));
  float warp = 1.8 + 0.5 * clamp(uMid, 0.0, 1.0);
  vec2 r = vec2(fbm(p * 1.9 + warp * q + vec2(1.7, 9.2) + t * 0.03), fbm(p * 1.9 + warp * q + vec2(8.3, 2.8) - t * 0.025));
  float n = fbm(p * 1.1 + 2.5 * r);

  // Sky: a dark tint, a little lighter towards the horizon.
  vec3 col = uBase * (0.6 + 0.8 * uv.y) + uBase * 0.35 * n;

  col += curtain(p, uv, aspect, t, 0.0, uC1, r, n) * 1.3;
  col += curtain(p, uv, aspect, t, 1.0, uC2, q, n) * 1.0;
  col += curtain(p, uv, aspect, t, 2.0, uC3, r.yx, n) * 0.8;

  // Shimmer (at most 6 %).
  float sh = fbm(p * 22.0 + vec2(t * 0.8, -t * 0.5));
  col += vec3(0.06) * (1.0 - 0.5 * uCalm) * uTreble * sh * smoothstep(0.85, 0.2, uv.y);

  // Slow brightness drift, ±8 %.
  col *= 1.0 + 0.16 * (clamp(uGlow, 0.0, 1.0) - 0.5);

  // Vignette.
  float vig = smoothstep(1.15, 0.35, length((uv - vec2(0.5, 0.45)) * vec2(1.1, 1.3)));
  col *= mix(0.45, 1.0, vig);

  // A little richer colour (overlapping curtains otherwise wash out towards grey).
  float l0 = dot(col, vec3(0.2126, 0.7152, 0.0722));
  col = max(mix(vec3(l0), col, 1.35), 0.0);

  // Never brighter than a mid tone.
  float lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
  if (lum > 0.36) {
    col *= 0.36 / lum;
  }
  fragColor = vec4(col, 1.0);
}
