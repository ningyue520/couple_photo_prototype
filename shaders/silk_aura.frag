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

// 轻量伪随机银盐颗粒
float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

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

  // 自适应明暗双重流光丝绸基底（暗态浓郁深邃 / 亮态通透浅雾光感）
  vec3 silk = mix(uColorA, uColorB, silkMix);
  vec3 darkBase = mix(vec3(0.075, 0.065, 0.085), silk, 0.88);
  vec3 lightBase = mix(vec3(0.955, 0.945, 0.935), silk, 0.86);
  vec3 col = mix(darkBase, lightBase, clamp(uLightMode, 0.0, 1.0));

  // 柔和微光丝绸脊线
  float ridge = pow(max(0.0, sin(r.x * 2.4 + r.y * 1.8 + t)), 4.0);
  vec3 ridgeTint = mix(uHighlight * 0.11, vec3(1.0) * 0.08, uLightMode);
  col += ridgeTint * ridge;

  // 丁达尔斜射体积光束（uRays 控制强度）
  if (uRays > 0.001) {
    float diag = (uv.x * 0.78 + uv.y * 0.52) - uTilt.x * 0.08;
    float beam1 = pow(max(0.0, 1.0 - abs(diag - 0.32) * 3.4), 2.5);
    float beam2 = pow(max(0.0, 1.0 - abs(diag - 0.58) * 4.6), 3.0);
    float verticalFade = smoothstep(0.85, 0.05, uv.y);
    float rays = (beam1 * 0.65 + beam2 * 0.45) * verticalFade * uRays;
    vec3 rayColor = mix(uHighlight * 0.18, vec3(1.0) * 0.14, uLightMode);
    col += rayColor * rays;
  }

  // 轻微暗角/雾边凝聚 + 细腻 35mm 胶片银盐颗粒
  float vignette = smoothstep(1.22, 0.24, length(p));
  float vigWeight = mix(0.20, 0.04, uLightMode);
  col *= (1.0 - vigWeight + vigWeight * vignette);
  float grain = (hash21(fragCoord + fract(uTime) * 37.0) - 0.5) * 0.014;
  col += grain;

  // 平滑范围约束，保留清透亮雾与浓郁暗房色彩张力
  col = clamp(col, vec3(0.04, 0.035, 0.045), vec3(0.975, 0.97, 0.965));

  fragColor = vec4(col, 1.0);
}
