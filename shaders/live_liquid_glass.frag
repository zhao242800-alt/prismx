#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

// Automatically filled by ImageFilter.shader with full backdrop texture size in px.
uniform vec2 uSize;
uniform float uDpr;
uniform float uBevel;
uniform float uRefraction;
uniform float uDispersion;
uniform float uBlur;
uniform float uSaturation;
uniform float uBrightness;
uniform vec4 uTint;
uniform float uRim;
// Exact global screen rect of THIS pill in logical dp: (left, top, width, height).
uniform vec4 uPaneRect;
// xy: normalized glow center (0..1 within this pill), z: glow strength (0..1).
uniform vec3 uGlow;
// Direct premultiplied fade opacity (avoids OpacityLayer breaking BackdropFilter).
uniform float uOpacity;
uniform sampler2D uTexture;

out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);
const float kGoldenAngle = 2.39996322973;

vec2 toUv(vec2 localDp, vec2 screenDpSize) {
  vec2 globalDp = uPaneRect.xy + localDp;
  vec2 uv = clamp(globalDp / screenDpSize, 0.001, 0.999);
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return uv;
}

vec4 sampleBg(vec2 localDp, vec2 screenDpSize, float blurDp) {
  if (blurDp <= 0.05) {
    return texture(uTexture, toUv(localDp, screenDpSize));
  }
  vec4 acc = vec4(0.0);
  float radius = blurDp * 1.35;
  // 12-tap Vogel disc for smooth frosted look on Standard tier.
  for (int i = 0; i < 12; i++) {
    float t = (float(i) + 0.5) / 12.0;
    float r = sqrt(t) * radius;
    float a = float(i) * kGoldenAngle;
    vec2 offset = vec2(cos(a), sin(a)) * r;
    acc += texture(uTexture, toUv(localDp + offset, screenDpSize));
  }
  return acc / 12.0;
}

float roundedBoxDistance(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  vec2 s = sign(p);
  if (q.x > 0.0 && q.y > 0.0) {
    return normalize(q) * s;
  }
  if (q.x > q.y) {
    return vec2(s.x, 0.0);
  }
  return vec2(0.0, s.y);
}

void main() {
  float dpr = max(uDpr, 1.0);
  vec2 screenDpSize = max(uSize / dpr, vec2(1.0));
  vec2 screenDp = FlutterFragCoord().xy / dpr;
#ifdef IMPELLER_TARGET_OPENGLES
  screenDp.y = screenDpSize.y - screenDp.y;
#endif

  // Exact local coordinate inside THIS pill (0..uPaneRect.z, 0..uPaneRect.w).
  vec2 paneSize = max(uPaneRect.zw, vec2(1.0));
  vec2 p = screenDp - uPaneRect.xy;
  vec2 halfSize = paneSize * 0.5;
  float halfMinor = min(halfSize.x, halfSize.y);
  vec2 centered = p - halfSize;

  float radius = halfMinor;
  float inset = max(-roundedBoxDistance(centered, halfSize, radius), 0.0);
  vec2 normal = roundedBoxNormal(centered, halfSize, radius);

  // Proportional bevel profile keeps 44dp top buttons and 52dp bottom bar
  // equally crisp: clear lens center with bold curved edge refraction.
  float bevel = max(min(uBevel, halfMinor * 0.56), 1.0);
  float rise = 1.0 - clamp(inset / bevel, 0.0, 1.0);
  float depth = min(uRefraction, halfMinor * 0.68)
      * (1.0 - sqrt(max(1.0 - rise * rise, 0.0)));
  vec2 shift = -normal * depth;

  vec4 base = sampleBg(p + shift, screenDpSize, uBlur);

  // Chromatic RGB dispersion near the curved edge (Ultra tier).
  if (uDispersion > 0.0 && inset < 11.0) {
    float edgeMask = 1.0 - smoothstep(2.5, 11.0, inset);
    vec2 part = normal.yx * 0.52 * uDispersion * edgeMask;
    float r = sampleBg(p + shift + part, screenDpSize, uBlur).r;
    float b = sampleBg(p + shift - part, screenDpSize, uBlur).b;
    base.r = r;
    base.b = b;
  }

  vec3 bg = base.rgb / max(base.a, 1e-4);
  float luma = dot(bg, kLuma);
  bg = mix(vec3(luma), bg, uSaturation) * uBrightness;

  // Light crystal tint with gentle bright-frame darkening so glass stays clear
  // without washing out into milky gray or obscuring white icons.
  float brightBoost = clamp((luma - 0.58) / 0.42, 0.0, 1.0);
  float cover = uTint.a + (1.0 - uTint.a) * brightBoost * 0.22;
  vec3 color = mix(bg, uTint.rgb, cover);

  // Thin crisp dark outer hairline matching prism_ui's kLine (0.67dp).
  float outerDark = smoothstep(0.85, 0.0, inset) * 0.24;
  color *= 1.0 - outerDark;

  // Delicate diagonal specular rim highlight (~0.7dp wide, no thick white edge).
  float rimBand = exp(-inset / 0.72);
  float topLight = pow(max(0.0, dot(normal, normalize(vec2(-0.5, -0.866)))), 2.4);
  float botLight = pow(max(0.0, dot(normal, normalize(vec2(0.5, 0.866)))), 3.0);
  float hairline = 0.12;
  float spec = clamp((topLight * 0.85 + botLight * 0.40 + hairline) * rimBand * uRim, 0.0, 0.26);
  color = 1.0 - (1.0 - color) * (1.0 - vec3(spec));

  // Soft localized inner tap highlight masked away from the rim so small
  // circular buttons never blow out into a white border.
  if (uGlow.z > 0.001) {
    vec2 glowPos = uGlow.xy * paneSize;
    float dGlow = length(p - glowPos);
    float reach = max(halfMinor * 1.4, 30.0);
    float bloom = exp(-(dGlow * dGlow) / (reach * reach * 0.36));
    float innerMask = smoothstep(0.0, 3.0, inset);
    float glowAmt = uGlow.z * bloom * innerMask * 0.24;
    color = 1.0 - (1.0 - color) * (1.0 - vec3(glowAmt));
  }

  float a = clamp(uOpacity, 0.0, 1.0);
  fragColor = vec4(clamp(color, 0.0, 1.0) * a, a);
}
