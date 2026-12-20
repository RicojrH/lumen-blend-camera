#version 460 core

#include <flutter/runtime_effect.glsl>

out vec4 fragColor;

// Float uniforms (indices 0..25)
uniform vec2 uSize;                 // 0, 1
uniform vec3 uWhiteBalance;         // 2, 3, 4
uniform float uExposure;            // 5
uniform float uContrast;            // 6
uniform float uBlackLift;           // 7
uniform float uSaturation;          // 8
uniform vec2 uLightDir;             // 9, 10
uniform float uDirectionalStrength; // 11
uniform vec3 uAmbientColor;         // 12, 13, 14
uniform float uAmbientStrength;     // 15
uniform float uLightWrap;           // 16
uniform float uGrain;               // 17
uniform float uBlendStrength;       // 18
uniform float uTimeSeed;            // 19
uniform vec3 uKeyLightColor;        // 20, 21, 22
uniform vec3 uGroundBounceColor;    // 23, 24, 25

// Image sampler (index 0)
uniform sampler2D uTexture;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

vec3 srgbToLinear(vec3 c) {
  return pow(max(c, vec3(0.0)), vec3(2.2));
}

vec3 linearToSrgb(vec3 c) {
  return pow(max(c, vec3(0.0)), vec3(1.0 / 2.2));
}

vec4 samplePremul(vec2 uv) {
  vec2 clamped = clamp(uv, vec2(0.0), vec2(1.0));
  #ifdef IMPELLER_TARGET_OPENGLES
  clamped.y = 1.0 - clamped.y;
  #endif
  return texture(uTexture, clamped);
}

void main() {
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 uv = FlutterFragCoord().xy / safeSize;

  // Uniform-control-flow multi-scale alpha taps for crisp rim + organic wrap shading
  vec4 texel = samplePremul(uv);
  vec2 invSize = vec2(1.0) / max(uSize, vec2(64.0));
  vec2 stepNear = invSize * 3.0;
  vec2 stepMid = invSize * 8.5;

  float nR = samplePremul(uv + vec2(stepNear.x, 0.0)).a;
  float nL = samplePremul(uv - vec2(stepNear.x, 0.0)).a;
  float nD = samplePremul(uv + vec2(0.0, stepNear.y)).a;
  float nU = samplePremul(uv - vec2(0.0, stepNear.y)).a;

  float mR = samplePremul(uv + vec2(stepMid.x, 0.0)).a;
  float mL = samplePremul(uv - vec2(stepMid.x, 0.0)).a;
  float mD = samplePremul(uv + vec2(0.0, stepMid.y)).a;
  float mU = samplePremul(uv - vec2(0.0, stepMid.y)).a;

  float mDR = samplePremul(uv + vec2(stepMid.x, stepMid.y) * 0.85).a;
  float mUL = samplePremul(uv - vec2(stepMid.x, stepMid.y) * 0.85).a;
  float mUR = samplePremul(uv + vec2(stepMid.x, -stepMid.y) * 0.85).a;
  float mDL = samplePremul(uv + vec2(-stepMid.x, stepMid.y) * 0.85).a;

  float alpha = texel.a;
  if (alpha <= 0.002) {
    fragColor = vec4(0.0);
  } else {
    vec3 rawSrgb = clamp(texel.rgb / alpha, 0.0, 1.0);
    vec3 lin = srgbToLinear(rawSrgb);
    vec3 keyLin = srgbToLinear(clamp(uKeyLightColor, vec3(0.05), vec3(1.0)));
    vec3 ambLin = srgbToLinear(clamp(uAmbientColor, vec3(0.02), vec3(1.0)));
    vec3 gndLin = srgbToLinear(clamp(uGroundBounceColor, vec3(0.02), vec3(1.0)));

    // 1. Linear Exposure & Chromatic White Balance
    float evGain = exp2(uExposure);
    lin *= evGain * uWhiteBalance;

    // 2. Multi-scale silhouette normal & edge masks
    vec2 gradNear = vec2(nL - nR, nU - nD);
    vec2 gradMid = vec2(mL - mR, mU - mD);
    vec2 grad = gradNear * 0.65 + gradMid * 0.35;
    float gradLen = length(grad);
    vec2 rimNormal = gradLen > 0.008 ? (grad / gradLen) : vec2(0.0);

    float avgNear = (nR + nL + nD + nU) * 0.25;
    float avgMid = (mR + mL + mD + mU + mDR + mUL + mUR + mDL) * 0.125;
    float crispEdge = clamp((1.0 - avgNear) * 2.4, 0.0, 1.0);
    float broadEdge = clamp((1.0 - avgMid) * 1.9, 0.0, 1.0);

    // 3. Directional Key / Wrap Shading + Colored Rim Light + Ambient Shadow Fill
    vec2 bodyPos = (uv - vec2(0.5)) * 2.0;
    float bodyDot = clamp(dot(bodyPos, uLightDir), -1.0, 1.0);
    float rimDot = dot(rimNormal, uLightDir);

    // Smooth cylindrical key-to-shadow modulation tinted by key & ambient colors
    float keyWeight = smoothstep(-0.6, 0.85, bodyDot);
    vec3 keyTintNorm = keyLin / max(dot(keyLin, vec3(0.2126, 0.7152, 0.0722)), 0.15);
    vec3 ambTintNorm = ambLin / max(dot(ambLin, vec3(0.2126, 0.7152, 0.0722)), 0.12);
    vec3 shadeColor = mix(
      mix(vec3(1.0), clamp(ambTintNorm, vec3(0.55), vec3(1.45)), 0.32 * uAmbientStrength) * (1.0 - 0.18 * uDirectionalStrength),
      mix(vec3(1.0), clamp(keyTintNorm, vec3(0.65), vec3(1.45)), 0.28 * uDirectionalStrength) * (1.0 + 0.14 * uDirectionalStrength),
      keyWeight
    );
    lin *= shadeColor;

    // Fresnel-like Rim Light along lit silhouette edge (preserves dark lineart nicely)
    float rawLuma = dot(lin, vec3(0.2126, 0.7152, 0.0722));
    float rimMask = pow(max(rimDot, 0.0), 1.25) * (crispEdge * 0.65 + broadEdge * 0.35) * uDirectionalStrength;
    lin += keyLin * rimMask * (0.22 + 0.22 * smoothstep(0.02, 0.35, rawLuma));

    // Back-side silhouette self-shadowing
    float backShade = max(-rimDot, 0.0) * broadEdge * uDirectionalStrength;
    lin *= (1.0 - backShade * 0.20);

    // 4. Environmental Sky/Ambient Fill + Local Ground Bounce near shoes/legs
    float groundFactor = smoothstep(0.56, 1.0, uv.y);
    lin = mix(lin, lin * (ambLin * 1.15 + vec3(0.22)), uAmbientStrength * 0.38);
    lin += gndLin * groundFactor * uAmbientStrength * 0.14;

    // 5. Optical Light Wrap (soft environmental bleed across silhouette edge)
    float wrapAmt = (crispEdge * 0.7 + broadEdge * 0.3) * uLightWrap * 0.36;
    vec3 wrapColor = mix(ambLin, keyLin, 0.40) * 1.10;
    lin = mix(lin, max(lin, wrapColor), wrapAmt);

    // 6. Atmospheric Black-Level Lift (tinted by scene ambient haze)
    vec3 blackFloor = mix(vec3(0.015), ambLin * 0.32, 0.70) * uBlackLift;
    lin = lin * (1.0 - uBlackLift * 0.62) + blackFloor;

    // 7. Filmic Highlight Soft-Knee Roll-Off (prevents harsh clipping on skin/white clothes)
    lin = lin / (vec3(1.0) + max(lin - vec3(0.82), vec3(0.0)) * 0.58);

    // Convert back to sRGB for perceptual contrast, saturation & CMOS grain
    vec3 col = linearToSrgb(clamp(lin, 0.0, 1.0));

    float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
    col = mix(vec3(luma), col, uSaturation);
    col = (col - vec3(0.5)) * uContrast + vec3(0.5);

    if (uGrain > 0.001) {
      float n = hash12(floor(FlutterFragCoord().xy) + vec2(uTimeSeed * 17.3, uTimeSeed * 31.7)) - 0.5;
      float midWeight = 1.0 - abs(luma - 0.5) * 0.82;
      col += vec3(n * uGrain * 0.24 * midWeight);
    }

    col = clamp(col, 0.0, 1.0);
    vec3 finalRgb = mix(rawSrgb, col, clamp(uBlendStrength, 0.0, 1.0));
    fragColor = vec4(finalRgb * alpha, alpha);
  }
}
