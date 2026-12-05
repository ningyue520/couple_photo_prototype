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
    )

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
            search_blob TEXT NOT NULL DEFAULT ''
        )
        """.trimIndent()

    fun createPrimaryIndexesSql(): List<String> = listOf(
        "CREATE INDEX IF NOT EXISTS idx_photo_search_album ON $TABLE_PHOTOS(album_id)",
        "CREATE INDEX IF NOT EXISTS idx_photo_search_taken ON $TABLE_PHOTOS(taken_at_ms DESC)",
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
    fun buildFtsJoinQuerySql(engine: SearchEngine): String? {
        val ftsTable = ftsTableName(engine) ?: return null
        val orderClause = if (engine == SearchEngine.FTS5) {
            "bm25($ftsTable), p.taken_at_ms DESC"
        } else {
            "p.taken_at_ms DESC"
        }
        return """
            SELECT p.photo_id, p.album_id, p.caption, p.location, p.weather_tag, p.whispers_text, p.auto_tags_text, p.date_label
            FROM $ftsTable
            INNER JOIN $TABLE_PHOTOS p ON p.photo_id = $ftsTable.photo_id
            WHERE $ftsTable MATCH ?
            ORDER BY $orderClause
            LIMIT ?
        """.trimIndent()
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
     * 拼装主表统一小写检索冗余字段，供单字 `LIKE` 兜底与 `PLAIN` 降级模式毫秒级扫描。
     */
    fun buildSearchBlob(doc: SearchDocumentInput): String {
        return listOf(
            doc.caption,
            doc.location,
            doc.weatherTag,
            doc.whispersText,
            doc.autoTagsText,
            doc.dateLabel,
        ).mapNotNull { normalizeText(it).takeIf { s -> s.isNotEmpty() } }
            .joinToString(" ")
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
    ): String {
        val normalized = normalizeText(rawQuery)
        if (normalized.isEmpty()) return FIELD_CAPTION
        val terms = normalized.split(' ').filter { it.isNotEmpty() }

        fun matchesField(fieldValue: String): Boolean {
            val normField = normalizeText(fieldValue)
            if (normField.isEmpty()) return false
            return terms.any { normField.contains(it) }
        }

        return when {
            matchesField(caption) -> FIELD_CAPTION
            matchesField(location) -> FIELD_LOCATION
            matchesField(autoTagsText) -> FIELD_AUTO_TAGS
            matchesField(whispersText) -> FIELD_WHISPERS
            matchesField(weatherTag) -> FIELD_WEATHER
            matchesField(dateLabel) -> FIELD_DATE
            else -> FIELD_CAPTION
        }
    }
}
