<#
.SYNOPSIS
    《与你同框》V10.0 全栈发布自动化门禁与单架构 arm64-v8a Release APK 构建/归档脚本。
.DESCRIPTION
    依次执行：
    1. 静态红线检查（零 package:flutter/material.dart、保留原 applicationId）+ flutter analyze
    2. 全量 flutter test
    3. Android Kotlin 编译 (:app:compileDebugKotlin)
    4. 全套原生 JVM 单元测试 (test\native_*.ps1)
    5. Debug + Release Merged AndroidManifest.xml 离线隐私合规审计
    6. 单架构 arm64-v8a Release APK 构建与包体汇报
    7. 自动探测 Android SDK dexdump.exe 实检 R8 Full Mode 防裁删关键类与 Manifest 声明类
    8. 按规范归档至 C:\Users\momo\Desktop\10.0\与你同框_V10.0_<摘要>_<YYYYMMDD_HHmm>.apk（不覆盖旧包）
#>
param(
    [string]$Summary = "全栈体验重塑完整版",
    [string]$ArchiveDir = "C:\Users\momo\Desktop\10.0",
    [int]$TestConcurrency = 4,
    [switch]$SkipFlutterAnalyze,
    [switch]$SkipFlutterTest,
    [switch]$SkipReleaseBuild,
    [switch]$NoArchive
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$androidDir = Join-Path $repoRoot 'android'

function Write-Stage($title) {
    Write-Host ""
    Write-Host "=================================================================" -ForegroundColor Cyan
    Write-Host "  [V10 GATE] $title" -ForegroundColor Cyan
    Write-Host "=================================================================" -ForegroundColor Cyan
}

function Resolve-FlutterBat {
    $preferred = 'D:\Android\Flutter\bin\flutter.bat'
    if (Test-Path $preferred) { return $preferred }
    $cmd = Get-Command flutter.bat -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $cmd2 = Get-Command flutter -ErrorAction SilentlyContinue
    if ($cmd2) { return $cmd2.Source }
    throw "未找到 flutter 可执行文件（已检查 $preferred 与 PATH）。"
}

function Resolve-AndroidSdkRoot {
    $candidates = @()
    $localProps = Join-Path $androidDir 'local.properties'
    if (Test-Path $localProps) {
        $lines = Get-Content -Encoding UTF8 $localProps
        foreach ($line in $lines) {
            if ($line -match '^\s*sdk\.dir\s*=\s*(.+)$') {
                $raw = $Matches[1].Trim()
                $unescaped = $raw -replace '\\\\', '\' -replace '\\:', ':'
                $candidates += $unescaped
            }
        }
    }
    if ($env:ANDROID_HOME) { $candidates += $env:ANDROID_HOME }
    if ($env:ANDROID_SDK_ROOT) { $candidates += $env:ANDROID_SDK_ROOT }
    $candidates += 'D:\Android\Sdk'
    $candidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk')
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path (Join-Path $dir 'build-tools'))) {
            return $dir
        }
    }
    return $null
}

function Resolve-DexDumpExe {
    $sdkRoot = Resolve-AndroidSdkRoot
    if (!$sdkRoot) { return $null }
    $buildToolsDir = Join-Path $sdkRoot 'build-tools'
    $found = Get-ChildItem -Path $buildToolsDir -Filter 'dexdump.exe' -Recurse -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Find-MergedManifest($variant) {
    $cap = $variant.Substring(0, 1).ToUpper() + $variant.Substring(1)
    $exactCandidates = @(
        (Join-Path $repoRoot "build\app\intermediates\merged_manifest\$variant\process${cap}MainManifest\AndroidManifest.xml"),
        (Join-Path $androidDir "app\build\intermediates\merged_manifest\$variant\process${cap}MainManifest\AndroidManifest.xml")
    )
    foreach ($p in $exactCandidates) {
        if (Test-Path $p) { return $p }
    }
    foreach ($folder in @('merged_manifest', 'merged_manifests')) {
        foreach ($baseRoot in @((Join-Path $repoRoot 'build\app\intermediates'), (Join-Path $androidDir 'app\build\intermediates'))) {
            $base = Join-Path $baseRoot "$folder\$variant"
            if (Test-Path $base) {
                $hit = Get-ChildItem -Path $base -Filter 'AndroidManifest.xml' -Recurse -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending |
                    Select-Object -First 1
                if ($hit) { return $hit.FullName }
            }
        }
    }
    return $null
}

function Assert-OfflinePrivacyManifest($manifestPath, $label) {
    if (!(Test-Path $manifestPath)) {
        throw "[$label] 未找到合并后的 AndroidManifest.xml: $manifestPath"
    }
    $raw = Get-Content -Raw -Encoding UTF8 $manifestPath
    $forbiddenTokens = @(
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.FOREGROUND_SERVICE',
        'com.google.android.datatransport',
        'ConstraintProxy$NetworkStateProxy',
        'SystemForegroundService'
    )
    foreach ($token in $forbiddenTokens) {
        if ($raw -match [regex]::Escape($token)) {
            throw "[$label] 违反离线隐私红线！合并 Manifest 中检测到禁止项: $token ($manifestPath)"
        }
    }
    if ($raw -notmatch 'android:allowBackup="false"') {
        throw "[$label] 违反安全红线！合并 Manifest 未包含 android:allowBackup=`"false`" ($manifestPath)"
    }
    if ($raw -notmatch 'package="com\.withyou\.couple_photo_prototype"') {
        throw "[$label] 违反老机兼容红线！package/applicationId 不为 com.withyou.couple_photo_prototype"
    }
    if ($raw -notmatch 'android:enableOnBackInvokedCallback="true"') {
        throw "[$label] 缺少 Android 14+ 预测性返回声明 android:enableOnBackInvokedCallback=`"true`""
    }
    Write-Host "  [PASS] $label Merged Manifest 离线隐私与兼容性审计通过: $manifestPath" -ForegroundColor Green
}

$flutterBat = Resolve-FlutterBat
$stopwatch = [Diagnostics.Stopwatch]::StartNew()

# -------------------------------------------------------------------------
# 1. 静态红线检查 + flutter analyze
# -------------------------------------------------------------------------
Write-Stage "1/7 静态红线检查与 flutter analyze"

$badMaterialImports = Get-ChildItem -Path (Join-Path $repoRoot 'lib') -Filter '*.dart' -Recurse |
    Select-String -Pattern 'package:flutter/material\.dart' -SimpleMatch
if ($badMaterialImports) {
    $badMaterialImports | ForEach-Object { Write-Host "  [FAIL] $($_.Path):$($_.LineNumber) -> $($_.Line.Trim())" -ForegroundColor Red }
    throw "检测到违规引入 package:flutter/material.dart，必须统一使用 package:material_ui/material_ui.dart"
}
Write-Host "  [PASS] lib/** 零 package:flutter/material.dart 引入" -ForegroundColor Green

$gradleText = Get-Content -Raw -Encoding UTF8 (Join-Path $androidDir 'app\build.gradle.kts')
if ($gradleText -notmatch 'applicationId\s*=\s*"com\.withyou\.couple_photo_prototype"') {
    throw "build.gradle.kts 中 applicationId 遭到篡改！"
}
Write-Host "  [PASS] applicationId = com.withyou.couple_photo_prototype 锁定校验通过" -ForegroundColor Green

if (!$SkipFlutterAnalyze) {
    Push-Location $repoRoot
    try {
        & $flutterBat analyze
        if ($LASTEXITCODE -ne 0) { throw "flutter analyze 失败 (exit=$LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
    Write-Host "  [PASS] flutter analyze 0 issue" -ForegroundColor Green
} else {
    Write-Host "  [SKIP] 已按参数跳过 flutter analyze" -ForegroundColor Yellow
}

# -------------------------------------------------------------------------
# 2. 全量 flutter test
# -------------------------------------------------------------------------
Write-Stage "2/7 全量 flutter test"
if (!$SkipFlutterTest) {
    $safeConcurrency = [Math]::Max(1, $TestConcurrency)
    Push-Location $repoRoot
    try {
        & $flutterBat test "--concurrency=$safeConcurrency"
        if ($LASTEXITCODE -ne 0) { throw "flutter test 失败 (exit=$LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
    Write-Host "  [PASS] 全量 flutter test 全部通过 (concurrency=$safeConcurrency)" -ForegroundColor Green
} else {
    Write-Host "  [SKIP] 已按参数跳过 flutter test" -ForegroundColor Yellow
}

# -------------------------------------------------------------------------
# 3. Android Kotlin 编译检查
# -------------------------------------------------------------------------
Write-Stage "3/7 Android Kotlin Debug 编译 (:app:compileDebugKotlin)"
Push-Location $androidDir
try {
    & .\gradlew.bat :app:compileDebugKotlin --no-daemon
    if ($LASTEXITCODE -ne 0) { throw ":app:compileDebugKotlin 编译失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}
Write-Host "  [PASS] :app:compileDebugKotlin 编译零错误" -ForegroundColor Green

# -------------------------------------------------------------------------
# 4. 全套原生 JVM 单元测试 (test\native_*.ps1)
# -------------------------------------------------------------------------
Write-Stage "4/7 全套原生 JVM 测试脚本 (test\native_*.ps1)"
$nativeScripts = Get-ChildItem -Path (Join-Path $repoRoot 'test') -Filter 'native_*.ps1' | Sort-Object Name
if ($nativeScripts.Count -eq 0) { throw "未发现任何 test\native_*.ps1 测试脚本" }
$nativePassed = 0
foreach ($script in $nativeScripts) {
    Write-Host "  -> 运行 $($script.Name) ..." -ForegroundColor Gray
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "原生测试脚本失败: $($script.Name) (exit=$LASTEXITCODE)"
    }
    $nativePassed++
}
Write-Host "  [PASS] 全部 $nativePassed 套原生 JVM 测试脚本 100% 通过" -ForegroundColor Green

# -------------------------------------------------------------------------
# 5. Debug + Release Merged AndroidManifest.xml 离线隐私合规审计
# -------------------------------------------------------------------------
Write-Stage "5/7 Debug + Release Merged AndroidManifest 离线隐私门禁"
Push-Location $androidDir
try {
    & .\gradlew.bat :app:processDebugMainManifest :app:processReleaseMainManifest --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "Manifest 合并任务失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}

$debugManifest = Find-MergedManifest 'debug'
$releaseManifest = Find-MergedManifest 'release'
Assert-OfflinePrivacyManifest $debugManifest 'Debug'
Assert-OfflinePrivacyManifest $releaseManifest 'Release'

if ($SkipReleaseBuild) {
    Write-Host ""
    Write-Host "=================================================================" -ForegroundColor Green
    Write-Host "  [V10 GATE PASSED (SkipReleaseBuild)] 耗时: $([math]::Round($stopwatch.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
    Write-Host "=================================================================" -ForegroundColor Green
    exit 0
}

# -------------------------------------------------------------------------
# 6. 单架构 arm64-v8a Release APK 构建
# -------------------------------------------------------------------------
Write-Stage "6/7 构建单架构 arm64-v8a Release APK"
Push-Location $repoRoot
try {
    & $flutterBat build apk --release --target-platform android-arm64 --split-per-abi
    if ($LASTEXITCODE -ne 0) { throw "arm64-v8a Release APK 构建失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}

$apkCandidates = @(
    (Join-Path $repoRoot 'build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'),
    (Join-Path $repoRoot 'build\app\outputs\apk\release\app-arm64-v8a-release.apk')
)
$releaseApk = $apkCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (!$releaseApk) {
    throw "未找到构建产物 app-arm64-v8a-release.apk"
}
$apkInfo = Get-Item $releaseApk
$apkMb = [math]::Round($apkInfo.Length / 1MB, 2)
Write-Host "  [PASS] 单架构 arm64-v8a Release APK 构建成功: $releaseApk ($apkMb MB / $($apkInfo.Length) bytes)" -ForegroundColor Green

# -------------------------------------------------------------------------
# 7. Android SDK dexdump.exe R8 Full Mode 防裁删实检 + 规范归档
# -------------------------------------------------------------------------
Write-Stage "7/7 dexdump.exe R8 Full Mode 防裁删实检与规范归档"

$dexdump = Resolve-DexDumpExe
if (!$dexdump) {
    throw "未能自动探测到 Android SDK dexdump.exe！请检查 android/local.properties 的 sdk.dir 或 ANDROID_HOME。"
}
Write-Host "  使用 dexdump: $dexdump" -ForegroundColor Gray

# 从 Release Merged Manifest 提取所有声明的组件类
[xml]$manifestXml = Get-Content -Raw -Encoding UTF8 $releaseManifest
$nsMgr = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
$nsMgr.AddNamespace('android', 'http://schemas.android.com/apk/res/android')
$manifestClasses = New-Object System.Collections.Generic.HashSet[string]
foreach ($tag in @('activity', 'receiver', 'service', 'provider')) {
    $nodes = $manifestXml.SelectNodes("//application/$tag")
    foreach ($node in $nodes) {
        $clsName = $node.GetAttribute('name', 'http://schemas.android.com/apk/res/android')
        if ($clsName) {
            if ($clsName.StartsWith('.')) {
                $clsName = "com.withyou.couple_photo_prototype$clsName"
            }
            [void]$manifestClasses.Add($clsName)
        }
    }
}

$dexTemp = Join-Path ([IO.Path]::GetTempPath()) ('v10-dexdump-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $dexTemp | Out-Null
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($releaseApk)
    try {
        $dexFiles = @()
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -match '^classes\d*\.dex$') {
                $dest = Join-Path $dexTemp $entry.Name
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
                $dexFiles += $dest
            }
        }
    } finally {
        $zip.Dispose()
    }
    if ($dexFiles.Count -eq 0) { throw "Release APK 内未发现任何 classes*.dex 文件！" }

    $classDescriptors = New-Object System.Collections.Generic.HashSet[string]
    $hasWorkDbInit = $false
    foreach ($dex in $dexFiles) {
        $dumpOut = & $dexdump $dex 2>$null
        if ($LASTEXITCODE -ne 0) { throw "dexdump 解析失败: $dex" }
        $inWorkDbImpl = $false
        foreach ($line in $dumpOut) {
            if ($line -match "Class descriptor\s*:\s*'([^']+)'") {
                $desc = $Matches[1]
                [void]$classDescriptors.Add($desc)
                $inWorkDbImpl = ($desc -eq 'Landroidx/work/impl/WorkDatabase_Impl;')
            } elseif ($inWorkDbImpl -and $line -match "name\s*:\s*'<init>'") {
                $hasWorkDbInit = $true
            }
        }
    }

    $requiredDescriptors = @(
        'Landroidx/room/RoomDatabase;',
        'Landroidx/work/impl/WorkDatabase_Impl;',
        'Landroidx/work/ListenableWorker;',
        'Landroidx/work/InputMerger;',
        'Landroidx/startup/Initializer;',
        'Lcom/withyou/couple_photo_prototype/MainActivity;',
        'Lcom/withyou/couple_photo_prototype/LibraryStateDb;',
        'Lcom/withyou/couple_photo_prototype/HapticCompositionEngine;',
        'Lcom/withyou/couple_photo_prototype/RitualReminderWorker;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget2x2Provider;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget4x2Provider;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget4x4Provider;',
        'Lcom/withyou/couple_photo_prototype/BootCompletedReceiver;'
    )
    foreach ($mc in $manifestClasses) {
        $desc = 'L' + ($mc -replace '\.', '/') + ';'
        if ($requiredDescriptors -notcontains $desc) {
            $requiredDescriptors += $desc
        }
    }

    $missing = @()
    foreach ($req in $requiredDescriptors) {
        if (!$classDescriptors.Contains($req)) {
            $missing += $req
        }
    }
    if ($missing.Count -gt 0) {
        throw "R8 Full Mode 实检失败！以下关键/Manifest 声明类缺失: $($missing -join ', ')"
    }
    if (!$hasWorkDbInit) {
        throw "R8 Full Mode 实检失败！WorkDatabase_Impl.<init>() 构造器被裁删！"
    }
    Write-Host "  [PASS] dexdump R8 Full Mode 实检通过：共扫描 $($dexFiles.Count) 个 dex、$($classDescriptors.Count) 个类，全部 $($requiredDescriptors.Count) 个关键与 Manifest 声明类及 WorkDatabase_Impl.<init>() 完整存活" -ForegroundColor Green
} finally {
    if (Test-Path $dexTemp) {
        Remove-Item -LiteralPath $dexTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 再次对构建后 Release Merged Manifest 复检
$releaseManifestAfter = Find-MergedManifest 'release'
if ($releaseManifestAfter) {
    Assert-OfflinePrivacyManifest $releaseManifestAfter 'Release(PostBuild)'
}

$archivedPath = $null
if (!$NoArchive) {
    if (!(Test-Path $ArchiveDir)) {
        New-Item -ItemType Directory -Path $ArchiveDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmm'
    $safeSummary = ($Summary -replace '[\\/:*?"<>|\s]+', '_').Trim('_')
    if ([string]::IsNullOrWhiteSpace($safeSummary)) { $safeSummary = '全栈体验重塑完整版' }
    $fileName = "与你同框_V10.0_${safeSummary}_${stamp}.apk"
    $destPath = Join-Path $ArchiveDir $fileName
    $suffix = 2
    while (Test-Path $destPath) {
        $destPath = Join-Path $ArchiveDir "与你同框_V10.0_${safeSummary}_${stamp}_${suffix}.apk"
        $suffix++
    }
    Copy-Item -LiteralPath $releaseApk -Destination $destPath
    $hash = (Get-FileHash -LiteralPath $destPath -Algorithm SHA256).Hash
    $archivedPath = $destPath
    Write-Host "  [PASS] 已归档至: $destPath" -ForegroundColor Green
    Write-Host "         体积: $apkMb MB ($($apkInfo.Length) bytes) | SHA-256: $hash" -ForegroundColor Green
} else {
    Write-Host "  [SKIP] 已按 -NoArchive 跳过桌面归档" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Green
Write-Host "  [V10 RELEASE GATE 100% PASSED]" -ForegroundColor Green
Write-Host "  APK 体积: $apkMb MB ($($apkInfo.Length) bytes)" -ForegroundColor Green
if ($archivedPath) {
    Write-Host "  归档路径: $archivedPath" -ForegroundColor Green
}
Write-Host "  总耗时  : $([math]::Round($stopwatch.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
Write-Host "=================================================================" -ForegroundColor Green
