#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform vec2 uTilt;
uniform vec3 uColorA;
uniform vec3 uColorB;
uniform vec3 uHighlight;
uniform float uRays;
uniform float uLightMode;

out vec4 fragColor;

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = fragCoord / max(uSize, vec2(1.0));
  vec2 p = uv - 0.5;
  p.x *= uSize.x / max(uSize.y, 1.0);

  // 引入陀螺仪倾角轻微视差偏移
  vec2 shifted = p + vec2(uTilt.x * 0.14, uTilt.y * 0.10);

  // 多层流体域扭曲（Silk Domain Warping）
  float t = uTime * 0.24;
  vec2 q = vec2(
    sin(shifted.x * 2.1 + t) + cos(shifted.y * 1.7 - t * 0.75),
    cos(shifted.x * 1.6 - t * 0.8) + sin(shifted.y * 2.3 + t * 0.65)
  );
  vec2 r = vec2(
    sin((shifted.x + q.x * 0.38) * 2.8 - t * 0.9),
    cos((shifted.y + q.y * 0.38) * 2.5 + t * 0.85)
  );

  float waveA = 0.5 + 0.5 * sin(shifted.x * 1.8 + r.x * 1.35 + t * 0.6);
  float waveB = 0.5 + 0.5 * cos(shifted.y * 2.1 - r.y * 1.25 - t * 0.5);
  float silkMix = smoothstep(0.15, 0.88, waveA * 0.62 + waveB * 0.38);

  // V7.1 忠实还原各套主题莫兰迪自然画布色温（保留 uColorA 主体色阶，叠加克制 uColorB 柔和层次）
  vec3 silk = mix(uColorA, uColorB, silkMix * 0.42);
  vec3 darkBase = mix(uColorA * 0.90, silk, 0.85);
  vec3 lightBase = mix(uColorA, silk, 0.84);
  vec3 col = mix(darkBase, lightBase, clamp(uLightMode, 0.0, 1.0));

  // 柔和微光丝绸脊线（用平方连乘替代 pow(0, y) 避免 GLES NaN 黑块）
  float ridgeRaw = max(0.0, sin(r.x * 2.4 + r.y * 1.8 + t));
  float ridgeSq = ridgeRaw * ridgeRaw;
  float ridge = ridgeSq * ridgeSq;
  vec3 ridgeTint = mix(uHighlight * 0.06, vec3(1.0, 1.0, 1.0) * 0.032, uLightMode);
  col += ridgeTint * ridge;

  // 丁达尔斜射体积光束（uRays 控制强度，全程零 pow() 免疫 0 基底 NaN）
  if (uRays > 0.001) {
    float diag = (uv.x * 0.78 + uv.y * 0.52) - uTilt.x * 0.08;
    float b1 = max(0.0, 1.0 - abs(diag - 0.32) * 3.4);
    float b2 = max(0.0, 1.0 - abs(diag - 0.58) * 4.6);
    float beam1 = b1 * b1 * sqrt(b1);
    float beam2 = b2 * b2 * b2;
    float verticalFade = smoothstep(0.85, 0.05, uv.y);
    float rays = (beam1 * 0.65 + beam2 * 0.45) * verticalFade * uRays;
    vec3 rayColor = mix(uHighlight * 0.11, vec3(1.0, 1.0, 1.0) * 0.06, uLightMode);
    col += rayColor * rays;
  }

  // 轻微暗角/雾边凝聚
  float vignette = smoothstep(1.22, 0.24, length(p));
  float vigWeight = mix(0.18, 0.035, uLightMode);
  col *= (1.0 - vigWeight + vigWeight * vignette);

  // 平滑范围约束，保持冷暖色温准确不偏黄
  col = clamp(col, vec3(0.055, 0.051, 0.048), vec3(0.988, 0.990, 0.994));

  fragColor = vec4(col, 1.0);
}
