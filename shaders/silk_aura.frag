#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform vec2 uTilt;
uniform vec3 uColorA;
uniform vec3 uColorB;
uniform vec3 uHighlight;
uniform float uRays;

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

  // 深丝绒基底色彩混合
  vec3 baseDark = vec3(0.065, 0.055, 0.072);
  vec3 col = mix(uColorA, uColorB, silkMix);
  col = mix(baseDark, col, 0.78);

  // 柔和微光丝绸脊线
  float ridge = pow(max(0.0, sin(r.x * 2.4 + r.y * 1.8 + t)), 4.0);
  col += uHighlight * (ridge * 0.085);

  // 丁达尔斜射体积光束（uRays 控制强度）
  if (uRays > 0.001) {
    float diag = (uv.x * 0.78 + uv.y * 0.52) - uTilt.x * 0.08;
    float beam1 = pow(max(0.0, 1.0 - abs(diag - 0.32) * 3.4), 2.5);
    float beam2 = pow(max(0.0, 1.0 - abs(diag - 0.58) * 4.6), 3.0);
    float verticalFade = smoothstep(0.85, 0.05, uv.y);
    float rays = (beam1 * 0.65 + beam2 * 0.45) * verticalFade * uRays;
    col += uHighlight * (rays * 0.16);
  }

  // 暗角凝聚画面高级感 + 细腻 35mm 胶片银盐颗粒
  float vignette = smoothstep(1.18, 0.25, length(p));
  col *= (0.78 + 0.22 * vignette);
  float grain = (hash21(fragCoord + fract(uTime) * 37.0) - 0.5) * 0.018;
  col += grain;

  // 深丝绒对比度安全上限钳制，保障雾白与香槟金细衬线字 100% 清晰锐利
  col = clamp(col, vec3(0.04, 0.035, 0.045), vec3(0.46, 0.39, 0.42));

  fragColor = vec4(col, 1.0);
}
