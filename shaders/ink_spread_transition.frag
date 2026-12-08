#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform vec2 uOrigin;
uniform float uSeed;
uniform float uMode;
uniform vec3 uEdgeTint;
uniform float uDarkMode;

out vec4 fragColor;

float hash21(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3.0 - 2.0 * f);
  float a = hash21(i);
  float b = hash21(i + vec2(1.0, 0.0));
  float c = hash21(i + vec2(0.0, 1.0));
  float d = hash21(i + vec2(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// 2 层旋转 FBM 有机噪声（8 次 hash，全程零 pow()，免疫 GLES NaN 黑块）
float fbm2(vec2 p) {
  mat2 rot = mat2(0.80, -0.60, 0.60, 0.80);
  float v = 0.66 * vnoise(p);
  p = rot * p * 2.04 + vec2(17.1, 31.7);
  v += 0.34 * vnoise(p);
  return v;
}

void main() {
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 uv = FlutterFragCoord().xy / safeSize;
  float aspect = safeSize.x / safeSize.y;
  vec2 scale = vec2(aspect, 1.0);
  vec2 origin = clamp(uOrigin, vec2(0.0), vec2(1.0));

  // 精确计算四角最大距离，确保任意宽高比下 progress=1.0 时 100% 铺满
  float d00 = length((vec2(0.0, 0.0) - origin) * scale);
  float d10 = length((vec2(1.0, 0.0) - origin) * scale);
  float d01 = length((vec2(0.0, 1.0) - origin) * scale);
  float d11 = length((vec2(1.0, 1.0) - origin) * scale);
  float maxDist = max(max(d00, d10), max(d01, d11));
  float dist = length((uv - origin) * scale) / max(maxDist, 0.001);

  float p = clamp(uProgress, 0.0, 1.0);
  float front = mix(-0.40, 1.44, p);

  // 模式 1 波前外早退：覆盖全部噪声场与柔雾最大延伸（0.445 < 0.45）避免圆弧硬切边
  if (uMode >= 0.5) {
    if (p <= 0.005 || p >= 0.995 || abs(dist - front) > 0.45) {
      fragColor = vec4(0.0);
      return;
    }
  } else {
    // 模式 0 远波前/全覆盖区早退：零 FBM 直出 1.0 或 0.0
    if (p >= 0.035 && dist < front - 0.40) {
      fragColor = vec4(1.0);
      return;
    }
    if (p <= 0.955 && dist > front + 0.48) {
      fragColor = vec4(0.0);
      return;
    }
  }

  // 轻量 2-octave 共享域扭曲水墨云雾与宣纸毛细触须（24 次 hash/px，算力直降 60%）
  float seed = mod(uSeed, 64.0);
  vec2 np = uv * scale * 2.85 + vec2(seed * 2.17, seed * 1.31);
  float baseN = vnoise(np);
  float warpY = fbm2(np + vec2(4.7, 2.9) + baseN * 0.85);
  vec2 warp = vec2(baseN, warpY) - 0.5;
  float cloud = fbm2(np * 1.38 + warp * 1.75);
  float tendrils = vnoise(np * 3.60 + warp * 2.35) - 0.5;

  // 有机水墨势能场，值域约 [-0.26, 1.26]
  float field = dist + (cloud - 0.5) * 0.34 + tendrils * 0.15;

  // 模式 0：dstIn 水墨柔边遮罩通道（主核心 + 淡雾羽化边界）
  if (uMode < 0.5) {
    float core = 1.0 - smoothstep(front - 0.12, front + 0.10, field);
    float halo = 1.0 - smoothstep(
      front - 0.04,
      front + 0.23,
      field - tendrils * 0.07
    );
    float maskAlpha = clamp(mix(core, halo, 0.30), 0.0, 1.0);
    maskAlpha *= smoothstep(0.0, 0.035, p);
    maskAlpha = mix(maskAlpha, 1.0, smoothstep(0.955, 1.0, p));
    fragColor = vec4(maskAlpha, maskAlpha, maskAlpha, maskAlpha);
    return;
  }

  // 模式 1：水墨波前柔雾霭 + 淡墨纤维 + 极克制光学透镜折射高光脊
  float env = sin(p * 3.14159265);
  float band = field - front;

  float mistRaw = 1.0 - smoothstep(0.0, 0.20, abs(band));
  float mist = mistRaw * mistRaw * (0.48 + 0.52 * cloud);

  float lensRaw = 1.0 - smoothstep(0.0, 0.052, abs(band + 0.018));
  float lensSpec = lensRaw * lensRaw * lensRaw *
      (0.42 + 0.58 * clamp(0.5 + tendrils * 1.6, 0.0, 1.0));

  float inkEdgeRaw = 1.0 - smoothstep(0.0, 0.095, abs(band - 0.035));
  float inkEdge = inkEdgeRaw * inkEdgeRaw *
      clamp(cloud * 1.15 - 0.15, 0.0, 1.0);

  float darkW = clamp(uDarkMode, 0.0, 1.0);
  vec3 mistColor = mix(
    mix(vec3(0.97, 0.96, 0.94), uEdgeTint, 0.26),
    mix(uEdgeTint, vec3(0.94, 0.91, 0.86), 0.36),
    darkW
  );
  vec3 inkWashColor = mix(
    mix(vec3(0.42, 0.40, 0.38), uEdgeTint * 0.62, 0.45),
    uEdgeTint * 0.72,
    darkW
  );
  vec3 lensColor = mix(
    vec3(1.0, 0.996, 0.988),
    vec3(0.98, 0.95, 0.90),
    darkW
  );

  float mistAlpha = mist * mix(0.24, 0.18, darkW) * env;
  float inkAlpha = inkEdge * mix(0.14, 0.08, darkW) * env;
  float lensAlpha = lensSpec * mix(0.36, 0.26, darkW) * env;

  float totalAlpha = clamp(mistAlpha + inkAlpha + lensAlpha, 0.0, 0.56);
  vec3 weightedRgb =
      mistColor * mistAlpha + inkWashColor * inkAlpha + lensColor * lensAlpha;
  vec3 finalRgb = totalAlpha > 0.0005 ? (weightedRgb / totalAlpha) : vec3(0.0);

  // Flutter RuntimeEffect 预乘 Alpha 输出
  fragColor = vec4(finalRgb * totalAlpha, totalAlpha);
}
