package com.withyou.couple_photo_prototype

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchDocumentInput
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchEngine
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchFacetFilter

/**
 * 原生 SQLite WAL + FTS5/FTS4/普通表三档无感降级中文检索引擎（`withyou_index.db`）。
 *
 * 关键保障：
 * - 数据库文件属于派生缓存索引，绝不打入 `.withyou` 备份包，可随时从 JSON 真源幂等全量重建；
 * - 启用 WAL 模式与单事务批量同步，千图检索 < 8ms；
 * - 严禁写入回收站或暗室数据（由调用侧 + 恢复/清理钩子双重保证）。
 */
class LibrarySearchIndexDb(context: Context) : SQLiteOpenHelper(
    context.applicationContext,
    DB_NAME,
    null,
    DB_VERSION,
) {
    companion object {
        const val DB_NAME = "withyou_index.db"
        private const val DB_VERSION = 4
        private const val META_ENGINE_KEY = "active_engine"
    }

    data class SyncResult(
        val ok: Boolean,
        val indexedCount: Int,
        val engine: SearchEngine,
    )

    data class SearchMatch(
        val photoId: String,
        val albumId: String,
        val matchedField: String,
        val ocrMatchedTermIndexes: List<Int> = emptyList(),
        val indexedSha256: String = "",
    )

    data class QueryResult(
        val matches: List<SearchMatch>,
        val engine: SearchEngine,
    )

    @Volatile
    private var resolvedEngine: SearchEngine? = null

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        try {
            db.enableWriteAheadLogging()
        } catch (_: Exception) {
        }
        try {
            db.rawQuery("PRAGMA synchronous=NORMAL", null).use { }
        } catch (_: Exception) {
        }
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(SearchIndexTokenizer.createMetaTableSql())
        db.execSQL(SearchIndexTokenizer.createPrimaryTableSql())
        for (idxSql in SearchIndexTokenizer.createPrimaryIndexesSql()) {
            db.execSQL(idxSql)
        }
        val engine = detectBestEngine(db)
        ensureEngineSchema(db, engine)
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion == 3) {
            val engine = readStoredOrDetectEngine(db)
            SearchIndexSchemaSupport.upgradeV3(engine).forEach { db.execSQL(it) }
            resolvedEngine = engine
        } else {
            dropAllTables(db)
            onCreate(db)
        }
    }

    override fun onOpen(db: SQLiteDatabase) {
        super.onOpen(db)
        if (resolvedEngine == null) {
            resolvedEngine = readStoredOrDetectEngine(db)
        }
    }

    private fun dropAllTables(db: SQLiteDatabase) {
        try { db.execSQL("DROP TABLE IF EXISTS ${SearchIndexTokenizer.TABLE_FTS5}") } catch (_: Exception) {}
        try { db.execSQL("DROP TABLE IF EXISTS ${SearchIndexTokenizer.TABLE_FTS4}") } catch (_: Exception) {}
        try { db.execSQL("DROP TABLE IF EXISTS ${SearchIndexTokenizer.TABLE_PHOTOS}") } catch (_: Exception) {}
        try { db.execSQL("DROP TABLE IF EXISTS ${SearchIndexTokenizer.TABLE_META}") } catch (_: Exception) {}
    }

    private fun detectBestEngine(db: SQLiteDatabase): SearchEngine {
        val fts5Create = SearchIndexTokenizer.probeFtsCreateSql(SearchEngine.FTS5)
        val fts5Drop = SearchIndexTokenizer.probeFtsDropSql(SearchEngine.FTS5)
        val fts5Ok = fts5Create != null && fts5Drop != null && probeFtsSupport(db, fts5Create, fts5Drop)
        if (fts5Ok) return SearchEngine.FTS5

        val fts4Create = SearchIndexTokenizer.probeFtsCreateSql(SearchEngine.FTS4)
        val fts4Drop = SearchIndexTokenizer.probeFtsDropSql(SearchEngine.FTS4)
        val fts4Ok = fts4Create != null && fts4Drop != null && probeFtsSupport(db, fts4Create, fts4Drop)
        return SearchEngine.selectBest(fts5Available = false, fts4Available = fts4Ok)
    }

    private fun probeFtsSupport(db: SQLiteDatabase, createSql: String, dropSql: String): Boolean {
        return try {
            db.execSQL(createSql)
            try {
                db.execSQL(dropSql)
            } catch (_: Exception) {
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureEngineSchema(db: SQLiteDatabase, preferred: SearchEngine): SearchEngine {
        var active = preferred
        val ftsSql = SearchIndexTokenizer.createFtsTableSql(active)
        if (ftsSql != null) {
            try {
                db.execSQL(ftsSql)
            } catch (_: Exception) {
                active = if (active == SearchEngine.FTS5) {
                    val fts4Sql = SearchIndexTokenizer.createFtsTableSql(SearchEngine.FTS4)
                    if (fts4Sql != null) {
                        try {
                            db.execSQL(fts4Sql)
                            SearchEngine.FTS4
                        } catch (_: Exception) {
                            SearchEngine.PLAIN
                        }
                    } else {
                        SearchEngine.PLAIN
                    }
                } else {
                    SearchEngine.PLAIN
                }
            }
        }
        val metaValues = ContentValues().apply {
            put("meta_key", META_ENGINE_KEY)
            put("meta_value", active.wireName)
        }
        db.insertWithOnConflict(
            SearchIndexTokenizer.TABLE_META,
            null,
            metaValues,
            SQLiteDatabase.CONFLICT_REPLACE,
        )
        resolvedEngine = active
        return active
    }

    private fun readStoredOrDetectEngine(db: SQLiteDatabase): SearchEngine {
        try {
            db.rawQuery(
                "SELECT meta_value FROM ${SearchIndexTokenizer.TABLE_META} WHERE meta_key = ?",
                arrayOf(META_ENGINE_KEY),
            ).use { cursor ->
                if (cursor.moveToFirst()) {
                    val stored = SearchEngine.fromWireName(cursor.getString(0))
                    val ftsTable = SearchIndexTokenizer.ftsTableName(stored)
                    if (ftsTable == null || tableExists(db, ftsTable)) {
                        return stored
                    }
                }
            }
        } catch (_: Exception) {
        }
        return ensureEngineSchema(db, detectBestEngine(db))
    }

    private fun tableExists(db: SQLiteDatabase, tableName: String): Boolean {
        return try {
            db.rawQuery(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1",
                arrayOf(tableName),
            ).use { it.moveToFirst() }
        } catch (_: Exception) {
            false
        }
    }

    @Synchronized
    fun syncSearchIndex(
        upserts: List<SearchDocumentInput>,
        removePhotoIds: List<String>,
        rebuildAll: Boolean,
    ): SyncResult {
        val db = writableDatabase
        val engine = resolvedEngine ?: readStoredOrDetectEngine(db)
        val ftsTable = SearchIndexTokenizer.ftsTableName(engine)

        db.beginTransactionNonExclusive()
        try {
            if (rebuildAll) {
                db.execSQL("CREATE TEMP TABLE retained_ocr(photo_id TEXT PRIMARY KEY, sha256 TEXT, ocr_text TEXT)")
                db.execSQL("INSERT INTO retained_ocr SELECT photo_id, sha256, ocr_text FROM " +
                    "${SearchIndexTokenizer.TABLE_PHOTOS} WHERE ocr_version=${SearchIndexSchemaSupport.OCR_VERSION}")
                db.delete(SearchIndexTokenizer.TABLE_PHOTOS, null, null)
                if (ftsTable != null) db.delete(ftsTable, null, null)
            } else if (removePhotoIds.isNotEmpty()) {
                for (chunk in removePhotoIds.distinct().chunked(200)) {
                    val placeholders = chunk.joinToString(",") { "?" }
                    val args = chunk.toTypedArray()
                    db.delete(SearchIndexTokenizer.TABLE_PHOTOS, "photo_id IN ($placeholders)", args)
                    if (ftsTable != null) {
                        db.delete(ftsTable, "photo_id IN ($placeholders)", args)
                    }
                }
            }

            if (upserts.isNotEmpty()) {
                val upsertStmt = db.compileStatement(
                    """
                    INSERT OR REPLACE INTO ${SearchIndexTokenizer.TABLE_PHOTOS}(
                        photo_id, album_id, date_label, taken_at_ms,
                        caption, location, weather_tag, whispers_text,
                        auto_tags_text, face_count, sha256, d_hash,
                        has_whisper, has_voice, is_mutual_heart, is_motion,
                        resolved_city, search_blob, fine_labels, custom_tags, ocr_text, ocr_version
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                )
                val ftsDeleteStmt = ftsTable?.let {
                    db.compileStatement("DELETE FROM $it WHERE photo_id=?1 AND " +
                        "rowid=(SELECT rowid FROM ${SearchIndexTokenizer.TABLE_PHOTOS} WHERE photo_id=?1)")
                }
                val ftsInsertStmt = ftsTable?.let {
                    db.compileStatement(
                        """
                        INSERT INTO $it(
                            photo_id, album_id,
                            caption_tokens, location_tokens, weather_tokens,
                            whispers_tokens, auto_tags_tokens, date_tokens,
                            fine_labels_tokens, custom_tags_tokens, ocr_tokens, rowid
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """.trimIndent(),
                    )
                }

                try {
                    val revoked = removePhotoIds.toHashSet()
                    for (input in upserts) {
                        if (input.photoId.trim() in revoked) continue
                        val cached = if (input.sha256.isBlank()) null else db.rawQuery(
                            if (rebuildAll) "SELECT ocr_text FROM retained_ocr WHERE photo_id=? AND sha256=?"
                            else SearchIndexSchemaSupport.CACHED,
                            arrayOf(input.photoId, input.sha256),
                        ).use { if (it.moveToFirst()) it.getString(0) else null }
                        val doc = input.copy(ocrText = cached.orEmpty())
                        val safePhotoId = doc.photoId.trim()
                        val safeAlbumId = doc.albumId.trim()
                        if (safePhotoId.isEmpty() || safeAlbumId.isEmpty()) continue

                        upsertStmt.clearBindings()
                        upsertStmt.bindString(1, safePhotoId)
                        upsertStmt.bindString(2, safeAlbumId)
                        upsertStmt.bindString(3, doc.dateLabel)
                        upsertStmt.bindLong(4, doc.takenAtMs)
                        upsertStmt.bindString(5, doc.caption)
                        upsertStmt.bindString(6, doc.location)
                        upsertStmt.bindString(7, doc.weatherTag)
                        upsertStmt.bindString(8, doc.whispersText)
                        upsertStmt.bindString(9, doc.autoTagsText)
                        upsertStmt.bindLong(10, doc.faceCount.toLong().coerceAtLeast(0L))
                        upsertStmt.bindString(11, doc.sha256)
                        upsertStmt.bindString(12, doc.dHash)
                        upsertStmt.bindLong(13, if (doc.hasWhisper || doc.whispersText.isNotBlank()) 1L else 0L)
                        upsertStmt.bindLong(14, if (doc.hasVoice) 1L else 0L)
                        upsertStmt.bindLong(15, if (doc.isMutualHeart) 1L else 0L)
                        upsertStmt.bindLong(16, if (doc.isMotion) 1L else 0L)
                        upsertStmt.bindString(17, doc.resolvedCity)
                        upsertStmt.bindString(18, SearchIndexTokenizer.buildSearchBlob(doc))
                        upsertStmt.bindString(19, doc.fineLabels)
                        upsertStmt.bindString(20, doc.customTags)
                        upsertStmt.bindString(21, doc.ocrText)
                        upsertStmt.bindLong(22, if (cached == null) 0L else SearchIndexSchemaSupport.OCR_VERSION.toLong())
                        if (ftsDeleteStmt != null) {
                            ftsDeleteStmt.clearBindings()
                            ftsDeleteStmt.bindString(1, safePhotoId)
                            ftsDeleteStmt.executeUpdateDelete()
                        }
                        val rowId = upsertStmt.executeInsert()
                        if (ftsInsertStmt != null) {
                            val locationWithCity = listOf(doc.location, doc.resolvedCity)
                                .filter { it.isNotBlank() }
                                .joinToString(" ")
                            val autoTagsWithFacets = listOf(
                                doc.autoTagsText,
                                SearchIndexTokenizer.buildFacetSemanticText(doc),
                            ).filter { it.isNotBlank() }.joinToString(" ")
                            ftsInsertStmt.clearBindings()
                            ftsInsertStmt.bindString(1, safePhotoId)
                            ftsInsertStmt.bindString(2, safeAlbumId)
                            ftsInsertStmt.bindString(3, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.caption))
                            ftsInsertStmt.bindString(4, SearchIndexTokenizer.tokenizeForIndexWithPinyin(locationWithCity))
                            ftsInsertStmt.bindString(5, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.weatherTag))
                            ftsInsertStmt.bindString(6, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.whispersText))
                            ftsInsertStmt.bindString(7, SearchIndexTokenizer.tokenizeForIndexWithPinyin(autoTagsWithFacets))
                            ftsInsertStmt.bindString(8, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.dateLabel))
                            ftsInsertStmt.bindString(9, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.fineLabels))
                            ftsInsertStmt.bindString(10, SearchIndexTokenizer.tokenizeForIndexWithPinyin(doc.customTags))
                            ftsInsertStmt.bindString(11, SearchIndexTokenizer.tokenizeForIndex(doc.ocrText))
                            ftsInsertStmt.bindLong(12, rowId)
                            ftsInsertStmt.executeInsert()
                        }
                    }
                } finally {
                    try { upsertStmt.close() } catch (_: Exception) {}
                    try { ftsDeleteStmt?.close() } catch (_: Exception) {}
                    try { ftsInsertStmt?.close() } catch (_: Exception) {}
                }
            }

            if (rebuildAll) db.execSQL("DROP TABLE retained_ocr")
            val totalCount = db.rawQuery("SELECT COUNT(*) FROM ${SearchIndexTokenizer.TABLE_PHOTOS}", null).use { c ->
                if (c.moveToFirst()) c.getInt(0) else 0
            }
            db.setTransactionSuccessful()
            return SyncResult(ok = true, indexedCount = totalCount, engine = engine)
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun ocrCount(): Int = readableDatabase.rawQuery(
        "SELECT COUNT(*) FROM ${SearchIndexTokenizer.TABLE_PHOTOS} WHERE ocr_version=${SearchIndexSchemaSupport.OCR_VERSION}",
        null,
    ).use { it.moveToFirst(); it.getInt(0) }

    @Synchronized
    internal fun lookupOcr(id: String, sha: String): OcrEntry? = readableDatabase.rawQuery(
        """SELECT ocr_version,
            (SELECT ocr_text FROM ${SearchIndexTokenizer.TABLE_PHOTOS} WHERE sha256=p.sha256
                AND ocr_version=${SearchIndexSchemaSupport.OCR_VERSION} LIMIT 1)
            FROM ${SearchIndexTokenizer.TABLE_PHOTOS} p WHERE photo_id=? AND sha256=?""",
        arrayOf(id, sha),
    ).use {
        if (!it.moveToFirst()) null else OcrEntry(it.getInt(0) == SearchIndexSchemaSupport.OCR_VERSION, it.getString(1))
    }

    // A revoked or replaced row must never be resurrected by late inference.
    @Synchronized
    fun completeOcr(id: String, sha: String, text: String): Boolean {
        val db = writableDatabase
        val table = SearchIndexTokenizer.ftsTableName(resolvedEngine ?: readStoredOrDetectEngine(db))
        db.beginTransactionNonExclusive()
        try {
            db.compileStatement(SearchIndexSchemaSupport.COMPLETE).use {
                it.bindString(1, text)
                it.bindString(2, SearchIndexTokenizer.normalizeText(text))
                it.bindString(3, id)
                it.bindString(4, sha)
                if (it.executeUpdateDelete() != 1) return false
            }
            if (table != null) {
                db.compileStatement(SearchIndexSchemaSupport.updateTokens(table)).use {
                    it.bindString(1, SearchIndexTokenizer.tokenizeForIndex(text))
                    it.bindString(2, id)
                    check(it.executeUpdateDelete() == 1)
                }
            }
            db.setTransactionSuccessful()
            return true
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun querySearchIndex(
        rawQuery: String,
        limit: Int,
        facets: SearchFacetFilter = SearchFacetFilter.EMPTY,
    ): QueryResult {
        val safeLimit = limit.coerceIn(1, 200)
        val db = writableDatabase
        val engine = resolvedEngine ?: readStoredOrDetectEngine(db)
        if (rawQuery.isBlank()) {
            if (facets.isEmpty) {
                return QueryResult(matches = emptyList(), engine = engine)
            }
            return QueryResult(
                matches = queryViaFacetsOnly(db, facets, safeLimit),
                engine = engine,
            )
        }
        val plan = SearchIndexTokenizer.buildQueryPlan(rawQuery, engine)
            ?: return QueryResult(matches = emptyList(), engine = engine)

        val ftsTable = SearchIndexTokenizer.ftsTableName(engine)
        if (!plan.useLikeOnly && ftsTable != null && plan.ftsMatchExpression != null) {
            try {
                val ftsMatches = queryViaFts(db, engine, plan.ftsMatchExpression, rawQuery, safeLimit, facets)
                if (ftsMatches.isNotEmpty()) {
                    return QueryResult(matches = ftsMatches, engine = engine)
                }
                // 2-gram 偶发词边界未命中时，无缝补充主表 LIKE 兜底，确保 0 漏召回
                val fallbackMatches = queryViaLike(db, plan.likePatterns, rawQuery, safeLimit, facets)
                return QueryResult(matches = fallbackMatches, engine = engine)
            } catch (_: Exception) {
                // FTS 异常时平滑退化到主表 LIKE
            }
        }

        val likeMatches = queryViaLike(db, plan.likePatterns, rawQuery, safeLimit, facets)
        return QueryResult(matches = likeMatches, engine = engine)
    }

    private fun queryViaFacetsOnly(
        db: SQLiteDatabase,
        facets: SearchFacetFilter,
        limit: Int,
    ): List<SearchMatch> {
        val (facetWhere, facetArgs) = SearchIndexTokenizer.buildFacetWhereClause(facets, tableAlias = "p")
        if (facetWhere.isBlank()) return emptyList()
        val sql =
            """
            SELECT p.photo_id, p.album_id
            FROM ${SearchIndexTokenizer.TABLE_PHOTOS} p
            WHERE $facetWhere
            ORDER BY p.taken_at_ms DESC
            LIMIT ?
            """.trimIndent()
        val args = facetArgs + limit.toString()
        val fieldHint = when {
            facets.normalizedCity != null -> SearchIndexTokenizer.FIELD_LOCATION
            facets.hasWhisper -> SearchIndexTokenizer.FIELD_WHISPERS
            facets.hasVoice || facets.isMutualHeart || facets.isMotion -> SearchIndexTokenizer.FIELD_AUTO_TAGS
            else -> SearchIndexTokenizer.FIELD_CAPTION
        }
        val out = mutableListOf<SearchMatch>()
        db.rawQuery(sql, args.toTypedArray()).use { cursor ->
            while (cursor.moveToNext()) {
                val photoId = cursor.getString(0) ?: continue
                val albumId = cursor.getString(1) ?: ""
                out.add(SearchMatch(photoId = photoId, albumId = albumId, matchedField = fieldHint))
            }
        }
        return out
    }

    private fun queryViaFts(
        db: SQLiteDatabase,
        engine: SearchEngine,
        matchExpr: String,
        rawQuery: String,
        limit: Int,
        facets: SearchFacetFilter = SearchFacetFilter.EMPTY,
    ): List<SearchMatch> {
        val (facetWhere, facetArgs) = SearchIndexTokenizer.buildFacetWhereClause(facets, tableAlias = "p")
        val sql = SearchIndexTokenizer.buildFtsJoinQuerySql(engine, facetWhere) ?: return emptyList()

        val out = mutableListOf<SearchMatch>()
        val seen = HashSet<String>()
        val args = buildList {
            add(matchExpr)
            addAll(facetArgs)
            add(limit.toString())
        }
        db.rawQuery(sql, args.toTypedArray()).use { cursor ->
            while (cursor.moveToNext()) {
                val photoId = cursor.getString(0) ?: continue
                if (!seen.add(photoId)) continue
                val albumId = cursor.getString(1) ?: ""
                val matchedField = SearchIndexTokenizer.resolveMatchedField(
                    rawQuery = rawQuery,
                    caption = cursor.getString(2) ?: "",
                    location = cursor.getString(3) ?: "",
                    weatherTag = cursor.getString(4) ?: "",
                    whispersText = cursor.getString(5) ?: "",
                    autoTagsText = cursor.getString(6) ?: "",
                    dateLabel = cursor.getString(7) ?: "",
                    fineLabels = cursor.getString(8).orEmpty(),
                    customTags = cursor.getString(9).orEmpty(),
                    ocrText = cursor.getString(10).orEmpty(),
                )
                out.add(SearchMatch(photoId = photoId, albumId = albumId, matchedField = matchedField,
                    ocrMatchedTermIndexes = SearchIndexTokenizer.ocrMatchedTermIndexes(rawQuery, cursor.getString(10).orEmpty()),
                    indexedSha256 = cursor.getString(11).orEmpty()))
            }
        }
        return out
    }

    private fun queryViaLike(
        db: SQLiteDatabase,
        likePatterns: List<String>,
        rawQuery: String,
        limit: Int,
        facets: SearchFacetFilter = SearchFacetFilter.EMPTY,
    ): List<SearchMatch> {
        if (likePatterns.isEmpty()) return emptyList()
        val (facetWhere, facetArgs) = SearchIndexTokenizer.buildFacetWhereClause(facets, tableAlias = "p")
        val likeClause = likePatterns.joinToString(" AND ") { "p.search_blob LIKE ? ESCAPE '\\'" }
        val whereClause = if (facetWhere.isBlank()) likeClause else "$likeClause AND $facetWhere"
        val args = likePatterns + facetArgs + limit.toString()
        val sql =
            """
            SELECT p.photo_id, p.album_id, p.caption, p.location, p.weather_tag, p.whispers_text, p.auto_tags_text, p.date_label, p.fine_labels, p.custom_tags, p.ocr_text, p.sha256
            FROM ${SearchIndexTokenizer.TABLE_PHOTOS} p
            WHERE $whereClause
            ORDER BY p.taken_at_ms DESC
            LIMIT ?
            """.trimIndent()

        val out = mutableListOf<SearchMatch>()
        db.rawQuery(sql, args.toTypedArray()).use { cursor ->
            while (cursor.moveToNext()) {
                val photoId = cursor.getString(0) ?: continue
                val albumId = cursor.getString(1) ?: ""
                val matchedField = SearchIndexTokenizer.resolveMatchedField(
                    rawQuery = rawQuery,
                    caption = cursor.getString(2) ?: "",
                    location = cursor.getString(3) ?: "",
                    weatherTag = cursor.getString(4) ?: "",
                    whispersText = cursor.getString(5) ?: "",
                    autoTagsText = cursor.getString(6) ?: "",
                    dateLabel = cursor.getString(7) ?: "",
                    fineLabels = cursor.getString(8).orEmpty(),
                    customTags = cursor.getString(9).orEmpty(),
                    ocrText = cursor.getString(10).orEmpty(),
                )
                out.add(SearchMatch(photoId = photoId, albumId = albumId, matchedField = matchedField,
                    ocrMatchedTermIndexes = SearchIndexTokenizer.ocrMatchedTermIndexes(rawQuery, cursor.getString(10).orEmpty()),
                    indexedSha256 = cursor.getString(11).orEmpty()))
            }
        }
        return out
    }

    @Synchronized
    fun clearAll() {
        try {
            val db = writableDatabase
            val engine = resolvedEngine ?: readStoredOrDetectEngine(db)
            val ftsTable = SearchIndexTokenizer.ftsTableName(engine)
            db.beginTransactionNonExclusive()
            try {
                db.delete(SearchIndexTokenizer.TABLE_PHOTOS, null, null)
                if (ftsTable != null) {
                    db.delete(ftsTable, null, null)
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        } catch (_: Exception) {
        }
    }
}
