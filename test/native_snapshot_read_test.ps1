$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MainActivity.kt')
$specSource = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LibraryStateDb.kt')
$spec = [regex]::Match($specSource, '(?ms)^object LibraryStateWalSpec \{.*?^\}').Value
if (!$spec) { throw 'Snapshot spec not found' }
$start = $source.IndexOf('    private fun isValidJsonObject')
$end = $source.IndexOf('    private fun sanitizeStorageFileName', $start)
if ($start -lt 0 -or $end -lt 0) { throw 'Snapshot reader not found' }
$reader = $spec + [Environment]::NewLine + $source.Substring($start, $end - $start)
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
$temp = Join-Path ([IO.Path]::GetTempPath()) ('snapshot-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $harness = @'
import java.io.*
import java.security.MessageDigest
import java.nio.charset.StandardCharsets

object ErrorClassifier {
    const val CODE_IO_ERROR = "io_error"
    const val CODE_CORRUPT_STATE = "corrupt_state"
    fun classify(error: Throwable, fallback: String) = fallback
}


// The production validation uses Android JSONObject; these controlled fixtures
// only need an object and an incomplete object to exercise the read flow.
class JSONObject(raw: String) {
    init { require(raw.trim() == "{}") }
}
object SnapshotTest {
'@ + "`n" + $reader + @'
    @JvmStatic fun main(args: Array<String>) {
        val dir = File(args[0])
        val primary = File(dir, "primary")
        val backup = File(dir, "backup")
        fun checkRead(label: String, expected: String?, error: Boolean) {
            val actual = readStateWithBackup(primary, backup)
            check(actual.content == expected && actual.hasError == error) {
                "$label: expected ($expected, $error), got $actual"
            }
        }
        checkRead("both absent", null, false)
        backup.writeText("{")
        checkRead("missing primary, corrupt backup", null, true)
        backup.delete()
        backup.mkdir()
        checkRead("missing primary, unreadable backup", null, true)
        backup.delete()
        backup.writeText("{}")
        checkRead("missing primary, healthy backup", "{}", false)
        primary.writeText("{")
        checkRead("corrupt primary, healthy backup", "{}", false)
        primary.writeText("{}")
        backup.writeText("{")
        checkRead("healthy primary, corrupt backup", "{}", false)
        primary.writeText("{")
        checkRead("both corrupt", "{", false)
        primary.writeText("")
        checkRead("empty primary, corrupt backup", "", false)
        primary.delete()
        primary.mkdir()
        checkRead("unreadable primary, corrupt backup", null, true)
        backup.writeText("{}")
        checkRead("unreadable primary, healthy backup", "{}", false)
        println("Snapshot read matrix passed")
    }
}
'@
    $kt = Join-Path $temp 'SnapshotTest.kt'
    [IO.File]::WriteAllText($kt, $harness)
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d (Join-Path $temp 'classes') $kt
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }
    & java -cp ((Join-Path $temp 'classes') + ';' + $stdlib) SnapshotTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'Snapshot matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
