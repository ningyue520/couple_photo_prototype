package com.withyou.couple_photo_prototype

import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchDocumentInput
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchEngine
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.TABLE_PHOTOS
import java.sql.DriverManager
import org.junit.Assert.*
import org.junit.Test

class LibrarySearchIndexV4Test {
    @Test fun fts5() = verify(SearchEngine.FTS5)
    @Test fun fts4() = verify(SearchEngine.FTS4)
    @Test fun plain() = verify(SearchEngine.PLAIN)

    private fun verify(engine: SearchEngine) {
        val tokenizer = SearchIndexTokenizer
        val table = tokenizer.ftsTableName(engine)
        DriverManager.getConnection("jdbc:sqlite::memory:").use { db ->
            db.autoCommit = false
            val sql = db.createStatement()
            // Start from the exact v3 layout, including non-indexed identity columns.
            val v3 = tokenizer.createPrimaryTableSql().substringBefore(",\n    fine_labels") + ")"
            sql.execute(v3)
            sql.execute("INSERT INTO $TABLE_PHOTOS(photo_id,album_id,caption,sha256,search_blob) " +
                "VALUES ('p','a','old','sha','old')")
            if (table != null) {
                val old = requireNotNull(tokenizer.createFtsTableSql(engine)).lines()
                    .filterNot { it.trim() in setOf("fine_labels_tokens,", "custom_tags_tokens,", "ocr_tokens,") }
                sql.execute(old.joinToString("\n"))
                sql.execute("INSERT INTO $table VALUES ('p','a','old','','','','','')")
            }
            SearchIndexSchemaSupport.upgradeV3(engine).forEach { sql.execute(it) }
            db.commit()
            fun hits(term: String): Int {
                val plan = requireNotNull(tokenizer.buildQueryPlan(term, engine))
                val query = tokenizer.buildFtsJoinQuerySql(engine)
                    ?: "SELECT photo_id FROM $TABLE_PHOTOS WHERE search_blob LIKE ? LIMIT ?"
                return db.prepareStatement(query).use { stmt ->
                    stmt.setString(1, if (table == null) plan.likePatterns.single() else requireNotNull(plan.ftsMatchExpression))
                    stmt.setInt(2, 20)
                    stmt.executeQuery().use { rows ->
                        var n = 0
                        while (rows.next()) {
                            assertEquals("p", rows.getString(1))
                            n++
                        }
                        n
                    }
                }
            }
            assertEquals(1, hits("old"))
            val doc = SearchDocumentInput("p", "a", "", 0, "old", "", "", "", "", 0, "sha", "",
                fineLabels = "日落 晚霞", customTags = "初次约会")
            db.prepareStatement("UPDATE $TABLE_PHOTOS SET fine_labels=?, custom_tags=?, search_blob=?").use {
                it.setString(1, doc.fineLabels)
                it.setString(2, doc.customTags)
                it.setString(3, tokenizer.buildSearchBlob(doc))
                it.executeUpdate()
            }
            if (table != null) {
                db.prepareStatement("UPDATE $table SET fine_labels_tokens=?,custom_tags_tokens=?").use {
                    it.setString(1, tokenizer.tokenizeForIndexWithPinyin(doc.fineLabels))
                    it.setString(2, tokenizer.tokenizeForIndexWithPinyin(doc.customTags))
                    it.executeUpdate()
                }
            }
            val text = "北京南站 G1234 Ticket"
            fun complete(hash: String) = db.prepareStatement(SearchIndexSchemaSupport.COMPLETE).use {
                it.setString(1, text)
                it.setString(2, tokenizer.normalizeText(text))
                it.setString(3, "p")
                it.setString(4, hash)
                it.executeUpdate()
            }
            assertEquals(0, complete("stale"))
            assertEquals(1, complete("sha"))
            assertEquals(0, complete("sha"))
            if (table != null) {
                db.prepareStatement(SearchIndexSchemaSupport.updateTokens(table)).use {
                    it.setString(1, tokenizer.tokenizeForIndex(text))
                    it.setString(2, "p")
                    assertEquals(1, it.executeUpdate())
                }
            }
            db.commit()
            val cases = mapOf("晚霞" to "fineTags", "初次约会" to "customTags",
                "南站" to "ocrText", "G1234" to "ocrText", "ticket" to "ocrText")
            for ((query, field) in cases) {
                assertEquals(query, 1, hits(query))
                assertEquals(field, tokenizer.resolveMatchedField(query, "", "", "", "", "", "",
                    doc.fineLabels, doc.customTags, text))
                assertTrue(tokenizer.buildSearchBlob(doc.copy(ocrText = text)).contains(query.lowercase()))
            }
            sql.execute("DELETE FROM $TABLE_PHOTOS WHERE photo_id='p'")
            if (table != null) sql.execute("DELETE FROM $table WHERE photo_id='p'")
            db.commit()
            assertEquals(0, complete("sha"))
            assertFalse(sql.executeQuery("SELECT ocr_text,custom_tags FROM $TABLE_PHOTOS").next())
            if (table != null) assertFalse(sql.executeQuery("SELECT ocr_tokens,custom_tags_tokens FROM $table").next())
            cases.keys.forEach { assertEquals(0, hits(it)) }
        }
    }
}
