$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$visionMapperSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VisionLabelMapper.kt'
$tokenizerSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/SearchIndexTokenizer.kt'
if (!(Test-Path $visionMapperSource)) { throw "VisionLabelMapper.kt not found at $visionMapperSource" }
if (!(Test-Path $tokenizerSource)) { throw "SearchIndexTokenizer.kt not found at $tokenizerSource" }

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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v80-m3-vision-fts-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $testKt = Join-Path $temp 'V80M3VisionAndFtsTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.SearchIndexTokenizer
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchDocumentInput
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchEngine
import com.withyou.couple_photo_prototype.VisionLabelMapper
import com.withyou.couple_photo_prototype.VisionLabelMapper.RawLabel

object V80M3VisionAndFtsTest {
    @JvmStatic
    fun main(args: Array<String>) {
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 1. 8 大视觉聚落基础映射与双人合照优先规则
        assertTrue(
            "Maps all 8 couple clusters accurately",
            VisionLabelMapper.mapSingleLabel("Beach") == VisionLabelMapper.TAG_SCENERY &&
                VisionLabelMapper.mapSingleLabel("Iced Coffee") == VisionLabelMapper.TAG_FOOD &&
                VisionLabelMapper.mapSingleLabel("Fireworks") == VisionLabelMapper.TAG_NIGHT &&
                VisionLabelMapper.mapSingleLabel("Tabby Cat") == VisionLabelMapper.TAG_PET &&
                VisionLabelMapper.mapSingleLabel("Cherry Blossom") == VisionLabelMapper.TAG_FLOWER &&
                VisionLabelMapper.mapSingleLabel("Cityscape") == VisionLabelMapper.TAG_CITY &&
                VisionLabelMapper.mapSingleLabel("Snowfall") == VisionLabelMapper.TAG_TRAVEL &&
                VisionLabelMapper.ALL_CLUSTER_KEYS.size == 8,
        )

        assertTrue(
            "Avoids false positive substring matches (seafood -> food, not scenery)",
            VisionLabelMapper.mapSingleLabel("Seafood") == VisionLabelMapper.TAG_FOOD &&
                VisionLabelMapper.mapSingleLabel("Caterpillar") == null,
        )

        val coupleTags = VisionLabelMapper.mapLabelsToClusterTags(
            labels = listOf(
                RawLabel("Sunset", 0.91f),
                RawLabel("Beach", 0.85f),
                RawLabel("Coffee", 0.50f), // 低于默认阈值 0.60 应被过滤
                RawLabel("Fireworks", 0.72f),
                RawLabel("Train", 0.68f),
                RawLabel("Tower", 0.66f),
            ),
            faceCount = 2,
        )
        assertTrue(
            "Adds couple tag when faceCount >= 2, filters low confidence, and caps at 4",
            coupleTags.size == 4 &&
                coupleTags[0] == VisionLabelMapper.TAG_COUPLE &&
                coupleTags.contains(VisionLabelMapper.TAG_SCENERY) &&
                coupleTags.contains(VisionLabelMapper.TAG_NIGHT) &&
                coupleTags.contains(VisionLabelMapper.TAG_TRAVEL) &&
                !coupleTags.contains(VisionLabelMapper.TAG_FOOD),
            "got=$coupleTags",
        )

        val singleFaceTags = VisionLabelMapper.mapLabelsToClusterTags(
            labels = listOf(RawLabel("Flower", 0.88f)),
            faceCount = 1,
        )
        assertTrue(
            "Does not tag couple when faceCount < 2",
            singleFaceTags == listOf(VisionLabelMapper.TAG_FLOWER),
            "got=$singleFaceTags",
        )

        // 2. 隐私路径守卫与 content:// URI 兼容
        assertTrue(
            "Blocks vault, encrypted, recycle bin, traversal, and network URLs",
            !VisionLabelMapper.isAllowedVisionPath("/data/files/private_vault/a.photo") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/vault_media/primary/a.wyvm") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/vault_thumbs/t.wyv") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/vault_state_primary.enc") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/vault_header.json") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/user_photos/../vault_header.json") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/recycle_bin/del.photo") &&
                !VisionLabelMapper.isAllowedVisionPath("/data/files/backup.withyou") &&
                !VisionLabelMapper.isAllowedVisionPath("https://example.com/a.jpg") &&
                !VisionLabelMapper.isAllowedVisionPath(""),
        )

        assertTrue(
            "Allows public user_photos, flutter assets, and Android content:// URIs",
            VisionLabelMapper.isAllowedVisionPath("/data/user/0/com.withyou.couple_photo_prototype/files/user_photos/op1.0.photo") &&
                VisionLabelMapper.isAllowedVisionPath("assets/photos/sample_01.jpg") &&
                VisionLabelMapper.isAllowedVisionPath("content://media/external/images/media/42018"),
        )

        // 3. 截屏检测规则（服务「扫描今日拍摄」隐藏截屏开关）
        assertTrue(
            "Detects Android/OEM screenshots accurately while preserving camera shots",
            VisionLabelMapper.isScreenshotMedia("Screenshots", "IMG_001.png", "Pictures/Screenshots/") &&
                VisionLabelMapper.isScreenshotMedia("屏幕截图", "20261205.jpg", null) &&
                VisionLabelMapper.isScreenshotMedia("Camera", "Screenshot_20261205.png", null) &&
                !VisionLabelMapper.isScreenshotMedia("Camera", "IMG_20261205_180000.jpg", "DCIM/Camera/") &&
                !VisionLabelMapper.isScreenshotMedia("WeiXin", "mmexport1733400000.jpg", "Pictures/WeiXin/"),
        )

        // 4. 中文 2-gram 滑窗分词与中英混排
        val tokens = SearchIndexTokenizer.extractIndexTokens("海边日落 Tokyo 2026 晚霞")
        assertTrue(
            "Extracts Chinese 2-gram sliding window + lowercase ASCII tokens",
            tokens == listOf("海边", "边日", "日落", "tokyo", "2026", "晚霞"),
            "got=$tokens",
        )

        val singleCjkTokens = SearchIndexTokenizer.extractIndexTokens("猫")
        assertTrue(
            "Preserves single CJK char for indexing isolated fields",
            singleCjkTokens == listOf("猫"),
            "got=$singleCjkTokens",
        )

        // 5. FTS5 / FTS4 / PLAIN 三档引擎降级选择与建表 SQL 校验
        assertTrue(
            "Selects FTS5 -> FTS4 -> PLAIN downgrade order cleanly",
            SearchEngine.selectBest(fts5Available = true, fts4Available = true) == SearchEngine.FTS5 &&
                SearchEngine.selectBest(fts5Available = false, fts4Available = true) == SearchEngine.FTS4 &&
                SearchEngine.selectBest(fts5Available = false, fts4Available = false) == SearchEngine.PLAIN,
        )

        val fts5Sql = SearchIndexTokenizer.createFtsTableSql(SearchEngine.FTS5) ?: ""
        val fts4Sql = SearchIndexTokenizer.createFtsTableSql(SearchEngine.FTS4) ?: ""
        val plainSql = SearchIndexTokenizer.createFtsTableSql(SearchEngine.PLAIN)
        assertTrue(
            "Builds valid FTS5/FTS4 virtual table SQL and null for PLAIN",
            fts5Sql.contains("USING fts5(") &&
                fts5Sql.contains("photo_id UNINDEXED") &&
                fts4Sql.contains("USING fts4(") &&
                fts4Sql.contains("notindexed=photo_id") &&
                plainSql == null,
        )

        val probeFts5 = SearchIndexTokenizer.probeFtsCreateSql(SearchEngine.FTS5) ?: ""
        val probeFts4 = SearchIndexTokenizer.probeFtsCreateSql(SearchEngine.FTS4) ?: ""
        val joinFts5 = SearchIndexTokenizer.buildFtsJoinQuerySql(SearchEngine.FTS5) ?: ""
        val joinFts4 = SearchIndexTokenizer.buildFtsJoinQuerySql(SearchEngine.FTS4) ?: ""
        assertTrue(
            "Uses standard SQLite temp.<name> syntax for FTS probe and avoids FTS alias mismatch",
            probeFts5.startsWith("CREATE VIRTUAL TABLE IF NOT EXISTS temp.") &&
                !probeFts5.contains("TEMP VIRTUAL") &&
                probeFts4.startsWith("CREATE VIRTUAL TABLE IF NOT EXISTS temp.") &&
                !probeFts4.contains("TEMP VIRTUAL") &&
                joinFts5.contains("FROM ${SearchIndexTokenizer.TABLE_FTS5}\n") &&
                joinFts5.contains("ON p.photo_id = ${SearchIndexTokenizer.TABLE_FTS5}.photo_id") &&
                joinFts5.contains("WHERE ${SearchIndexTokenizer.TABLE_FTS5} MATCH ?") &&
                joinFts5.contains("bm25(${SearchIndexTokenizer.TABLE_FTS5})") &&
                !joinFts5.contains("${SearchIndexTokenizer.TABLE_FTS5} f") &&
                joinFts4.contains("FROM ${SearchIndexTokenizer.TABLE_FTS4}\n") &&
                joinFts4.contains("WHERE ${SearchIndexTokenizer.TABLE_FTS4} MATCH ?") &&
                !joinFts4.contains("bm25("),
        )

        // 6. 查询计划：多字走 FTS MATCH、单字自动走 LIKE 兜底、特殊符号防注入
        val multiCharPlan = SearchIndexTokenizer.buildQueryPlan("海边日落 咖啡", SearchEngine.FTS5)
        assertTrue(
            "Multi-char Chinese query builds safe quoted FTS5 MATCH plan",
            multiCharPlan != null &&
                !multiCharPlan.useLikeOnly &&
                multiCharPlan.ftsMatchExpression == "\"海边\" \"边日\" \"日落\" \"咖啡\"",
            "plan=$multiCharPlan",
        )

        val singleCharPlan = SearchIndexTokenizer.buildQueryPlan("海", SearchEngine.FTS5)
        assertTrue(
            "Single-char Chinese query falls back to LIKE safely to avoid 2-gram misses",
            singleCharPlan != null &&
                singleCharPlan.useLikeOnly &&
                singleCharPlan.ftsMatchExpression == null &&
                singleCharPlan.likePatterns == listOf("%海%"),
            "plan=$singleCharPlan",
        )

        val plainPlan = SearchIndexTokenizer.buildQueryPlan("海边日落", SearchEngine.PLAIN)
        assertTrue(
            "PLAIN engine always uses LIKE query plan",
            plainPlan != null &&
                plainPlan.useLikeOnly &&
                plainPlan.likePatterns == listOf("%海边日落%"),
            "plan=$plainPlan",
        )

        val injectionPlan = SearchIndexTokenizer.buildQueryPlan("100%_\"海边\" OR NOT -test*", SearchEngine.FTS5)
        val injectionMatch = injectionPlan?.ftsMatchExpression
        assertTrue(
            "Escapes LIKE wildcards and neutralizes FTS operators safely",
            injectionPlan != null &&
                injectionPlan.likePatterns.first().contains("100\\%\\_") &&
                (injectionMatch == null ||
                    (!injectionMatch.contains("*") &&
                        !injectionMatch.contains("-"))),
            "plan=$injectionPlan",
        )

        // 7. 命中字段归因与检索冗余字段构建
        val doc = SearchDocumentInput(
            photoId = "p1",
            albumId = "a1",
            dateLabel = "2026.05.20",
            takenAtMs = 1779206400000L,
            caption = "一起看海边日落",
            location = "青岛栈桥",
            weatherTag = "晴朗微风",
            whispersText = "那天风很温柔",
            autoTagsText = "山海风景 海边 日落",
            faceCount = 2,
            sha256 = "abc",
            dHash = "def",
        )
        val blob = SearchIndexTokenizer.buildSearchBlob(doc)
        assertTrue(
            "Builds unified normalized search blob across all indexed fields",
            blob.contains("一起看海边日落") &&
                blob.contains("青岛栈桥") &&
                blob.contains("那天风很温柔") &&
                blob.contains("山海风景") &&
                blob.contains("2026.05.20"),
        )
        assertTrue(
            "Resolves matchedField priority accurately",
            SearchIndexTokenizer.resolveMatchedField("日落", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_CAPTION &&
                SearchIndexTokenizer.resolveMatchedField("青岛", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_LOCATION &&
                SearchIndexTokenizer.resolveMatchedField("山海", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_AUTO_TAGS &&
                SearchIndexTokenizer.resolveMatchedField("温柔", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_WHISPERS &&
                SearchIndexTokenizer.resolveMatchedField("微风", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_WEATHER &&
                SearchIndexTokenizer.resolveMatchedField("2026.05", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_DATE,
        )

        println("ALL $passed V8.0-M3 VISION & FTS TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler `
        -no-stdlib -no-reflect -classpath $stdlib -d $classesDir `
        $visionMapperSource `
        $tokenizerSource `
        $testKt
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp ($classesDir + ';' + $stdlib) V80M3VisionAndFtsTest
    if ($LASTEXITCODE -ne 0) {
        throw "V80M3VisionAndFtsTest failed with exit code $LASTEXITCODE"
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -Recurse -Force $temp -ErrorAction SilentlyContinue
    }
}
