$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'
$vaultSource = (Get-Content -Raw -Encoding UTF8 (Join-Path $kotlinDir 'VaultSecurityController.kt')).Replace("`r`n", "`n")
$backupSource = (Get-Content -Raw -Encoding UTF8 (Join-Path $kotlinDir 'BackupArchiveController.kt')).Replace("`r`n", "`n")
function Extract-Source($source, $startText, $endText) {
    $start = $source.IndexOf($startText)
    $end = $source.IndexOf($endText, $start)
    if ($start -lt 0 -or $end -lt 0) { throw "Production method not found: $startText" }
    return $source.Substring($start, $end - $start)
}
$commitMethod = Extract-Source $vaultSource '    fun commitPrefs(editor: Any)' '    fun elapsedRealtimeMs()'
$markMethod = Extract-Source $vaultSource '        fun markCrossDeviceMigrationPending(context: Context)' "    }`n`n    private class VideoPlayerSession"
$uiMethod = Extract-Source $vaultSource '    fun onVaultReplacedByBackupRestore()' '    /**'
$reflectMethod = Extract-Source $backupSource '    private fun invokeContextHookReflectively(' '    private fun postResult('
function Extract-VaultCallback($source, $anchor) {
    $start = $source.IndexOf($anchor)
    if ($start -lt 0) { throw "Restore callback anchor not found: $anchor" }
    $callback = Extract-Source $source.Substring($start) 'onVaultReplaced = {' 'onInvalidateStateWal = {'
    return $callback.Trim().Replace('onVaultReplaced = {', 'val action: () -> Unit = {').TrimEnd(',')
}
$migrationCallback = Extract-VaultCallback $backupSource 'replaceLocalVault = true,'
$backupCallback = Extract-VaultCallback $backupSource 'replaceLocalVault = replaceLocalVault,'
$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $jar = Get-ChildItem (Join-Path $cache "$group/$name/$version") -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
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
$temp = Join-Path ([IO.Path]::GetTempPath()) ('withyou-restore-hook-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stub = @'
package android.content

open class Context {
    companion object { const val MODE_PRIVATE = 0 }
    open val applicationContext: Context get() = this
    val prefs = FakePreferences()
    fun getSharedPreferences(name: String, mode: Int) = prefs
}
class FakePreferences {
    var failCommit = false
    var throwCommit = false
    var persisted = false
    var applied = false
    fun edit() = FakeEditor(this)
}
class FakeEditor(private val prefs: FakePreferences) {
    fun putBoolean(key: String, value: Boolean): FakeEditor = this
    fun putString(key: String, value: String?): FakeEditor = this
    fun commit(): Boolean {
        if (prefs.throwCommit) error("commit failed")
        if (prefs.failCommit) return false
        prefs.persisted = true
        return true
    }
    fun apply() { prefs.applied = true }
}
'@
    $prefix = @'
package checks
import android.content.Context

private object VaultAndroidCompat {
'@
    $middle = @'
}
class VaultMarker {
    companion object {
        private const val PREFS_NAME = "test"
        private const val PREF_HEADER_BOUND = "bound"
        private const val PREF_MIGRATION_PENDING = "pending"
        private const val PREF_LOCKOUT_MONO_DEADLINE_MS = "deadline"
        private const val PREF_LOCKOUT_BOOT_COUNT = "boot"
'@
    $between = @'
    }
}
class Activity : Context()
class RestoreHookSubject(val activity: Activity) {
    var locked = false
    fun onVaultReplaced() { locked = true }
    fun invoke(name: String, method: String) = invokeContextHookReflectively(name, method)
'@
    $callbacks = "`nfun migrationCallback() {`n$migrationCallback`naction()`n}`nfun backupCallback() {`n$backupCallback`naction()`n}`n"
    $uiPrefix = @'
}
class VaultUi {
    var cleared = false
    var backgrounded = false
    var cachedStatusSnapshot: String? = "stale"
    fun clearInMemoryKeyAndLock() { cleared = true }
    fun onAppBackgrounded() { backgrounded = true }
'@
    $tests = @'
}
class GoodHook {
    companion object {
        var called = false
        @JvmStatic fun run(context: Context) { called = true }
    }
}
class ThrowingHook {
    companion object { @JvmStatic fun run(context: Context) { error("hook failed") } }
}
fun main() {
    var failures = 0
    fun expect(label: String, ok: Boolean) {
        println("${if (ok) "PASS" else "FAIL"} $label")
        if (!ok) failures++
    }
    val good = Activity()
    VaultMarker.markCrossDeviceMigrationPending(good)
    expect("successful migration marker is committed", good.prefs.persisted)
    val failed = Activity()
    failed.prefs.failCommit = true
    val result = runCatching { VaultMarker.markCrossDeviceMigrationPending(failed) }
    expect("failed commit must propagate without claiming durable success", result.isFailure && !failed.prefs.persisted)
    val thrown = Activity()
    thrown.prefs.throwCommit = true
    val thrownResult = runCatching { VaultMarker.markCrossDeviceMigrationPending(thrown) }
    expect("a commit exception must not become an asynchronous success", thrownResult.isFailure && !thrown.prefs.persisted)
    val hook = RestoreHookSubject(Activity())
    hook.invoke("checks.GoodHook", "run")
    expect("existing static hook is invoked", GoodHook.called)
    expect("a throwing reflected hook must report failure", runCatching { hook.invoke("checks.ThrowingHook", "run") }.isFailure)
    expect("a missing reflected method must report failure", runCatching { hook.invoke("checks.GoodHook", "missing") }.isFailure)
    expect("a missing reflected class must report failure", runCatching { hook.invoke("checks.MissingHook", "run") }.isFailure)
    val migration = RestoreHookSubject(Activity())
    expect("migration locks the previous vault even if marker notification fails",
        runCatching { migration.migrationCallback() }.isFailure && migration.locked)
    val backup = RestoreHookSubject(Activity())
    expect("backup locks the previous vault even if marker notification fails",
        runCatching { backup.backupCallback() }.isFailure && backup.locked)
    val ui = VaultUi()
    ui.onVaultReplacedByBackupRestore()
    expect("main-thread vault notification locks without another marker write",
        ui.cleared && ui.backgrounded && ui.cachedStatusSnapshot == null)
    if (failures > 0) error("$failures restore-hook assertions failed")
}
'@
    $stubFile = Join-Path $temp 'StubContent.kt'
    $testFile = Join-Path $temp 'RestoreHookTest.kt'
    [IO.File]::WriteAllText($stubFile, $stub, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($testFile, $prefix + "`n" + $commitMethod + "`n" + $middle + "`n" + $markMethod + "`n" + $between + "`n" + $reflectMethod + $callbacks + "`n" + $uiPrefix + "`n" + $uiMethod + "`n" + $tests, [Text.UTF8Encoding]::new($false))
    $classes = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $classes $stubFile $testFile
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }
    & java -cp "$classes;$stdlib" checks.RestoreHookTestKt
    if ($LASTEXITCODE -ne 0) { throw 'Restore hook checks failed' }
} finally {
    $resolvedTemp = [IO.Path]::GetFullPath($temp)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (!$resolvedTemp.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Refusing to remove a directory outside the temporary directory'
    }
    Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
}
