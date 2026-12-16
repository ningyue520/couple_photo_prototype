package com.withyou.couple_photo_prototype

/**
 * 离线图库检索纯逻辑分词与 SQL 构造器（零 Android 依赖，支持 JVM 单测直接验证）。
 *
 * 设计要点：
 * 1. 中文/日韩统一表意文字走 2-gram 滑窗分词（如 "海边日落" -> "海边 边日 日落"），
 *    同时为单字查询自动触发主表 `LIKE` 安全兜底，彻底解决 Android 原生 SQLite 无中文分词器的痛点；
 * 2. ASCII 字母与数字按连续词元保留小写（如 "2026"、"tokyo"），兼顾日期/英文地名/标签检索；
 * 3. 支持 `FTS5 -> FTS4 -> PLAIN` 三档无感降级建表与查询构造，严格转义 FTS 特殊符号防止语法异常。
 */
object SearchIndexTokenizer {
    const val TABLE_PHOTOS = "photo_search_docs"
    const val TABLE_FTS5 = "photo_search_fts5"
    const val TABLE_FTS4 = "photo_search_fts4"
    const val TABLE_META = "search_index_meta"

    const val FIELD_CAPTION = "caption"
    const val FIELD_LOCATION = "location"
    const val FIELD_WEATHER = "weather"
    const val FIELD_WHISPERS = "whispers"
    const val FIELD_AUTO_TAGS = "autoTags"
    const val FIELD_FINE = "fineTags"
    const val FIELD_CUSTOM = "customTags"
    const val FIELD_OCR = "ocrText"
    const val FIELD_DATE = "date"

    enum class SearchEngine(val wireName: String) {
        FTS5("fts5"),
        FTS4("fts4"),
        PLAIN("plain");

        companion object {
            fun selectBest(fts5Available: Boolean, fts4Available: Boolean): SearchEngine = when {
                fts5Available -> FTS5
                fts4Available -> FTS4
                else -> PLAIN
            }

            fun fromWireName(raw: String?): SearchEngine = when (raw?.trim()?.lowercase()) {
                "fts5" -> FTS5
                "fts4" -> FTS4
                else -> PLAIN
            }
        }
    }

    data class SearchDocumentInput(
        val photoId: String,
        val albumId: String,
        val dateLabel: String,
        val takenAtMs: Long,
        val caption: String,
        val location: String,
        val weatherTag: String,
        val whispersText: String,
        val autoTagsText: String,
        val faceCount: Int,
        val sha256: String,
        val dHash: String,
        val hasWhisper: Boolean = false,
        val hasVoice: Boolean = false,
        val isMutualHeart: Boolean = false,
        val isMotion: Boolean = false,
        val resolvedCity: String = "",
        val fineLabels: String = "",
        val customTags: String = "",
        val ocrText: String = "",
    )

    data class SearchFacetFilter(
        val hasWhisper: Boolean = false,
        val hasVoice: Boolean = false,
        val isMutualHeart: Boolean = false,
        val isMotion: Boolean = false,
        val city: String? = null,
    ) {
        val normalizedCity: String?
            get() = city?.trim()?.takeIf { it.isNotEmpty() }

        val isEmpty: Boolean
            get() = !hasWhisper && !hasVoice && !isMutualHeart && !isMotion && normalizedCity == null

        companion object {
            val EMPTY = SearchFacetFilter()
        }
    }

    data class QueryPlan(
        val normalizedQuery: String,
        val ftsMatchExpression: String?,
        val likePatterns: List<String>,
        val useLikeOnly: Boolean,
    )

    fun createMetaTableSql(): String =
        """
        CREATE TABLE IF NOT EXISTS $TABLE_META (
            meta_key TEXT PRIMARY KEY NOT NULL,
            meta_value TEXT NOT NULL
        )
        """.trimIndent()

    fun createPrimaryTableSql(): String =
        """
        CREATE TABLE IF NOT EXISTS $TABLE_PHOTOS (
            photo_id TEXT PRIMARY KEY NOT NULL,
            album_id TEXT NOT NULL,
            date_label TEXT NOT NULL DEFAULT '',
            taken_at_ms INTEGER NOT NULL DEFAULT 0,
            caption TEXT NOT NULL DEFAULT '',
            location TEXT NOT NULL DEFAULT '',
            weather_tag TEXT NOT NULL DEFAULT '',
            whispers_text TEXT NOT NULL DEFAULT '',
            auto_tags_text TEXT NOT NULL DEFAULT '',
            face_count INTEGER NOT NULL DEFAULT 0,
            sha256 TEXT NOT NULL DEFAULT '',
            d_hash TEXT NOT NULL DEFAULT '',
            has_whisper INTEGER NOT NULL DEFAULT 0,
            has_voice INTEGER NOT NULL DEFAULT 0,
            is_mutual_heart INTEGER NOT NULL DEFAULT 0,
            is_motion INTEGER NOT NULL DEFAULT 0,
            resolved_city TEXT NOT NULL DEFAULT '',
            search_blob TEXT NOT NULL DEFAULT '',
            fine_labels TEXT NOT NULL DEFAULT '',
            custom_tags TEXT NOT NULL DEFAULT '',
            ocr_text TEXT NOT NULL DEFAULT '',
            ocr_version INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent()

    fun createPrimaryIndexesSql(): List<String> = listOf(
        "CREATE INDEX IF NOT EXISTS idx_photo_search_sha ON $TABLE_PHOTOS(sha256, ocr_version)",
        "CREATE INDEX IF NOT EXISTS idx_photo_search_album ON $TABLE_PHOTOS(album_id)",
        "CREATE INDEX IF NOT EXISTS idx_photo_search_taken ON $TABLE_PHOTOS(taken_at_ms DESC)",
        "CREATE INDEX IF NOT EXISTS idx_photo_search_city ON $TABLE_PHOTOS(resolved_city)",
        "CREATE INDEX IF NOT EXISTS idx_photo_search_facets ON $TABLE_PHOTOS(has_whisper, has_voice, is_mutual_heart, is_motion)",
    )

    fun createFtsTableSql(engine: SearchEngine): String? = when (engine) {
        SearchEngine.FTS5 ->
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS $TABLE_FTS5 USING fts5(
                photo_id UNINDEXED,
                album_id UNINDEXED,
                caption_tokens,
                location_tokens,
                weather_tokens,
                whispers_tokens,
                auto_tags_tokens,
                date_tokens,
                fine_labels_tokens,
                custom_tags_tokens,
                ocr_tokens,
                tokenize='unicode61'
            )
            """.trimIndent()

        SearchEngine.FTS4 ->
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS $TABLE_FTS4 USING fts4(
                photo_id,
                album_id,
                caption_tokens,
                location_tokens,
                weather_tokens,
                whispers_tokens,
                auto_tags_tokens,
                date_tokens,
                fine_labels_tokens,
                custom_tags_tokens,
                ocr_tokens,
                notindexed=photo_id,
                notindexed=album_id,
                tokenize=unicode61
            )
            """.trimIndent()

        SearchEngine.PLAIN -> null
    }

    fun ftsTableName(engine: SearchEngine): String? = when (engine) {
        SearchEngine.FTS5 -> TABLE_FTS5
        SearchEngine.FTS4 -> TABLE_FTS4
        SearchEngine.PLAIN -> null
    }

    /**
     * 标准 SQLite 临时 FTS 探测 SQL（使用 `temp.<table_name>`，避免非法 `CREATE TEMP VIRTUAL TABLE` 语法）。
     */
    fun probeFtsCreateSql(engine: SearchEngine): String? = when (engine) {
        SearchEngine.FTS5 -> "CREATE VIRTUAL TABLE IF NOT EXISTS temp._wy_probe_fts5 USING fts5(x)"
        SearchEngine.FTS4 -> "CREATE VIRTUAL TABLE IF NOT EXISTS temp._wy_probe_fts4 USING fts4(x)"
        SearchEngine.PLAIN -> null
    }

    fun probeFtsDropSql(engine: SearchEngine): String? = when (engine) {
        SearchEngine.FTS5 -> "DROP TABLE IF EXISTS temp._wy_probe_fts5"
        SearchEngine.FTS4 -> "DROP TABLE IF EXISTS temp._wy_probe_fts4"
        SearchEngine.PLAIN -> null
    }

    /**
     * 构造 FTS5/FTS4 关联主表查询 SQL：不对 FTS 虚表起冲突别名，统一以虚表原名引用 `MATCH` 与 `bm25()`。
     */
    fun buildFtsJoinQuerySql(engine: SearchEngine): String? =
        buildFtsJoinQuerySql(engine, extraWhereClause = "")

    fun buildFtsJoinQuerySql(engine: SearchEngine, extraWhereClause: String): String? {
        val ftsTable = ftsTableName(engine) ?: return null
        val orderClause = if (engine == SearchEngine.FTS5) {
            "bm25($ftsTable), p.taken_at_ms DESC"
        } else {
            "p.taken_at_ms DESC"
        }
        val extraWhere = if (extraWhereClause.isBlank()) "" else " AND ($extraWhereClause)"
        return """
            SELECT p.photo_id, p.album_id, p.caption, p.location, p.weather_tag, p.whispers_text, p.auto_tags_text, p.date_label, p.fine_labels, p.custom_tags, p.ocr_text, p.sha256
            FROM $ftsTable
            INNER JOIN $TABLE_PHOTOS p ON p.photo_id = $ftsTable.photo_id
            WHERE $ftsTable MATCH ?$extraWhere
            ORDER BY $orderClause
            LIMIT ?
        """.trimIndent()
    }

    /**
     * F-04 毫秒级离线多维胶囊参数化 WHERE 子句构造（防 SQL 注入）。
     */
    fun buildFacetWhereClause(
        facets: SearchFacetFilter,
        tableAlias: String = "p",
    ): Pair<String, List<String>> {
        if (facets.isEmpty) return "" to emptyList()
        val prefix = if (tableAlias.isBlank()) "" else "$tableAlias."
        val clauses = ArrayList<String>(5)
        val args = ArrayList<String>(2)
        if (facets.hasWhisper) {
            clauses.add("${prefix}has_whisper = 1")
        }
        if (facets.hasVoice) {
            clauses.add("${prefix}has_voice = 1")
        }
        if (facets.isMutualHeart) {
            clauses.add("${prefix}is_mutual_heart = 1")
        }
        if (facets.isMotion) {
            clauses.add("${prefix}is_motion = 1")
        }
        val cleanCity = facets.normalizedCity
        if (cleanCity != null) {
            clauses.add("(${prefix}resolved_city = ? OR ${prefix}location LIKE ? ESCAPE '\\')")
            args.add(cleanCity)
            args.add("%${escapeLikeTerm(cleanCity)}%")
        }
        return clauses.joinToString(" AND ") to args
    }

    /**
     * 判断字符是否属于 CJK 汉字/假名/韩文音节等需要 2-gram 滑窗切分的表意文字。
     */
    fun isCjkChar(ch: Char): Boolean {
        val code = ch.code
        return (code in 0x4E00..0x9FFF) || // CJK Unified Ideographs
            (code in 0x3400..0x4DBF) || // CJK Extension A
            (code in 0xF900..0xFAFF) || // CJK Compatibility Ideographs
            (code in 0x3040..0x30FF) || // Hiragana & Katakana
            (code in 0xAC00..0xD7AF) // Hangul Syllables
    }

    private fun isAsciiWordChar(ch: Char): Boolean {
        return (ch in 'a'..'z') || (ch in 'A'..'Z') || (ch in '0'..'9')
    }

    /**
     * 规范化文本：去除首尾空白、统一小写、把全角空格与控制字符压成单空格。
     */
    fun normalizeText(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        val sb = StringBuilder(raw.length)
        var prevSpace = true
        for (ch in raw) {
            val mapped = when {
                ch == '\u3000' || ch.isWhitespace() -> ' '
                ch in 'Ａ'..'Ｚ' -> ('a'.code + (ch.code - 'Ａ'.code)).toChar()
                ch in 'ａ'..'ｚ' -> ('a'.code + (ch.code - 'ａ'.code)).toChar()
                ch in '０'..'９' -> ('0'.code + (ch.code - '０'.code)).toChar()
                else -> ch.lowercaseChar()
            }
            if (mapped == ' ') {
                if (!prevSpace) {
                    sb.append(' ')
                    prevSpace = true
                }
            } else {
                sb.append(mapped)
                prevSpace = false
            }
        }
        return sb.toString().trim()
    }

    /**
     * 生成用于写入 FTS 列的 2-gram + 英文/数字词元列表。
     * - 连续 CJK 长度 >= 2：输出全部相邻 2-gram（如 `"海边日落"` -> `["海边", "边日", "日落"]`）；
     * - 单个孤立 CJK 字（长度 == 1）：保留单字以支持孤字字段（如标签/天气单字）；
     * - 连续英文/数字词元：整体保留，若纯数字长度 >= 4 且含年份/月份等，直接原词保留。
     */
    fun extractIndexTokens(raw: String?): List<String> {
        val normalized = normalizeText(raw)
        if (normalized.isEmpty()) return emptyList()
        val tokens = LinkedHashSet<String>()
        val cjkRun = StringBuilder()
        val asciiRun = StringBuilder()

        fun flushCjk() {
            if (cjkRun.isEmpty()) return
            val s = cjkRun.toString()
            if (s.length == 1) {
                tokens.add(s)
            } else {
                for (i in 0 until s.length - 1) {
                    tokens.add(s.substring(i, i + 2))
                }
            }
            cjkRun.setLength(0)
        }

        fun flushAscii() {
            if (asciiRun.isEmpty()) return
            tokens.add(asciiRun.toString())
            asciiRun.setLength(0)
        }

        for (ch in normalized) {
            when {
                isCjkChar(ch) -> {
                    flushAscii()
                    cjkRun.append(ch)
                }
                isAsciiWordChar(ch) -> {
                    flushCjk()
                    asciiRun.append(ch)
                }
                else -> {
                    flushCjk()
                    flushAscii()
                }
            }
        }
        flushCjk()
        flushAscii()
        return tokens.toList()
    }

    fun tokenizeForIndex(raw: String?): String = extractIndexTokens(raw).joinToString(" ")

    /**
     * V10.0 全离线拼音与首字母增强分词（专用于写入 SQLite FTS5/FTS4 索引列）：
     * 在 100% 保留既有 2-gram 与 ASCII 词元的基础上，追加汉字全拼、相邻词拼与首字母缩写，
     * 令 `"dali"` / `"dl"` 毫秒召回 `"大理"`，`"haibian"` / `"hb"` 召回 `"海边"`，零网络依赖。
     */
    fun tokenizeForIndexWithPinyin(raw: String?): String {
        val base = extractIndexTokens(raw)
        val pinyin = extractPinyinTokens(raw)
        if (pinyin.isEmpty()) return base.joinToString(" ")
        val merged = LinkedHashSet<String>(base.size + pinyin.size)
        merged.addAll(base)
        merged.addAll(pinyin)
        return merged.joinToString(" ")
    }

    /**
     * 查询单个汉字的高频离线无声调拼音读音列表（支持常用多音字，未收录返回空列表）。
     */
    fun pinyinReadingsForChar(ch: Char): List<String> = PINYIN_BY_CHAR[ch] ?: emptyList()

    /**
     * 将文本中的连续中文分段展开为全离线拼音检索词元：
     * - 单字拼音（如 `"海"` -> `"hai"`）
     * - 相邻 2/3 字组合全拼与首字母（如 `"海边日落"` -> `"haibian"`, `"riluo"`, `"hb"`, `"rl"`）
     * - 分段完整全拼（<= 8 字）与完整首字母缩写（<= 12 字，如 `"qingdaozhanqiao"`, `"qdzq"`）
     */
    fun extractPinyinTokens(raw: String?): List<String> {
        val normalized = normalizeText(raw)
        if (normalized.isEmpty()) return emptyList()
        val out = LinkedHashSet<String>()
        val cjkRun = StringBuilder()

        fun flushRun() {
            if (cjkRun.isEmpty()) return
            appendRunPinyinTokens(cjkRun.toString(), out)
            cjkRun.setLength(0)
        }

        for (ch in normalized) {
            if (isCjkChar(ch)) {
                cjkRun.append(ch)
            } else {
                flushRun()
            }
        }
        flushRun()
        return out.toList()
    }

    private fun appendRunPinyinTokens(run: String, out: MutableSet<String>) {
        val readings = Array(run.length) { idx -> pinyinReadingsForChar(run[idx]) }
        for (list in readings) {
            for (py in list) {
                out.add(py)
            }
        }

        // 连续可读子段（避开极冷僻无映射字断链）
        var segStart = 0
        while (segStart < run.length) {
            while (segStart < run.length && readings[segStart].isEmpty()) segStart++
            if (segStart >= run.length) break
            var segEnd = segStart
            while (segEnd < run.length && readings[segEnd].isNotEmpty()) segEnd++

            val segLen = segEnd - segStart
            if (segLen >= 2) {
                val primaryFull = StringBuilder()
                val primaryInitials = StringBuilder()
                for (i in segStart until segEnd) {
                    val primary = readings[i][0]
                    primaryFull.append(primary)
                    primaryInitials.append(primary[0])
                }
                if (segLen <= 8) {
                    out.add(primaryFull.toString())
                }
                if (segLen <= 12) {
                    out.add(primaryInitials.toString())
                }

                // 相邻 2 字组合全拼 + 首字母（含多音字首二读音交叉）
                for (i in segStart until segEnd - 1) {
                    val r0 = readings[i]
                    val r1 = readings[i + 1]
                    for (a in r0) {
                        for (b in r1) {
                            out.add(a + b)
                            out.add("${a[0]}${b[0]}")
                        }
                    }
                }
                // 相邻 3 字组合全拼 + 首字母（服务 3 字地名/短语如鼓浪屿/哈尔滨/向日葵）
                for (i in segStart until segEnd - 2) {
                    val a = readings[i][0]
                    val b = readings[i + 1][0]
                    val c = readings[i + 2][0]
                    out.add(a + b + c)
                    out.add("${a[0]}${b[0]}${c[0]}")
                }
                // 短词（<=4 字）次读音整词变体（如重庆 chongqing、厦门 xiamen、长白山 changbaishan）
                if (segLen <= 4) {
                    val hasPolyphone = (segStart until segEnd).any { readings[it].size > 1 }
                    if (hasPolyphone) {
                        var combosFull = listOf("")
                        var combosInit = listOf("")
                        for (i in segStart until segEnd) {
                            val opts = readings[i].take(2)
                            val nextFull = ArrayList<String>(combosFull.size * opts.size)
                            val nextInit = ArrayList<String>(combosInit.size * opts.size)
                            for (py in opts) {
                                for (prev in combosFull) nextFull.add(prev + py)
                                for (prev in combosInit) nextInit.add(prev + py[0])
                            }
                            combosFull = nextFull
                            combosInit = nextInit
                        }
                        out.addAll(combosFull)
                        out.addAll(combosInit)
                    }
                }
            }
            segStart = segEnd
        }
    }

    fun buildFacetSemanticText(doc: SearchDocumentInput): String {
        val parts = ArrayList<String>(4)
        if (doc.hasWhisper || doc.whispersText.isNotBlank()) {
            parts.add("悄悄话 whisper 留言")
        }
        if (doc.hasVoice) {
            parts.add("留声 语音 voice")
        }
        if (doc.isMutualHeart) {
            parts.add("双方比心 双人挚爱 比心 mutual")
        }
        if (doc.isMotion) {
            parts.add("实况 live 动图 motion")
        }
        return parts.joinToString(" ")
    }

    /**
     * 拼装主表统一小写检索冗余字段，供单字 `LIKE` 兜底、`PLAIN` 降级模式与拼音前缀毫秒级扫描。
     */
    fun buildSearchBlob(doc: SearchDocumentInput): String {
        val facetText = buildFacetSemanticText(doc)
        val rawParts = listOf(
            doc.caption,
            doc.location,
            doc.resolvedCity,
            doc.weatherTag,
            doc.whispersText,
            doc.autoTagsText,
            doc.fineLabels,
            doc.customTags,
            facetText,
            doc.dateLabel,
        ).mapNotNull { normalizeText(it).takeIf { s -> s.isNotEmpty() } }
        val baseBlob = (rawParts + normalizeText(doc.ocrText)).joinToString(" ").trim()
        if (baseBlob.isEmpty()) return ""
        val pinyinTokens = LinkedHashSet<String>()
        for (part in rawParts) {
            pinyinTokens.addAll(extractPinyinTokens(part))
        }
        return if (pinyinTokens.isEmpty()) {
            baseBlob
        } else {
            "$baseBlob ${pinyinTokens.joinToString(" ")}"
        }
    }

    /**
     * 转义 SQLite `LIKE ... ESCAPE '\'` 模式的通配符。
     */
    fun escapeLikeTerm(term: String): String {
        val sb = StringBuilder(term.length + 4)
        for (ch in term) {
            if (ch == '\\' || ch == '%' || ch == '_') {
                sb.append('\\')
            }
            sb.append(ch)
        }
        return sb.toString()
    }

    /**
     * 为用户输入构造查询计划：
     * - 空查询返回 null；
     * - 包含单字 CJK 分段（如用户只搜 `"海"` 或 `"猫"`）或单字符查询时，标记 `useLikeOnly = true` 走主表 `LIKE` 兜底，
     *   避免 2-gram 索引无法召回 `"海边"` 中的单字 `"海"`；
     * - 长度 >= 2 的中文词或英文词构造安全转义的 FTS `MATCH` 表达式，并同时生成 `likePatterns` 供 `PLAIN` 降级或失败兜底。
     */
    fun buildQueryPlan(rawQuery: String?, engine: SearchEngine): QueryPlan? {
        val normalized = normalizeText(rawQuery)
        if (normalized.isEmpty()) return null

        val rawTerms = normalized.split(' ').map { it.trim() }.filter { it.isNotEmpty() }.take(8)
        if (rawTerms.isEmpty()) return null

        val likePatterns = rawTerms.map { "%${escapeLikeTerm(it)}%" }

        // 检查是否存在无法由 2-gram FTS 召回的单字/超短词段（例如 "海" 或 "a"）
        var needsLikeFallback = (engine == SearchEngine.PLAIN)
        val ftsTokens = LinkedHashSet<String>()

        for (term in rawTerms) {
            val extracted = extractIndexTokens(term)
            if (extracted.isEmpty()) {
                needsLikeFallback = true
                continue
            }
            // 若该词含孤立单字 CJK（长度 1）或长度 1 的 ASCII，则 2-gram 索引可能漏召回连续词内部字符
            val hasSingleCharCjkRun = hasIsolatedSingleCjk(term)
            if (hasSingleCharCjkRun || (term.length == 1 && !isCjkChar(term[0]))) {
                needsLikeFallback = true
            }
            ftsTokens.addAll(extracted)
        }

        if (needsLikeFallback || ftsTokens.isEmpty()) {
            return QueryPlan(
                normalizedQuery = normalized,
                ftsMatchExpression = null,
                likePatterns = likePatterns,
                useLikeOnly = true,
            )
        }

        val matchExpr = buildFtsMatchExpression(ftsTokens.toList(), engine)
        return QueryPlan(
            normalizedQuery = normalized,
            ftsMatchExpression = matchExpr,
            likePatterns = likePatterns,
            useLikeOnly = matchExpr == null,
        )
    }

    private fun hasIsolatedSingleCjk(term: String): Boolean {
        var runLen = 0
        for (ch in term) {
            if (isCjkChar(ch)) {
                runLen++
            } else {
                if (runLen == 1) return true
                runLen = 0
            }
        }
        return runLen == 1
    }

    /**
     * 严格转义并构造 FTS5 / FTS4 `MATCH` 表达式。
     * 所有 token 均经双引号包裹，内部双引号加倍，避免 `-` / `*` / `OR` / `NOT` 注入引发 SQLite 语法异常。
     */
    fun buildFtsMatchExpression(tokens: List<String>, engine: SearchEngine): String? {
        if (engine == SearchEngine.PLAIN || tokens.isEmpty()) return null
        val safeParts = tokens.mapNotNull { token ->
            val cleaned = token.replace("\"", "").trim()
            if (cleaned.isEmpty()) null else "\"$cleaned\""
        }.take(16)
        if (safeParts.isEmpty()) return null
        return safeParts.joinToString(" ")
    }

    /**
     * 按用户可读优先级判定最先命中的字段名，用于搜索结果高亮提示。
     */
    fun resolveMatchedField(
        rawQuery: String?,
        caption: String,
        location: String,
        weatherTag: String,
        whispersText: String,
        autoTagsText: String,
        dateLabel: String,
        fineLabels: String = "",
        customTags: String = "",
        ocrText: String = "",
    ): String {
        val normalized = normalizeText(rawQuery)
        if (normalized.isEmpty()) return FIELD_CAPTION
        val terms = normalized.split(' ').filter { it.isNotEmpty() }

        fun matchesField(fieldValue: String): Boolean {
            val normField = normalizeText(fieldValue)
            if (normField.isEmpty()) return false
            return terms.any { normField.contains(it) }
        }

        fun matchesFieldByPinyin(fieldValue: String): Boolean {
            val pinyinTokens = extractPinyinTokens(fieldValue)
            if (pinyinTokens.isEmpty()) return false
            return terms.any { term ->
                term.all { it in 'a'..'z' } && pinyinTokens.any { token ->
                    token == term || (term.length >= 2 && token.startsWith(term))
                }
            }
        }

        val commonFields = listOf(caption, location, autoTagsText, whispersText, weatherTag, dateLabel, customTags, fineLabels)
        val ocr = normalizeText(ocrText)
        if (terms.any { term ->
            ocr.contains(term) && commonFields.none { normalizeText(it).contains(term) }
        }) return FIELD_OCR

        return when {
            matchesField(caption) -> FIELD_CAPTION
            matchesField(location) -> FIELD_LOCATION
            matchesField(autoTagsText) -> FIELD_AUTO_TAGS
            matchesField(whispersText) -> FIELD_WHISPERS
            matchesField(weatherTag) -> FIELD_WEATHER
            matchesField(dateLabel) -> FIELD_DATE
            matchesField(customTags) -> FIELD_CUSTOM
            matchesField(fineLabels) -> FIELD_FINE
            matchesField(ocrText) -> FIELD_OCR
            matchesFieldByPinyin(customTags) -> FIELD_CUSTOM
            matchesFieldByPinyin(fineLabels) -> FIELD_FINE
            matchesFieldByPinyin(caption) -> FIELD_CAPTION
            matchesFieldByPinyin(location) -> FIELD_LOCATION
            matchesFieldByPinyin(autoTagsText) -> FIELD_AUTO_TAGS
            matchesFieldByPinyin(whispersText) -> FIELD_WHISPERS
            matchesFieldByPinyin(weatherTag) -> FIELD_WEATHER
            matchesFieldByPinyin(dateLabel) -> FIELD_DATE
            else -> FIELD_CAPTION
        }
    }

    fun ocrMatchedTermIndexes(rawQuery: String, ocrText: String): List<Int> {
        val ocr = normalizeText(ocrText)
        if (ocr.isEmpty()) return emptyList()
        return rawQuery.trim().split(Regex("\\s+"))
            .filter { it.isNotEmpty() }.take(8)
            .mapIndexedNotNull { index, term ->
                if (normalizeText(term).let { it.isNotEmpty() && ocr.contains(it) }) index else null
            }
    }

    /**
     * 轻量全离线汉语常用字拼音映射表（反向按音节紧凑压缩，零网络依赖，覆盖 1,800+ 常用汉字与高频多音字）。
     */
    private val PINYIN_BY_CHAR: Map<Char, List<String>> = buildMap {
        val rawBuckets: List<Pair<String, String>> = listOf(
            "a" to "啊阿呵腌",
            "ai" to "爱矮挨哀埃癌蔼艾碍隘",
            "an" to "安暗岸按案鞍氨庵俺黯",
            "ang" to "昂盎",
            "ao" to "奥澳傲熬袄凹敖遨",
            "ba" to "把吧八巴爸拔霸罢坝疤芭叭笆",
            "bai" to "白百拜败摆柏伯掰",
            "ban" to "半办班般伴板搬版斑扮颁瓣拌绊",
            "bang" to "帮棒傍榜绑邦膀磅蚌",
            "bao" to "包保报宝抱暴饱爆薄堡剥胞雹豹鲍",
            "bei" to "北被备倍背杯悲碑卑贝辈臂焙狈",
            "ben" to "本奔苯笨",
            "beng" to "崩蹦绷泵迸",
            "bi" to "比必笔闭壁避鼻币毕碧彼逼蔽弊毙臂庇痹秘",
            "bian" to "边变便编遍辨辩扁贬鞭匾汴",
            "biao" to "表标飙彪镖",
            "bie" to "别憋瘪蹩",
            "bin" to "宾滨彬斌濒缤殡",
            "bing" to "并病冰兵饼丙柄秉禀",
            "bo" to "波博播泊伯搏脖剥驳勃菠钵玻帛薄泊柏",
            "bu" to "不步部布补捕堡哺簿卜怖埠",
            "ca" to "擦嚓",
            "cai" to "才采彩菜财猜裁材踩蔡",
            "can" to "参餐残灿惨蚕惭璨",
            "cang" to "藏苍仓沧舱",
            "cao" to "草操槽曹糙嘈",
            "ce" to "测策侧册厕",
            "ceng" to "层曾蹭",
            "cha" to "茶查差察插叉刹岔茬诧搽",
            "chai" to "拆柴钗",
            "chan" to "产蝉禅缠馋颤铲阐搀产",
            "chang" to "长常场唱畅厂尝偿肠倡敞昌倡",
            "chao" to "朝超潮吵炒抄巢嘲钞",
            "che" to "车彻撤扯澈掣",
            "chen" to "晨沉陈尘臣称衬趁辰忱宸",
            "cheng" to "成城程称乘诚承撑澄橙呈惩逞骋",
            "chi" to "吃迟持池赤齿尺翅痴耻斥驰匙侈",
            "chong" to "重充冲虫崇宠涌憧",
            "chou" to "抽愁筹丑臭仇酬稠绸畴",
            "chu" to "出初处除楚触储厨础畜雏橱矗",
            "chuai" to "揣踹",
            "chuan" to "穿船传川串喘椽",
            "chuang" to "窗床创闯疮幢",
            "chui" to "吹垂锤炊椎",
            "chun" to "春纯唇醇淳椿蠢",
            "chuo" to "戳绰",
            "ci" to "次此词辞瓷慈磁刺赐伺雌疵",
            "cong" to "从聪葱丛匆囱",
            "cou" to "凑",
            "cu" to "粗促醋簇卒",
            "cuan" to "窜攒篡",
            "cui" to "脆翠催粹摧衰崔",
            "cun" to "村存寸忖",
            "cuo" to "错措搓挫撮磋",
            "da" to "大打达答搭瘩嗒",
            "dai" to "带代待呆袋戴贷歹怠逮傣黛",
            "dan" to "但单淡蛋担丹诞弹胆旦耽丹潭啖",
            "dang" to "当党档挡荡铛",
            "dao" to "到道岛倒导刀稻盗悼祷捣叨",
            "de" to "的得德地",
            "deng" to "等灯登凳邓澄瞪",
            "di" to "地第低底滴敌笛抵帝弟递堤蒂缔涤",
            "dian" to "点电店典垫颠殿淀奠惦甸碘掂",
            "diao" to "掉调吊雕钓刁",
            "die" to "蝶叠跌爹碟谍",
            "ding" to "定顶订丁钉盯鼎叮锭",
            "diu" to "丢",
            "dong" to "东冬动懂洞冻董栋咚",
            "dou" to "都斗豆抖逗陡兜窦",
            "du" to "度都读独渡毒堵肚赌督杜镀妒嘟",
            "duan" to "短段断端锻缎",
            "dui" to "对队堆兑敦",
            "dun" to "顿盾蹲吨敦钝遁炖",
            "duo" to "多朵躲夺堕惰舵跺哆",
            "e" to "鹅俄饿额恶扼遏鄂厄阿哦",
            "en" to "恩嗯",
            "er" to "而二儿耳尔洱饵贰",
            "fa" to "发法罚乏阀伐筏",
            "fan" to "饭繁翻反返泛帆凡烦范犯贩番樊",
            "fang" to "方放房防访芳仿纺妨坊",
            "fei" to "飞非费肥肺废啡沸菲匪吠扉",
            "fen" to "分粉份纷芬奋愤氛坟焚粪",
            "feng" to "风峰丰封枫蜂逢缝凤疯讽奉",
            "fo" to "佛",
            "fou" to "否",
            "fu" to "福服父夫复附富副府扶浮幅拂肤符抚辅俯覆赋傅赴妇负付腹缚",
            "ga" to "嘎咖",
            "gai" to "改该盖概钙丐",
            "gan" to "感干赶敢甘肝杆柑竿尴",
            "gang" to "港刚钢岗纲缸扛杠",
            "gao" to "高告糕搞稿膏羔镐",
            "ge" to "个各歌格哥隔阁割革鸽搁戈葛",
            "gei" to "给",
            "gen" to "跟根亘",
            "geng" to "更耕梗颈羹耿",
            "gong" to "工公共同宫功供攻贡恭躬弓巩",
            "gou" to "狗够购构沟勾钩垢苟",
            "gu" to "古故孤鼓姑骨谷固顾估雇股菇辜咕",
            "gua" to "挂瓜刮寡卦褂",
            "guai" to "怪乖拐",
            "guan" to "关观馆官管惯冠灌贯罐棺",
            "guang" to "光广逛",
            "gui" to "归贵桂规轨鬼跪柜瑰龟硅闺",
            "gun" to "滚棍",
            "guo" to "国过果锅郭裹廓",
            "ha" to "哈蛤",
            "hai" to "海还害孩亥骇骸",
            "han" to "寒汉含汗喊旱涵韩函翰罕酣焊",
            "hang" to "航行杭巷夯",
            "hao" to "好号豪毫浩耗郝皓嚎",
            "he" to "和合河何喝荷盒核贺赫鹤禾呵褐",
            "hei" to "黑嘿",
            "hen" to "很恨狠痕",
            "heng" to "横恒衡哼亨",
            "hong" to "红虹洪宏鸿烘轰哄弘",
            "hou" to "后候厚猴喉吼侯",
            "hu" to "湖护户呼互忽狐虎糊胡壶弧沪琥",
            "hua" to "花画话化华滑划哗桦",
            "huai" to "怀坏淮槐徊",
            "huan" to "欢换环还缓幻唤患焕痪寰",
            "huang" to "黄荒皇慌晃煌谎恍凰磺",
            "hui" to "回会灰辉挥汇惠绘毁慧悔恢徽晦卉",
            "hun" to "婚混魂昏浑荤",
            "huo" to "火活或获货伙惑霍祸豁",
            "ji" to "记几己季极机集及级即急计寄纪济继际激积绩鸡基肌迹寂既祭击忌剂姬畸稽",
            "jia" to "家加假佳佳架价驾夹嘉甲嫁颊稼茄",
            "jian" to "见间件建简坚减检渐剑健肩尖监兼践鉴键箭剪煎溅涧捡拣茧",
            "jiang" to "江将讲降奖疆姜浆僵匠酱",
            "jiao" to "叫交教角脚觉校焦骄娇胶浇郊嚼搅矫饺轿礁",
            "jie" to "节街接姐解界结借介届戒洁捷杰截竭揭睫桔",
            "jin" to "今金近进尽紧仅禁巾斤津筋锦谨晋浸劲",
            "jing" to "景京静经精净镜惊境竟敬竞警睛晶井劲鲸荆径",
            "jiong" to "炯窘",
            "jiu" to "就久九酒旧救究纠舅灸玖",
            "ju" to "局聚居举句具距剧巨拒惧俱橘菊驹锯拘矩鞠",
            "juan" to "卷捐倦绢鹃眷圈",
            "jue" to "觉决绝掘爵倔厥",
            "jun" to "军均君俊菌峻骏钧",
            "ka" to "卡咖喀",
            "kai" to "开凯慨楷揩",
            "kan" to "看刊堪勘坎砍侃",
            "kang" to "康抗扛慷炕",
            "kao" to "考靠烤拷",
            "ke" to "可客科刻课棵颗克渴壳咳苛磕坷",
            "ken" to "肯恳垦啃",
            "keng" to "坑铿",
            "kong" to "空控恐孔",
            "kou" to "口扣叩寇",
            "ku" to "哭苦酷库裤枯窟",
            "kua" to "跨夸垮挎胯",
            "kuai" to "快块筷会脍",
            "kuan" to "宽款",
            "kuang" to "框况狂矿旷眶筐",
            "kui" to "亏愧窥葵溃魁馈",
            "kun" to "困昆坤捆",
            "kuo" to "扩阔括廓",
            "la" to "拉辣啦蜡腊喇垃",
            "lai" to "来赖莱睐",
            "lan" to "蓝兰栏览懒烂拦篮澜揽缆",
            "lang" to "浪朗廊狼郎琅",
            "lao" to "老劳牢捞涝姥佬烙",
            "le" to "乐了勒",
            "lei" to "累雷类泪蕾垒肋擂",
            "leng" to "冷愣棱",
            "li" to "里理丽力离历立礼利例李梨璃黎粒励厉莉立砾荔俐栗",
            "lia" to "俩",
            "lian" to "连恋脸联练莲怜廉炼链帘敛",
            "liang" to "两亮凉粮良量梁辆晾谅",
            "liao" to "聊了料疗辽寥廖撩燎",
            "lie" to "列烈裂猎劣冽",
            "lin" to "林临邻淋琳霖鳞凛赁",
            "ling" to "灵零领令铃岭凌龄另菱陵伶",
            "liu" to "留流六柳刘溜榴硫瘤",
            "long" to "龙隆笼拢聋陇胧",
            "lou" to "楼露漏陋搂娄",
            "lu" to "路露录绿陆鹿炉卢芦鲁碌麓赂",
            "lv" to "旅绿律虑率滤铝屡缕履驴",
            "luan" to "乱卵峦孪",
            "lue" to "略掠",
            "lun" to "轮论伦沦仑",
            "luo" to "落罗洛络螺萝骆锣裸",
            "ma" to "妈马吗嘛码麻骂玛抹",
            "mai" to "买卖麦迈脉埋",
            "man" to "满慢漫曼蛮瞒馒蔓",
            "mang" to "忙芒盲茫莽",
            "mao" to "猫毛帽茂冒贸矛茅锚貌",
            "me" to "么",
            "mei" to "美每没眉梅妹玫煤媒枚霉魅镁",
            "men" to "门们闷焖",
            "meng" to "梦萌蒙猛盟孟朦",
            "mi" to "米密迷秘蜜弥觅谜眯醚",
            "mian" to "面眠绵棉免勉缅腼",
            "miao" to "秒苗妙描庙瞄渺",
            "mie" to "灭蔑",
            "min" to "民敏闽悯抿皿",
            "ming" to "明名鸣命铭茗冥",
            "miu" to "谬",
            "mo" to "莫默磨膜魔摸末模墨抹陌漠沫蘑",
            "mou" to "某谋眸",
            "mu" to "木目母暮幕牧慕姆墓募沐穆",
            "na" to "那拿哪纳呐娜钠",
            "nai" to "奶耐奈乃氖",
            "nan" to "南难男楠喃",
            "nang" to "囊",
            "nao" to "脑闹恼挠瑙",
            "ne" to "呢哪",
            "nei" to "内馁",
            "nen" to "嫩",
            "neng" to "能",
            "ni" to "你泥尼拟逆匿腻妮霓溺",
            "nian" to "年念粘碾捻",
            "niang" to "娘酿",
            "niao" to "鸟尿袅",
            "nie" to "捏聂孽镊",
            "nin" to "您",
            "ning" to "宁凝柠拧咛",
            "niu" to "牛扭纽钮拗",
            "nong" to "浓农弄脓",
            "nu" to "怒努奴",
            "nv" to "女",
            "nuan" to "暖",
            "nue" to "虐疟",
            "nuo" to "诺挪糯懦",
            "o" to "哦噢",
            "ou" to "偶欧藕鸥殴呕",
            "pa" to "怕爬趴帕琶扒",
            "pai" to "拍排派牌徘湃",
            "pan" to "盘盼攀判叛潘畔拌",
            "pang" to "旁胖庞膀磅",
            "pao" to "跑泡抛炮袍咆刨",
            "pei" to "陪配佩培赔沛胚",
            "pen" to "喷盆",
            "peng" to "朋碰棚蓬鹏捧烹膨彭",
            "pi" to "皮批匹披疲啤脾僻劈屁譬辟",
            "pian" to "片偏篇骗便翩",
            "piao" to "飘票漂瓢嫖",
            "pie" to "撇瞥",
            "pin" to "品拼贫频聘坪",
            "ping" to "平评瓶屏凭萍坪苹",
            "po" to "破坡婆泊迫颇泼魄",
            "pou" to "剖",
            "pu" to "普铺扑蒲朴瀑葡谱埔",
            "qi" to "起期七气奇其企齐骑棋旗启汽漆凄妻欺栖祈戚泣弃契歧崎",
            "qia" to "恰洽掐卡",
            "qian" to "前千牵浅签钱潜迁欠谦铅遣歉嵌虔",
            "qiang" to "强墙抢枪腔呛锵",
            "qiao" to "桥悄巧敲瞧乔侨翘峭壳窍",
            "qie" to "切且窃怯茄惬",
            "qin" to "亲琴勤芹侵钦禽寝沁秦",
            "qing" to "青清晴轻情请庆倾顷氢擎",
            "qiong" to "穷琼",
            "qiu" to "秋球求丘邱酋囚",
            "qu" to "去区取曲趣驱趋渠屈躯娶",
            "quan" to "全泉圈劝权券拳犬痊",
            "que" to "却确缺雀鹊瘸",
            "qun" to "群裙",
            "ran" to "然燃染冉",
            "rang" to "让壤嚷瓤",
            "rao" to "绕扰饶",
            "re" to "热惹",
            "ren" to "人认任忍仁刃韧妊",
            "reng" to "仍扔",
            "ri" to "日",
            "rong" to "容荣融蓉绒溶熔冗",
            "rou" to "柔肉揉",
            "ru" to "如入乳儒辱茹蠕汝",
            "ruan" to "软阮",
            "rui" to "瑞锐蕊睿",
            "run" to "润闰",
            "ruo" to "若弱",
            "sa" to "洒撒萨飒",
            "sai" to "赛塞腮鳃",
            "san" to "三散伞叁",
            "sang" to "桑丧嗓",
            "sao" to "扫骚嫂梢",
            "se" to "色涩瑟塞",
            "sen" to "森",
            "seng" to "僧",
            "sha" to "沙纱杀傻啥厦煞砂",
            "shai" to "晒筛",
            "shan" to "山闪善扇衫删陕珊杉栅煽擅",
            "shang" to "上商伤赏尚裳晌墒",
            "shao" to "少烧稍哨梢勺绍邵芍",
            "she" to "社设射涉舍摄蛇舌奢赦",
            "shen" to "深身神什甚申伸审沈慎渗肾绅",
            "sheng" to "生声胜升省盛圣剩绳牲甥",
            "shi" to "时是事十实市世使石室诗师史试食识适示始式湿失施视势士饰氏逝誓狮柿匙",
            "shou" to "手收首守受瘦寿售授兽",
            "shu" to "书树数暑熟舒属束述输鼠蔬叔疏殊淑竖恕薯梳",
            "shua" to "刷耍",
            "shuai" to "帅摔甩衰率",
            "shuan" to "栓拴",
            "shuang" to "双爽霜",
            "shui" to "水谁睡税",
            "shun" to "顺瞬吮",
            "shuo" to "说硕烁朔",
            "si" to "四思丝私司死似寺斯撕饲肆祀",
            "song" to "送松宋颂耸诵讼",
            "sou" to "搜艘嗽",
            "su" to "苏素速宿诉塑肃俗酥粟溯",
            "suan" to "算酸蒜",
            "sui" to "岁随碎虽穗遂隧髓",
            "sun" to "孙损笋",
            "suo" to "所锁缩索梭琐蓑",
            "ta" to "他她它塔踏塌拓榻",
            "tai" to "台太态抬泰胎苔汰钛",
            "tan" to "谈探滩炭叹坛毯潭弹坦贪摊瘫",
            "tang" to "糖堂汤躺唐塘趟烫棠",
            "tao" to "桃逃淘套讨陶涛滔掏",
            "te" to "特",
            "teng" to "疼腾藤誊",
            "ti" to "体提题替梯踢啼蹄剔屉",
            "tian" to "天甜田填添舔腆",
            "tiao" to "条跳挑调眺",
            "tie" to "贴铁帖",
            "ting" to "听停厅庭亭挺艇汀",
            "tong" to "同通童痛统铜筒桐瞳桶彤",
            "tou" to "头偷透投",
            "tu" to "图土途突兔涂吐徒屠秃",
            "tuan" to "团湍",
            "tui" to "推退腿颓蜕",
            "tun" to "吞屯囤臀",
            "tuo" to "脱拖托妥拓驼妥椭",
            "wa" to "瓦挖娃哇蛙洼袜",
            "wai" to "外歪",
            "wan" to "晚完玩湾万碗弯丸顽挽婉宛宛腕蔓",
            "wang" to "望忘往王网旺汪亡妄枉",
            "wei" to "微为位味未围维卫唯伟尾威委胃慰纬伪违危畏苇魏蔚喂",
            "wen" to "温文问闻稳吻纹蚊雯",
            "weng" to "翁嗡",
            "wo" to "我握窝卧蜗沃涡",
            "wu" to "无五午屋物雾舞武乌吴务误悟污伍巫芜勿捂呜钨",
            "xi" to "西喜夕细息溪洗戏系习吸惜稀席锡袭熙昔膝熄栖悉兮犀",
            "xia" to "夏下霞峡虾狭辖厦吓瞎暇匣",
            "xian" to "先现仙鲜线显闲限献险县贤咸衔掀纤弦馅嫌宪腺",
            "xiang" to "想香乡像向响享项象相箱巷祥翔湘详橡",
            "xiao" to "小笑晓校消宵萧销效肖削嚣潇哮",
            "xie" to "写些鞋谢斜协携卸泄谐械歇胁屑蟹邪",
            "xin" to "心新信欣辛薪芯馨锌",
            "xing" to "星行兴幸形性醒姓杏型刑腥",
            "xiong" to "熊兄胸雄凶匈",
            "xiu" to "休修秀绣袖羞嗅朽锈",
            "xu" to "需许续序叙虚徐须蓄绪恤旭絮酗",
            "xuan" to "选宣旋悬轩玄绚喧",
            "xue" to "雪学血削穴靴薛",
            "xun" to "寻巡旬迅讯训循熏勋殉",
            "ya" to "呀压牙雅亚芽鸭押涯哑鸦崖衙",
            "yan" to "眼烟言颜研沿严延盐岩演艳燕验厌宴咽淹炎檐砚谚堰",
            "yang" to "阳洋养样扬羊央氧仰杨痒秧漾",
            "yao" to "要遥摇药腰邀耀咬妖窑谣姚",
            "ye" to "夜也叶野业爷页液椰冶咽耶",
            "yi" to "一以已意衣依艺易异移益亿仪宜遗疑忆议义亦译疫椅翼蚁伊夷倚怡毅",
            "yin" to "音阴银因引印饮隐吟姻茵荫殷",
            "ying" to "影樱迎映应英营赢硬鹰盈颖婴荧莹",
            "yo" to "哟",
            "yong" to "永用拥勇涌泳咏庸佣踊",
            "you" to "有游又由友优右幼油邮幽悠犹诱忧柚鱿",
            "yu" to "与雨于语玉鱼遇余育预宇羽域欲喻愈浴御愉屿郁誉渔愚寓裕豫",
            "yuan" to "远元园圆原院愿源缘院袁渊援冤苑",
            "yue" to "月越约悦乐阅跃岳粤钥",
            "yun" to "云运韵允晕匀蕴孕",
            "za" to "杂砸扎咱",
            "zai" to "在再载灾栽宰仔",
            "zan" to "赞暂咱攒",
            "zang" to "藏脏葬赃",
            "zao" to "早造枣澡噪燥遭糟灶凿",
            "ze" to "则责择泽",
            "zei" to "贼",
            "zen" to "怎",
            "zeng" to "增曾赠憎",
            "zha" to "扎炸闸眨榨渣札诈",
            "zhai" to "摘窄宅斋债寨",
            "zhan" to "站栈展战占粘盏沾斩崭瞻绽",
            "zhang" to "张长章掌涨丈账障帐彰樟",
            "zhao" to "照找朝招着赵兆召罩沼",
            "zhe" to "这着者折遮哲浙蔗",
            "zhen" to "真珍镇阵针震振枕诊贞侦斟",
            "zheng" to "正整证争政征蒸睁挣郑症",
            "zhi" to "之只知至直值纸指志置制质支治枝织芝执职址植止旨智致秩滞挚稚",
            "zhong" to "中重种终钟忠众肿仲衷",
            "zhou" to "周洲舟昼骤宙轴粥皱肘",
            "zhu" to "主住注助竹逐祝筑珠柱煮猪著诸朱驻嘱烛铸",
            "zhua" to "抓爪",
            "zhuai" to "拽",
            "zhuan" to "转专传砖赚撰",
            "zhuang" to "装妆庄壮撞状桩",
            "zhui" to "追坠缀锥",
            "zhun" to "准谆",
            "zhuo" to "桌捉着浊卓酌拙琢",
            "zi" to "自字子紫资姿滋仔咨兹孜籽",
            "zong" to "总宗纵踪棕综粽",
            "zou" to "走奏骤邹",
            "zu" to "足组祖族阻租卒诅",
            "zuan" to "钻纂",
            "zui" to "最嘴醉罪",
            "zun" to "尊遵樽",
            "zuo" to "做作坐座左昨佐琢撮",
        )
        val temp = HashMap<Char, MutableList<String>>(2048)
        for ((py, chars) in rawBuckets) {
            for (ch in chars) {
                val list = temp.getOrPut(ch) { ArrayList(2) }
                if (!list.contains(py)) {
                    list.add(py)
                }
            }
        }
        for ((ch, list) in temp) {
            put(ch, list.toList())
        }
    }
}
