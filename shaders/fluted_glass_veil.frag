#include <flutter/runtime_effect.glsl>

// 《与你同框》V11.6 模块 2：长虹毛玻璃竖纹暗室锁幕（Fluted Glass Veil）
// - 遵循 Flutter Impeller / SkSL 规范：全程零 pow()（规避负/零底数 NaN）、预乘 Alpha 输出；
// - 竖向长虹圆柱棱纹折射 + 3 点磨砂散射 + 极克制缓慢流动低饱和底晕（暖琥珀 / 海盐蓝灰 / 深暖炭）；
// - 2*PI 周期相位无缝循环，绝无刺眼亮蓝，保障前景文字与密码点位 WCAG AA 高对比度可读性。

uniform vec2 uSize;
uniform float uTime;
uniform float uLightMode;
uniform float uVeilOpacity;
uniform vec3 uBaseColor;
uniform vec3 uAmberColor;
uniform vec3 uSeaSaltColor;
uniform vec3 uSpecularColor;

out vec4 fragColor;

vec3 sampleAura(
  vec2 p,
  float phase,
  vec2 seaCenter,
  vec2 amberCenter,
  vec2 sideCenter,
  float seaScale,
  float amberScale,
  float bottomAnchorWeight
) {
  // 光晕 1：中上部海盐蓝灰薄雾（呼应冷润上沿雾光）
  vec2 dSea = (p - seaCenter) * vec2(0.82, 1.08);
  float seaField = 1.0 - smoothstep(0.02, 0.96, length(dSea));
  float seaGlow = seaField * seaField;

  // 光晕 2：中下部偏左温润暖琥珀底晕（呼应暗室暖灯透光）
  vec2 dAmber = (p - amberCenter) * vec2(0.86, 1.04);
  float amberField = 1.0 - smoothstep(0.02, 0.92, length(dAmber));
  float amberGlow = amberField * amberField;

  // 光晕 3：右侧柔和海盐平衡光带，兼顾手机竖屏与平板横屏双端构图
  vec2 dSide = (p - sideCenter) * vec2(0.96, 0.88);
  float sideField = 1.0 - smoothstep(0.04, 0.84, length(dSide));
  float sideGlow = sideField * sideField * 0.54;

  // 轻微有机呼吸脉动
  float wave = 0.5 + 0.5 * sin(p.x * 3.0 + p.y * 2.1 + phase);
  float softPulse = 0.94 + 0.06 * wave;

  float seaWeight = seaScale * clamp(seaGlow + sideGlow, 0.0, 1.0) * softPulse;
  float amberWeight =
      amberScale * amberGlow * (0.94 + 0.06 * cos(p.y * 2.8 - phase));

  vec3 col = mix(uBaseColor, uSeaSaltColor, clamp(seaWeight, 0.0, 0.76));
  col = mix(col, uAmberColor, clamp(amberWeight, 0.0, 0.72));

  // 克制底部柔和锚定，保留中下部温润琥珀呼吸光晕而不压成死黑
  float bottomAnchor = smoothstep(0.68, 1.04, p.y);
  col = mix(col, uBaseColor, bottomAnchor * bottomAnchorWeight);

  return col;
}

void main() {
  float alpha = clamp(uVeilOpacity, 0.0, 1.0);
  if (alpha <= 0.001) {
    fragColor = vec4(0.0, 0.0, 0.0, 0.0);
    return;
  }

  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = clamp(fragCoord / safeSize, vec2(0.0), vec2(1.0));
  float lightW = clamp(uLightMode, 0.0, 1.0);
  float phase = uTime;

  // 舒展物理长虹棱宽（14..28dp）：手机 ~14dp / 平板横屏 ~26..28dp，彻底消除宽屏密集摩尔纹
  float ribWidth = clamp(safeSize.x / 28.0, 14.0, 28.0);
  float ribCoord = fragCoord.x / ribWidth;
  float cell = fract(ribCoord);
  float s = cell * 2.0 - 1.0;

  // 竖向长虹圆柱透镜水平周期折射 + 轻微纵向弯曲
  float lensSin = sin(s * 3.14159265);
  float cubicLens = s * s * s;
  float refractDx = lensSin * 0.022 + cubicLens * 0.011;
  float refractDy = (1.0 - s * s) * 0.0042;
  vec2 refractedUv = clamp(uv + vec2(refractDx, refractDy), vec2(0.0), vec2(1.0));

  // 预计算与采样点无关的光晕中心与权重，避免 3 点散射重复求 sin/cos 与 mix
  float driftX = sin(phase) * 0.042 + cos(phase * 2.0) * 0.016;
  float driftY = cos(phase) * 0.034;
  vec2 seaCenter = vec2(0.56 + driftX * 1.10, 0.18 + driftY * 0.85);
  vec2 amberCenter = vec2(0.32 - driftX * 1.05, 0.56 - driftY * 0.90);
  vec2 sideCenter = vec2(0.84 - driftX * 0.72, 0.46 + driftY * 0.98);
  float seaScale = mix(0.68, 0.62, lightW);
  float amberScale = mix(0.66, 0.60, lightW);
  float bottomAnchorWeight = mix(0.28, 0.18, lightW);

  // 3 点宽幅磨砂水平散射采样，呈现细腻喷砂光学毛玻璃质感
  float frostSpan = 0.024;
  vec3 cMid = sampleAura(
    refractedUv,
    phase,
    seaCenter,
    amberCenter,
    sideCenter,
    seaScale,
    amberScale,
    bottomAnchorWeight
  );
  vec3 cLeft = sampleAura(
    clamp(refractedUv - vec2(frostSpan, 0.0), vec2(0.0), vec2(1.0)),
    phase,
    seaCenter,
    amberCenter,
    sideCenter,
    seaScale,
    amberScale,
    bottomAnchorWeight
  );
  vec3 cRight = sampleAura(
    clamp(refractedUv + vec2(frostSpan, 0.0), vec2(0.0), vec2(1.0)),
    phase,
    seaCenter,
    amberCenter,
    sideCenter,
    seaScale,
    amberScale,
    bottomAnchorWeight
  );
  vec3 col = cMid * 0.50 + (cLeft + cRight) * 0.25;

  // 圆柱体受光面柔和乘性明暗起伏（保持暖琥珀与海盐雾气色相不泛死灰）
  float fluteShade = sin(cell * 6.2831853 - 0.55);
  float shadeAmp = mix(0.018, 0.014, lightW);
  col *= (1.0 + fluteShade * shadeAmp);

  // 棱柱受光柔宽亮带（全用二次乘法，无 pow）
  float specDist = 1.0 - smoothstep(0.0, 0.30, abs(cell - 0.28));
  float specRidge = specDist * specDist;
  float specStrength = mix(0.042, 0.16, lightW);
  col = mix(col, uSpecularColor, specRidge * specStrength);

  // 棱柱交界极柔凹槽微影（告别硬铁皮百叶窗反差）
  float edgeDist = min(cell, 1.0 - cell);
  float groove = 1.0 - smoothstep(0.0, 0.16, edgeDist);
  float grooveSq = groove * groove;
  float grooveWeight = mix(0.085, 0.055, lightW);
  vec3 grooveTarget = mix(uBaseColor * 0.62, uBaseColor * 0.86, lightW);
  col = mix(col, grooveTarget, grooveSq * grooveWeight);

  // 顶部极淡透光漫射 + 极轻四周柔和暗角（不压暗中央通透光晕）
  float topWash = (1.0 - smoothstep(0.0, 0.30, uv.y)) * mix(0.030, 0.050, lightW);
  col = mix(col, uSpecularColor, topWash);

  float radial = length((uv - 0.5) * vec2(1.0, 1.10));
  float vig = smoothstep(0.42, 1.02, radial);
  col = mix(col, uBaseColor, vig * mix(0.14, 0.07, lightW));

  col = clamp(col, vec3(0.0), vec3(1.0));

  // Flutter RuntimeEffect 预乘 Alpha 安全输出
  fragColor = vec4(col * alpha, alpha);
}
