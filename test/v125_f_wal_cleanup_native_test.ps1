$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LibraryStateDb.kt')
$start = $source.IndexOf('    fun clearAll() {')
$end = $source.IndexOf('    fun getEngineStats()', $start)
if ($start -lt 0 -or $end -lt 0) { throw 'WAL cleanup implementation not found' }
$cleanup = $source.Substring($start, $end - $start)
$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $dir = Join-Path $cache "$group/$name/$version"
    $jar = Get-ChildItem $dir -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
    if (!$jar) { throw "Missing cached $name $version" }
    return $jar.FullName
}
$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' '2.3.20'
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' '2.3.20'),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' '2.3.20'),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' '2.3.20'),
    (Find-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' '1.7.1'),
    (Find-Jar 'org.jetbrains' 'annotations' '13.0')
) -join ';'
$temp = Join-Path ([IO.Path]::GetTempPath()) ('withyou-wal-cleanup-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $prefix = @'
import java.io.Closeable
object LibraryStateWalSpec {
    const val DB_NAME = "wal"
    const val TABLE_DOCUMENTS = "documents"
}
class FakeCursor : Closeable { override fun close() {} }
class FakeDatabase {
    var failClear = false
    var deleted = false
    fun beginTransactionNonExclusive() { if (failClear) error("clear failed") }
    fun delete(table: String, where: String?, args: Array<String>?) { deleted = true }
    fun setTransactionSuccessful() {}
    fun endTransaction() {}
    fun rawQuery(sql: String, args: Array<String>?): FakeCursor = FakeCursor()
}
class FakeContext {
    var databaseExists = true
    var deleteSucceeds = false
    var throwOnDelete = false
    fun deleteDatabase(name: String): Boolean {
        if (throwOnDelete) error("delete failed")
        if (deleteSucceeds) databaseExists = false
        return deleteSucceeds
    }
    fun getDatabasePath(name: String): java.io.File = java.io.File("unused")
}
class Subject {
    val processLock = Any()
    val writableDatabase = FakeDatabase()
    val appContext = FakeContext()
    fun close() {}
'@
    $suffix = @'
}
fun main() {
    val healthy = Subject()
    healthy.clearAll()
    check(healthy.writableDatabase.deleted) { "Healthy WAL was not cleared" }
    val failed = Subject()
    failed.writableDatabase.failClear = true
    check(runCatching { failed.clearAll() }.isFailure) {
        "Clear and fallback deletion failed but cleanup reported success"
    }
    check(failed.appContext.databaseExists) { "Failed cleanup should preserve the database" }
    failed.appContext.deleteSucceeds = true
    check(runCatching { failed.clearAll() }.isSuccess && !failed.appContext.databaseExists) {
        "Cleanup must be retryable when fallback deletion succeeds"
    }
    val noDelete = Subject()
    noDelete.writableDatabase.failClear = true
    check(runCatching { noDelete.clearAll(false) }.isFailure) {
        "A disabled fallback must report the failed clear"
    }
    val deletionThrows = Subject()
    deletionThrows.writableDatabase.failClear = true
    deletionThrows.appContext.throwOnDelete = true
    check(runCatching { deletionThrows.clearAll() }.isFailure) {
        "A deletion exception must not report success"
    }
    println("WAL cleanup failure and retry checks passed")
}
'@
    $kt = Join-Path $temp 'WalCleanupTest.kt'
    [IO.File]::WriteAllText($kt, $prefix + "`n" + $cleanup + "`n" + $suffix, [Text.UTF8Encoding]::new($false))
    $classes = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $classes $kt
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }
    & java -cp "$classes;$stdlib" WalCleanupTestKt
    if ($LASTEXITCODE -ne 0) { throw 'WAL cleanup checks failed' }
} finally {
    $resolvedTemp = [IO.Path]::GetFullPath($temp)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (!$resolvedTemp.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Refusing to remove a directory outside the temporary directory'
    }
    Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
}
