package com.withyou.couple_photo_prototype

import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchEngine
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.TABLE_PHOTOS

internal object SearchIndexSchemaSupport {
    const val OCR_VERSION = 1

    // SQLiteOpenHelper wraps the upgrade in one transaction. Reuse v3 token streams.
    fun upgradeV3(engine: SearchEngine): List<String> = buildList {
        for (column in listOf("fine_labels", "custom_tags", "ocr_text")) {
            add("ALTER TABLE $TABLE_PHOTOS ADD COLUMN $column TEXT NOT NULL DEFAULT ''")
        }
        add("ALTER TABLE $TABLE_PHOTOS ADD COLUMN ocr_version INTEGER NOT NULL DEFAULT 0")
        addAll(SearchIndexTokenizer.createPrimaryIndexesSql())
        val table = SearchIndexTokenizer.ftsTableName(engine) ?: return@buildList
        add("CREATE TEMP TABLE old_tokens AS SELECT * FROM $table")
        add("DROP TABLE $table")
        add(requireNotNull(SearchIndexTokenizer.createFtsTableSql(engine)))
        add("INSERT INTO $table(rowid, photo_id, album_id, caption_tokens, location_tokens, " +
            "weather_tokens, whispers_tokens, auto_tags_tokens, date_tokens, fine_labels_tokens, " +
            "custom_tags_tokens, ocr_tokens) SELECT p.rowid, t.*, '', '', '' FROM old_tokens t " +
            "INNER JOIN $TABLE_PHOTOS p ON p.photo_id=t.photo_id")
        add("DROP TABLE old_tokens")
    }

    const val COMPLETE = "UPDATE $TABLE_PHOTOS SET ocr_text=?, ocr_version=$OCR_VERSION, " +
        "search_blob=trim(search_blob || ' ' || ?) WHERE photo_id=? AND sha256=? AND ocr_version=0"

    fun updateTokens(table: String) = "UPDATE $table SET ocr_tokens=? WHERE photo_id=?2 " +
        "AND rowid=(SELECT rowid FROM $TABLE_PHOTOS WHERE photo_id=?2)"

    const val CACHED = "SELECT ocr_text FROM $TABLE_PHOTOS WHERE photo_id=? AND sha256=? " +
        "AND ocr_version=$OCR_VERSION"
}
