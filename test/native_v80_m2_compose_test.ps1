$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$mathSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/OverlayComposeMath.kt'
if (!(Test-Path $mathSource)) { throw "OverlayComposeMath.kt not found at $mathSource" }

$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $dir = Join-Path $cache "$group/$name/$version"
    if (!(Test-Path $dir)) { return $null }
    $jar = Get-ChildItem $dir -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
    if (!$jar) { return $null }
    return $jar.FullName
}

function Find-Any-Version-Jar($group, $name, $preferredVersions) {
    foreach ($v in $preferredVersions) {
        $found = Find-Jar $group $name $v
        if ($found) { return $found }
    }
    $groupDir = Join-Path $cache "$group/$name"
    if (!(Test-Path $groupDir)) { throw "Missing cached ${group}:${name}" }
    $jar = Get-ChildItem $groupDir -Filter "$name-*.jar" -Recurse |
        Where-Object { $_.Name -notmatch '(-sources|-javadoc)\.jar$' } |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if (!$jar) { throw "Missing cached jar for ${group}:${name}" }
    return $jar.FullName
}

$kotlinVersion = $null
foreach ($candidateVersion in @('2.4.20', '2.3.20')) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) {
        $kotlinVersion = $candidateVersion
        break
    }
}
if (!$kotlinVersion) { throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v80-m2-compose-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $testKt = Join-Path $temp 'V80M2ComposeTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.OverlayComposeMath
import kotlin.math.abs

object V80M2ComposeTest {
    @JvmStatic
    fun main(args: Array<String>) {
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 1. 隐私边界路径校验
        assertTrue(
            "Blocks vault, encrypted and traversal paths",
            !OverlayComposeMath.isAllowedSourcePath("/data/files/vault_media/primary/a.wyvm") &&
                !OverlayComposeMath.isAllowedSourcePath("/data/files/private_vault/x.photo") &&
                !OverlayComposeMath.isAllowedSourcePath("/data/files/vault_state_primary.enc") &&
                !OverlayComposeMath.isAllowedSourcePath("/data/files/user_photos/../vault_header.json") &&
                !OverlayComposeMath.isAllowedSourcePath(""),
        )
        assertTrue(
            "Allows public user_photos and flutter asset paths",
            OverlayComposeMath.isAllowedSourcePath("/data/files/user_photos/op1.0.photo") &&
                OverlayComposeMath.isAllowedSourcePath("assets/photos/sample_01.jpg"),
        )

        // 2. 模式与羽化比例安全归一化
        assertTrue(
            "Normalizes compose modes safely",
            OverlayComposeMath.normalizeComposeMode("feather_blend") == OverlayComposeMath.MODE_FEATHER_BLEND &&
                OverlayComposeMath.normalizeComposeMode("SPLIT") == OverlayComposeMath.MODE_SPLIT &&
                OverlayComposeMath.normalizeComposeMode("unknown") == OverlayComposeMath.MODE_SPLIT,
        )
        assertTrue(
            "Clamps feather ratio within [0.04, 0.45] and handles NaN/Inf",
            OverlayComposeMath.clampFeatherRatio(0.001) == 0.04 &&
                OverlayComposeMath.clampFeatherRatio(0.99) == 0.45 &&
                OverlayComposeMath.clampFeatherRatio(Double.NaN) == OverlayComposeMath.DEFAULT_FEATHER_WIDTH_RATIO &&
                OverlayComposeMath.clampFeatherRatio(Double.POSITIVE_INFINITY) == OverlayComposeMath.DEFAULT_FEATHER_WIDTH_RATIO,
        )

        // 3. 640x480 Sobel 透明白轮廓精度与 <25ms 性能门禁
        val w = 640
        val h = 480
        val argb = IntArray(w * h) { idx ->
            val x = idx % w
            if (x < w / 2) 0xFF101010.toInt() else 0xFFF5F5F5.toInt()
        }
        // 预热 JIT 后测 5 次取中位数
        var lastOutline = IntArray(0)
        repeat(3) {
            val g = OverlayComposeMath.argbToGrayscale(argb)
            lastOutline = OverlayComposeMath.computeSobelWhiteOutlineArgb(g, w, h)
        }
        val timingsMs = mutableListOf<Double>()
        repeat(5) {
            val t0 = System.nanoTime()
            val g = OverlayComposeMath.argbToGrayscale(argb)
            lastOutline = OverlayComposeMath.computeSobelWhiteOutlineArgb(g, w, h)
            val elapsedMs = (System.nanoTime() - t0) / 1_000_000.0
            timingsMs.add(elapsedMs)
        }
        timingsMs.sort()
        val medianMs = timingsMs[timingsMs.size / 2]

        val edgePx = lastOutline[240 * w + 320]
        val flatLeftPx = lastOutline[240 * w + 100]
        val flatRightPx = lastOutline[240 * w + 500]
        val edgeAlpha = (edgePx ushr 24) and 0xFF
        val edgeRgb = edgePx and 0x00FFFFFF
        assertTrue(
            "Sobel detects sharp vertical edge as bright white translucent stroke",
            edgeAlpha > 200 && edgeRgb == 0x00FFFFFF,
            "edgeAlpha=$edgeAlpha, edgeRgb=0x${edgeRgb.toString(16)}",
        )
        assertTrue(
            "Sobel keeps flat regions completely transparent",
            flatLeftPx == 0 && flatRightPx == 0,
            "left=$flatLeftPx, right=$flatRightPx",
        )
        assertTrue(
            "640x480 Sobel outline executes in < 25ms (median=${String.format("%.2f", medianMs)}ms)",
            medianMs < 25.0,
            "timingsMs=$timingsMs",
        )

        // 4. 中心柔光羽化融合（余弦 S 曲线单调平滑过渡与尺寸精确校验）
        val tileW = 200
        val tileH = 80
        val overlap = 60
        val leftRed = IntArray(tileW * tileH) { 0xFFFF0000.toInt() }
        val rightBlue = IntArray(tileW * tileH) { 0xFF0000FF.toInt() }
        val (outW, blended) = OverlayComposeMath.blendHorizontalFeatherArgb(
            leftPixels = leftRed,
            rightPixels = rightBlue,
            tileWidth = tileW,
            tileHeight = tileH,
            overlapWidth = overlap,
        )
        assertTrue(
            "Feather blend output width equals 2*tileW - overlap",
            outW == tileW * 2 - overlap && blended.size == outW * tileH,
            "outW=$outW, size=${blended.size}",
        )
        val midRow = (tileH / 2) * outW
        val pureLeft = blended[midRow + 10]
        val pureRight = blended[midRow + outW - 10]
        assertTrue(
            "Non-overlapping sides preserve pure left & right pixels",
            pureLeft == 0xFFFF0000.toInt() && pureRight == 0xFF0000FF.toInt(),
            "left=0x${pureLeft.toString(16)}, right=0x${pureRight.toString(16)}",
        )

        val blendStart = tileW - overlap
        var prevRed = 256
        var prevBlue = -1
        var monotonic = true
        for (c in 0 until overlap) {
            val px = blended[midRow + blendStart + c]
            val r = (px ushr 16) and 0xFF
            val b = px and 0xFF
            if (r > prevRed || b < prevBlue) {
                monotonic = false
                break
            }
            prevRed = r
            prevBlue = b
        }
        val centerPx = blended[midRow + blendStart + overlap / 2]
        val centerR = (centerPx ushr 16) and 0xFF
        val centerB = centerPx and 0xFF
        assertTrue(
            "Center feather strip transitions monotonically with ~50/50 midpoint",
            monotonic && abs(centerR - centerB) <= 12 && centerR in 115..140 && centerB in 115..140,
            "monotonic=$monotonic, centerR=$centerR, centerB=$centerB",
        )

        // 5. 竖拍原图 EXIF 方向保留 + EXIF 修改后 SHA-256 强一致性校验
        assertTrue(
            "Preserves EXIF ROTATE_90 (6) on untouched capture copy and resets to NORMAL (1) only when pixels normalized",
            OverlayComposeMath.resolveFinalExifOrientation(6, pixelsNormalized = false) == 6 &&
                OverlayComposeMath.resolveFinalExifOrientation(8, pixelsNormalized = false) == 8 &&
                OverlayComposeMath.resolveFinalExifOrientation(6, pixelsNormalized = true) == 1 &&
                OverlayComposeMath.resolveFinalExifOrientation(0, pixelsNormalized = false) == 1,
        )
        run {
            val md = java.security.MessageDigest.getInstance("SHA-256")
            fun shaHex(bytes: ByteArray): String = md.digest(bytes).joinToString("") { "%02x".format(it) }
            val rawCapture = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x11, 0x22, 0xFF.toByte(), 0xD9.toByte())
            val stampedCapture = rawCapture + byteArrayOf(0x01, 0x02, 0x03)
            val preHash = shaHex(rawCapture)
            val finalHash = if (OverlayComposeMath.needsSha256RecomputeAfterExif(exifModified = true)) {
                shaHex(stampedCapture)
            } else {
                preHash
            }
            val untouchedHash = if (OverlayComposeMath.needsSha256RecomputeAfterExif(exifModified = false)) {
                shaHex(stampedCapture)
            } else {
                preHash
            }
            assertTrue(
                "Recomputes SHA-256 after EXIF modification so digest matches committed bytes 100%",
                finalHash == shaHex(stampedCapture) && finalHash != preHash && untouchedHash == preHash,
            )
        }

        println("V8.0-M2 overlay compose & Sobel matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $classesDir $mathSource $testKt
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) V80M2ComposeTest
    if ($LASTEXITCODE -ne 0) { throw 'V8.0-M2 compose test matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
