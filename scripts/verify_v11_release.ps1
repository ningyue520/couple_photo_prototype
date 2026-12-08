<#
.SYNOPSIS
    《与你同框》V11.8「平板全屏桌面电子时钟相册 · 双人共生」全栈发布与安全红队 7 关自动化门禁脚本。
.DESCRIPTION
    依次执行 7 关全栈发布门禁：
    关口 1：静态红线扫描（零 package:flutter/material.dart import/export、零新增裸 MaterialPageRoute / showSnackBar /
            shrinkWrap: true / Directory.systemTemp / 业务裸 showModalBottomSheet、锁定原 applicationId、
            解析完整 pubspec.yaml version: <name>+<code>、校验 server_blueprint/ 全部 6 文件完整）+ flutter analyze --no-pub
    关口 2：全量 flutter test（支持 -SkipTests 与 -TestConcurrency）
    关口 3：Android Kotlin 编译 (:app:compileDebugKotlin，Windows 无增量缓存稳定参数)
    关口 4：自动发现并串跑全部 test\native_*.ps1 原生 JVM 测试脚本（校验含 V11 新增原生测试）
    关口 5：同步/校验 android/local.properties 版本号与 pubspec.yaml 一致（-CheckOnly 仅校验不写回，防降级）
            + Debug & Release Merged AndroidManifest.xml V11.8 新一代零信任隐私与版本防降级门禁
            （严格权限白名单覆盖 uses-permission 与 uses-permission-sdk-23：允许 V11 拍板的
            INTERNET/ACCESS_NETWORK_STATE/ACCESS_WIFI_STATE/CHANGE_WIFI_MULTICAST_STATE，
            硬拒 FOREGROUND_SERVICE 及未授权敏感权限，硬验证 versionName/versionCode、allowBackup=false /
            usesCleartextTraffic=false / enableOnBackInvokedCallback=true / 零遥测广告组件）
    关口 6：单架构 arm64-v8a Release APK 构建（启用 -Pobfuscate=true 与 -Psplit-debug-info）+ 包体净增量校验（基线 51,683,624 bytes / 49.29 MB，净增量 <= +1.5 MB）
            + Android SDK dexdump.exe 实检 R8 Full Mode 防裁删（含 Room/WorkManager/<init>()V、CameraX/MLKit/Startup
            Manifest <meta-data> 声明类、Companion 反射入口与 V11 新增原生类）
    关口 7：复制归档至 C:\Users\momo\Desktop\11.0\与你同框_V11.8_<StageSummary>_<YYYYMMDD_HHmm>.apk（不覆盖旧包）
            并打印 SHA-256 与体积报告。
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\verify_v11_release.ps1 -StageSummary "V11.8全栈终审版"
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\verify_v11_release.ps1 -SkipBuild -SkipTests -CheckOnly
#>
[CmdletBinding()]
param(
    [Alias('Summary')]
    [string]$StageSummary = '双人实时共管完整版',
    [string]$ArchiveDir = 'C:\Users\momo\Desktop\11.0',
    [int]$TestConcurrency = 4,
    [long]$V10BaselineBytes = 51683624,
    [long]$MaxNetIncreaseBytes = 1572864,
    [switch]$CheckOnly,
    [switch]$SkipAnalyze,
    [switch]$SkipTests,
    [switch]$SkipNativeTests,
    [switch]$SkipBuild,
    [switch]$NoArchive
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$androidDir = Join-Path $repoRoot 'android'
$script:GateVersionLabel = 'V11.8'

$kotlinStableGradleArgs = @(
    '--no-daemon',
    '-Pkotlin.incremental=false',
    '-Dkotlin.compiler.execution.strategy=in-process'
)

function Write-GateHeader {
    param([string]$Title)
    Write-Host ''
    Write-Host '========================================================================' -ForegroundColor Cyan
    Write-Host "  [$($script:GateVersionLabel) GATE] $Title" -ForegroundColor Cyan
    Write-Host '========================================================================' -ForegroundColor Cyan
}

function Write-GatePass {
    param([string]$Message)
    Write-Host "  [PASS] $Message" -ForegroundColor Green
}

function Write-GateSkip {
    param([string]$Message)
    Write-Host "  [SKIP] $Message" -ForegroundColor Yellow
}

function Resolve-FlutterBat {
    $preferred = 'D:\Android\Flutter\bin\flutter.bat'
    if (Test-Path -LiteralPath $preferred) { return $preferred }
    $cmd = Get-Command flutter.bat -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $cmd2 = Get-Command flutter -ErrorAction SilentlyContinue
    if ($cmd2) { return $cmd2.Source }
    throw "未找到 flutter 可执行文件（已检查 $preferred 与 PATH）。"
}

function Resolve-AndroidSdkRoot {
    $candidates = @()
    $localProps = Join-Path $androidDir 'local.properties'
    if (Test-Path -LiteralPath $localProps) {
        $lines = Get-Content -Encoding UTF8 -LiteralPath $localProps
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
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk')
    }
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'build-tools'))) {
            return $dir
        }
    }
    return $null
}

function Resolve-DexDumpExe {
    $sdkRoot = Resolve-AndroidSdkRoot
    if (-not $sdkRoot) { return $null }
    $buildToolsDir = Join-Path $sdkRoot 'build-tools'
    $found = Get-ChildItem -Path $buildToolsDir -Filter 'dexdump.exe' -Recurse -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Sync-AndroidLocalPropertiesVersion {
    param(
        [string]$LocalPropertiesPath,
        [string]$ExpectedVersionName,
        [int]$ExpectedVersionCode,
        [switch]$CheckOnly,
        [switch]$QuietIfSynced
    )
    if (-not (Test-Path -LiteralPath $LocalPropertiesPath)) {
        throw "未找到 $LocalPropertiesPath，无法校验或同步 flutter.versionName / flutter.versionCode"
    }

    $rawText = [System.IO.File]::ReadAllText($LocalPropertiesPath, [System.Text.Encoding]::UTF8)
    $eol = if ($rawText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $endsWithNewline = $rawText.EndsWith("`n")
    $normalized = $rawText -replace "`r`n", "`n"
    if ($endsWithNewline -and $normalized.Length -gt 0) {
        $normalized = $normalized.Substring(0, $normalized.Length - 1)
    }
    $lines = if ($normalized.Length -eq 0) { @() } else { $normalized.Split("`n") }

    $currentVersionName = $null
    $currentVersionCode = $null
    $updatedLines = New-Object System.Collections.Generic.List[string]
    $seenVersionName = $false
    $seenVersionCode = $false

    foreach ($line in $lines) {
        if ($line -match '^\s*flutter\.versionName\s*=\s*(.*)$') {
            $currentVersionName = $Matches[1].Trim()
            if (-not $seenVersionName) {
                $updatedLines.Add("flutter.versionName=$ExpectedVersionName")
                $seenVersionName = $true
            }
            continue
        }
        if ($line -match '^\s*flutter\.versionCode\s*=\s*(.*)$') {
            $currentVersionCode = $Matches[1].Trim()
            if (-not $seenVersionCode) {
                $updatedLines.Add("flutter.versionCode=$ExpectedVersionCode")
                $seenVersionCode = $true
            }
            continue
        }
        $updatedLines.Add($line)
    }

    if (-not $seenVersionName) {
        $updatedLines.Add("flutter.versionName=$ExpectedVersionName")
    }
    if (-not $seenVersionCode) {
        $updatedLines.Add("flutter.versionCode=$ExpectedVersionCode")
    }

    $expectedCodeText = "$ExpectedVersionCode"
    $isSynced = ($currentVersionName -eq $ExpectedVersionName) -and ($currentVersionCode -eq $expectedCodeText)
    if ($isSynced) {
        if (-not $QuietIfSynced) {
            Write-GatePass "android/local.properties 版本号与 pubspec.yaml 一致 (versionName=$ExpectedVersionName, versionCode=$ExpectedVersionCode)"
        }
        return
    }

    $actualDesc = "flutter.versionName='$currentVersionName', flutter.versionCode='$currentVersionCode'"
    $expectedDesc = "flutter.versionName='$ExpectedVersionName', flutter.versionCode='$ExpectedVersionCode'"
    if ($CheckOnly) {
        throw "android/local.properties 版本号与 pubspec.yaml 不一致（实测: $actualDesc；期望: $expectedDesc）！已触发 -CheckOnly 防降级阻断（严防实机 INSTALL_FAILED_VERSION_DOWNGRADE）。修复命令：powershell -ExecutionPolicy Bypass -File scripts\verify_v11_release.ps1 -SkipAnalyze -SkipTests -SkipNativeTests -SkipBuild"
    }

    $newContent = [string]::Join($eol, $updatedLines)
    if ($endsWithNewline) {
        $newContent += $eol
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($LocalPropertiesPath, $newContent, $utf8NoBom)
    Write-Host "  [SYNC] 已自动同步 android/local.properties：$actualDesc -> $expectedDesc" -ForegroundColor Yellow
    Write-GatePass "android/local.properties 已与 pubspec.yaml 同步完成 (versionName=$ExpectedVersionName, versionCode=$ExpectedVersionCode)"
}

function Remove-DartComments {
    param([string]$SourceText)
    # 状态机安全剥离 Dart 单行注释与嵌套多行块注释（/* /* ... */ */），
    # 完整保护普通字符串（'...' / "..." / '''...''' / """..."""）及 Raw String（r'...' / r"..." / r'''...''' / r"""..."""），
    # 同时保留所有换行符以确保行号精确，并在退出顶层块注释时补空格以防相邻 token 粘连绕过。
    $sb = New-Object System.Text.StringBuilder($SourceText.Length)
    $len = $SourceText.Length
    $i = 0
    $inSingle = $false
    $inDouble = $false
    $inTripleSingle = $false
    $inTripleDouble = $false
    $inRawSingle = $false
    $inRawDouble = $false
    $inRawTripleSingle = $false
    $inRawTripleDouble = $false
    $inLineComment = $false
    $blockCommentDepth = 0
    while ($i -lt $len) {
        $ch = $SourceText[$i]
        $next = if ($i + 1 -lt $len) { $SourceText[$i + 1] } else { [char]0 }
        $next2 = if ($i + 2 -lt $len) { $SourceText[$i + 2] } else { [char]0 }
        $next3 = if ($i + 3 -lt $len) { $SourceText[$i + 3] } else { [char]0 }

        if ($inLineComment) {
            if ($ch -eq "`n") {
                $inLineComment = $false
                [void]$sb.Append($ch)
            }
            $i++
            continue
        }
        if ($blockCommentDepth -gt 0) {
            if ($ch -eq '/' -and $next -eq '*') {
                $blockCommentDepth++
                $i += 2
            } elseif ($ch -eq '*' -and $next -eq '/') {
                $blockCommentDepth--
                if ($blockCommentDepth -eq 0) {
                    [void]$sb.Append(' ')
                }
                $i += 2
            } else {
                if ($ch -eq "`n") { [void]$sb.Append($ch) }
                $i++
            }
            continue
        }
        if ($inRawTripleSingle) {
            if ($ch -eq "'" -and $next -eq "'" -and $next2 -eq "'") {
                [void]$sb.Append("'''")
                $inRawTripleSingle = $false
                $i += 3
                continue
            }
            [void]$sb.Append($ch)
            $i++
            continue
        }
        if ($inRawTripleDouble) {
            if ($ch -eq '"' -and $next -eq '"' -and $next2 -eq '"') {
                [void]$sb.Append('"""')
                $inRawTripleDouble = $false
                $i += 3
                continue
            }
            [void]$sb.Append($ch)
            $i++
            continue
        }
        if ($inRawSingle) {
            [void]$sb.Append($ch)
            if ($ch -eq "'" -or $ch -eq "`n") { $inRawSingle = $false }
            $i++
            continue
        }
        if ($inRawDouble) {
            [void]$sb.Append($ch)
            if ($ch -eq '"' -or $ch -eq "`n") { $inRawDouble = $false }
            $i++
            continue
        }
        if ($inTripleSingle) {
            [void]$sb.Append($ch)
            if ($ch -eq '\' -and $i + 1 -lt $len) {
                [void]$sb.Append($next)
                $i += 2
                continue
            }
            if ($ch -eq "'" -and $next -eq "'" -and $next2 -eq "'") {
                [void]$sb.Append("''")
                $inTripleSingle = $false
                $i += 3
                continue
            }
            $i++
            continue
        }
        if ($inTripleDouble) {
            [void]$sb.Append($ch)
            if ($ch -eq '\' -and $i + 1 -lt $len) {
                [void]$sb.Append($next)
                $i += 2
                continue
            }
            if ($ch -eq '"' -and $next -eq '"' -and $next2 -eq '"') {
                [void]$sb.Append('""')
                $inTripleDouble = $false
                $i += 3
                continue
            }
            $i++
            continue
        }
        if ($inSingle) {
            [void]$sb.Append($ch)
            if ($ch -eq '\' -and $i + 1 -lt $len) {
                [void]$sb.Append($next)
                $i += 2
                continue
            }
            if ($ch -eq "'" -or $ch -eq "`n") { $inSingle = $false }
            $i++
            continue
        }
        if ($inDouble) {
            [void]$sb.Append($ch)
            if ($ch -eq '\' -and $i + 1 -lt $len) {
                [void]$sb.Append($next)
                $i += 2
                continue
            }
            if ($ch -eq '"' -or $ch -eq "`n") { $inDouble = $false }
            $i++
            continue
        }

        if ($ch -eq '/' -and $next -eq '/') {
            $inLineComment = $true
            $i += 2
            continue
        }
        if ($ch -eq '/' -and $next -eq '*') {
            $blockCommentDepth = 1
            $i += 2
            continue
        }
        if ($ch -eq 'r' -and ($next -eq "'" -or $next -eq '"')) {
            $prevIsIdent = $false
            if ($i -gt 0) {
                $prev = $SourceText[$i - 1]
                $prevIsIdent = [char]::IsLetterOrDigit($prev) -or $prev -eq '_' -or $prev -eq '$'
            }
            if (-not $prevIsIdent) {
                if ($next -eq "'" -and $next2 -eq "'" -and $next3 -eq "'") {
                    $inRawTripleSingle = $true
                    [void]$sb.Append("r'''")
                    $i += 4
                    continue
                }
                if ($next -eq '"' -and $next2 -eq '"' -and $next3 -eq '"') {
                    $inRawTripleDouble = $true
                    [void]$sb.Append('r"""')
                    $i += 4
                    continue
                }
                if ($next -eq "'") {
                    $inRawSingle = $true
                    [void]$sb.Append("r'")
                    $i += 2
                    continue
                }
                if ($next -eq '"') {
                    $inRawDouble = $true
                    [void]$sb.Append('r"')
                    $i += 2
                    continue
                }
            }
        }
        if ($ch -eq "'" -and $next -eq "'" -and $next2 -eq "'") {
            $inTripleSingle = $true
            [void]$sb.Append("'''")
            $i += 3
            continue
        }
        if ($ch -eq '"' -and $next -eq '"' -and $next2 -eq '"') {
            $inTripleDouble = $true
            [void]$sb.Append('"""')
            $i += 3
            continue
        }
        if ($ch -eq "'") {
            $inSingle = $true
            [void]$sb.Append($ch)
            $i++
            continue
        }
        if ($ch -eq '"') {
            $inDouble = $true
            [void]$sb.Append($ch)
            $i++
            continue
        }
        [void]$sb.Append($ch)
        $i++
    }
    return $sb.ToString()
}

function Find-MergedManifest {
    param([string]$Variant)
    $cap = $Variant.Substring(0, 1).ToUpper() + $Variant.Substring(1)
    $exactCandidates = @(
        (Join-Path $repoRoot "build\app\intermediates\merged_manifest\$Variant\process${cap}MainManifest\AndroidManifest.xml"),
        (Join-Path $androidDir "app\build\intermediates\merged_manifest\$Variant\process${cap}MainManifest\AndroidManifest.xml")
    )
    foreach ($p in $exactCandidates) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    foreach ($folder in @('merged_manifest', 'merged_manifests')) {
        foreach ($baseRoot in @((Join-Path $repoRoot 'build\app\intermediates'), (Join-Path $androidDir 'app\build\intermediates'))) {
            $base = Join-Path $baseRoot "$folder\$Variant"
            if (Test-Path -LiteralPath $base) {
                $hit = Get-ChildItem -Path $base -Filter 'AndroidManifest.xml' -Recurse -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending |
                    Select-Object -First 1
                if ($hit) { return $hit.FullName }
            }
        }
    }
    return $null
}

function Assert-V11ZeroTrustManifest {
    param(
        [string]$ManifestPath,
        [string]$Label,
        [string]$ExpectedVersionName,
        [int]$ExpectedVersionCode = 0
    )
    if (-not $ManifestPath -or -not (Test-Path -LiteralPath $ManifestPath)) {
        throw "[$Label] 未找到合并后的 AndroidManifest.xml: $ManifestPath"
    }

    $raw = Get-Content -Raw -Encoding UTF8 -LiteralPath $ManifestPath
    [xml]$doc = $raw
    $nsMgr = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $nsMgr.AddNamespace('android', 'http://schemas.android.com/apk/res/android')

    # 1. 硬验证包名、版本号（防降级）与安全属性
    $pkgAttr = $doc.manifest.GetAttribute('package')
    if ($pkgAttr -ne 'com.withyou.couple_photo_prototype') {
        throw "[$Label] 违反老机兼容红线！package 不为 com.withyou.couple_photo_prototype (实测: $pkgAttr)"
    }
    $manifestVersionName = $doc.manifest.GetAttribute('versionName', 'http://schemas.android.com/apk/res/android')
    $manifestVersionCodeRaw = $doc.manifest.GetAttribute('versionCode', 'http://schemas.android.com/apk/res/android')
    if (-not [string]::IsNullOrWhiteSpace($ExpectedVersionName)) {
        if ($manifestVersionName -ne $ExpectedVersionName) {
            throw "[$Label] 版本号门禁拦截！Merged Manifest android:versionName='$manifestVersionName'，与 pubspec.yaml 期望值 '$ExpectedVersionName' 不一致 ($ManifestPath)"
        }
    }
    if ($ExpectedVersionCode -gt 0) {
        $manifestVersionCode = 0
        if (-not [int]::TryParse($manifestVersionCodeRaw, [ref]$manifestVersionCode)) {
            throw "[$Label] 版本号门禁拦截！Merged Manifest 缺少有效整数 android:versionCode (实测: '$manifestVersionCodeRaw') ($ManifestPath)"
        }
        # Flutter Gradle Plugin (FlutterPlugin.kt: splitApkVersionCode) 在 -Psplit-per-abi=true 时：
        # versionCode = ABI_VERSION[abi] * 1000 + baseVersionCode (arm32:+1000, arm64:+2000, x86:+3000, x86_64:+4000)
        $validAbiOffsets = @(0, 1000, 2000, 3000, 4000)
        $versionCodeDelta = $manifestVersionCode - $ExpectedVersionCode
        if ($manifestVersionCode -lt $ExpectedVersionCode -or ($validAbiOffsets -notcontains $versionCodeDelta)) {
            throw "[$Label] 防降级门禁拦截！Merged Manifest android:versionCode=$manifestVersionCode，与 pubspec.yaml 基线 $ExpectedVersionCode 不匹配（允许 ABI 偏移 +0/+1000/+2000/+3000/+4000，严防 INSTALL_FAILED_VERSION_DOWNGRADE）($ManifestPath)"
        }
    }
    $appNode = $doc.SelectSingleNode('//application')
    if (-not $appNode) {
        throw "[$Label] Merged Manifest 缺少 <application> 节点"
    }
    $allowBackup = $appNode.GetAttribute('allowBackup', 'http://schemas.android.com/apk/res/android')
    if ($allowBackup -ne 'false') {
        throw "[$Label] 违反隐私红线！android:allowBackup 必须为 false (实测: $allowBackup)"
    }
    $fullBackup = $appNode.GetAttribute('fullBackupContent', 'http://schemas.android.com/apk/res/android')
    if ($fullBackup -ne 'false') {
        throw "[$Label] 违反隐私红线！android:fullBackupContent 必须为 false (实测: $fullBackup)"
    }
    $dataExtraction = $appNode.GetAttribute('dataExtractionRules', 'http://schemas.android.com/apk/res/android')
    if ([string]::IsNullOrWhiteSpace($dataExtraction)) {
        throw "[$Label] 违反隐私红线！缺少 android:dataExtractionRules 声明"
    }
    $usesCleartext = $appNode.GetAttribute('usesCleartextTraffic', 'http://schemas.android.com/apk/res/android')
    if ($usesCleartext -ne 'false') {
        throw "[$Label] 违反传输安全红线！android:usesCleartextTraffic 必须为 false (实测: $usesCleartext)"
    }
    $backInvoked = $appNode.GetAttribute('enableOnBackInvokedCallback', 'http://schemas.android.com/apk/res/android')
    if ($backInvoked -ne 'true') {
        throw "[$Label] 缺少 Android 14+ 预测性返回声明 android:enableOnBackInvokedCallback=`"true`""
    }

    # 2. V11 新一代零信任权限白名单（任何白名单之外的权限均阻断发布）
    $allowedPermissions = New-Object System.Collections.Generic.HashSet[string]
    @(
        'android.permission.VIBRATE',
        'android.permission.USE_BIOMETRIC',
        'android.permission.USE_FINGERPRINT',
        'android.permission.CAMERA',
        'android.permission.READ_MEDIA_IMAGES',
        'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
        'android.permission.READ_EXTERNAL_STORAGE',
        'android.permission.WRITE_EXTERNAL_STORAGE',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.RECEIVE_BOOT_COMPLETED',
        'android.permission.RECORD_AUDIO',
        'android.permission.WAKE_LOCK',
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.ACCESS_WIFI_STATE',
        'android.permission.CHANGE_WIFI_MULTICAST_STATE',
        'com.withyou.couple_photo_prototype.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
    ) | ForEach-Object { [void]$allowedPermissions.Add($_) }

    $requiredV11NetPermissions = @(
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.ACCESS_WIFI_STATE',
        'android.permission.CHANGE_WIFI_MULTICAST_STATE'
    )

    $declaredPermissions = New-Object System.Collections.Generic.HashSet[string]
    $permNodes = $doc.SelectNodes('//uses-permission | //uses-permission-sdk-23')
    foreach ($node in $permNodes) {
        $permName = $node.GetAttribute('name', 'http://schemas.android.com/apk/res/android')
        if ([string]::IsNullOrWhiteSpace($permName)) { continue }
        [void]$declaredPermissions.Add($permName)
        if ($permName -like '*FOREGROUND_SERVICE*') {
            throw "[$Label] 违反零前台服务红线！检测到禁止权限: $permName ($ManifestPath)"
        }
        if (-not $allowedPermissions.Contains($permName)) {
            throw "[$Label] 违反 V11 权限白名单红线！检测到未授权权限: $permName ($ManifestPath)"
        }
    }
    foreach ($reqPerm in $requiredV11NetPermissions) {
        if (-not $declaredPermissions.Contains($reqPerm)) {
            throw "[$Label] 缺少 V11 双人同步按需声明权限: $reqPerm ($ManifestPath)"
        }
    }

    # 3. 零第三方遥测 / 广告 / Analytics / WorkManager 网络监听与前台服务组件
    $forbiddenTokens = @(
        'android.permission.FOREGROUND_SERVICE',
        'com.google.android.datatransport',
        'ConstraintProxy$NetworkStateProxy',
        'SystemForegroundService',
        'com.google.firebase.analytics',
        'com.google.android.gms.measurement',
        'com.google.android.gms.ads',
        'com.google.android.gms.permission.AD_ID',
        'com.umeng.',
        'com.tencent.bugly',
        'io.sentry.'
    )
    foreach ($token in $forbiddenTokens) {
        if ($raw -match [regex]::Escape($token)) {
            throw "[$Label] 违反零遥测/零前台服务红线！Merged Manifest 中检测到禁止组件或权限: $token ($ManifestPath)"
        }
    }

    Write-GatePass "$Label Merged Manifest $($script:GateVersionLabel) 零信任隐私与版本防降级审计通过（versionName=$manifestVersionName, versionCode=$manifestVersionCodeRaw，共 $($declaredPermissions.Count) 项白名单权限，零 FOREGROUND_SERVICE/遥测/广告）: $ManifestPath"
}

$flutterBat = Resolve-FlutterBat
$stopwatch = [Diagnostics.Stopwatch]::StartNew()

# =========================================================================
# 关口 1：静态红线扫描 + server_blueprint 完整性 + flutter analyze --no-pub
# =========================================================================
Write-GateHeader '关口 1/7：静态红线扫描、server_blueprint 校验与 flutter analyze'

# 1.1 严禁引入或重导出 package:flutter/material.dart（先剥离 Dart 注释，再检查 lib/** 与 test/** 真实 import/export）
$materialImportPattern = '\b(?:import|export)\s+[''"]package:flutter/material\.dart[''"]'
$dartScanDirs = @((Join-Path $repoRoot 'lib'), (Join-Path $repoRoot 'test'))
$materialViolations = New-Object System.Collections.Generic.List[string]
foreach ($scanDir in $dartScanDirs) {
    if (Test-Path -LiteralPath $scanDir) {
        $dartFiles = Get-ChildItem -Path $scanDir -Filter '*.dart' -Recurse
        foreach ($dartFile in $dartFiles) {
            $rawContent = Get-Content -Raw -Encoding UTF8 -LiteralPath $dartFile.FullName
            if ([string]::IsNullOrEmpty($rawContent)) { continue }
            if ($rawContent.IndexOf('package:flutter/material.dart', [System.StringComparison]::Ordinal) -lt 0) { continue }
            $cleanContent = Remove-DartComments -SourceText $rawContent
            $regexHits = [regex]::Matches($cleanContent, $materialImportPattern)
            if ($regexHits.Count -gt 0) {
                $rawLines = $rawContent -split '\r?\n'
                foreach ($m in $regexHits) {
                    $lineNo = ($cleanContent.Substring(0, $m.Index) -split "`n").Count
                    $linePreview = if ($lineNo -ge 1 -and $lineNo -le $rawLines.Count) { $rawLines[$lineNo - 1].Trim() } else { $m.Value }
                    $materialViolations.Add("$($dartFile.FullName):$lineNo -> $linePreview")
                }
            }
        }
    }
}
if ($materialViolations.Count -gt 0) {
    foreach ($v in $materialViolations) {
        Write-Host "  [FAIL] $v" -ForegroundColor Red
    }
    throw '检测到违规 import/export package:flutter/material.dart，必须统一使用 package:material_ui/material_ui.dart'
}
Write-GatePass 'lib/** 与 test/** 零 package:flutter/material.dart 引入/重导出（已去注释防逃逸扫描）'

# 1.2 严禁在 lib/** 业务代码（去除注释后）使用裸 MaterialPageRoute / showSnackBar / shrinkWrap: true / Directory.systemTemp / 业务裸 showModalBottomSheet
$bannedCodePatterns = @(
    @{ Name = '裸 MaterialPageRoute'; Pattern = '\bMaterialPageRoute\b'; ExcludeFiles = @() },
    @{ Name = '裸 showSnackBar'; Pattern = '\bshowSnackBar\s*\('; ExcludeFiles = @() },
    @{ Name = 'shrinkWrap: true'; Pattern = '\bshrinkWrap\s*:\s*true\b'; ExcludeFiles = @() },
    @{ Name = 'Directory.systemTemp'; Pattern = '\bDirectory\.systemTemp\b'; ExcludeFiles = @() },
    @{ Name = '业务裸 showModalBottomSheet'; Pattern = '\bshowModalBottomSheet\s*(?:<(?:[^<>]|<[^<>]*>)*>)?\s*\('; ExcludeFiles = @('lib\widgets\gallery_modal_sheet.dart') }
)
$codeRuleViolations = New-Object System.Collections.Generic.List[string]
$libDartFiles = Get-ChildItem -Path (Join-Path $repoRoot 'lib') -Filter '*.dart' -Recurse
foreach ($file in $libDartFiles) {
    $rawContent = Get-Content -Raw -Encoding UTF8 -LiteralPath $file.FullName
    if ([string]::IsNullOrEmpty($rawContent)) { continue }
    $cleanContent = Remove-DartComments -SourceText $rawContent
    $relPath = $file.FullName.Substring($repoRoot.Length).TrimStart('\')
    foreach ($rule in $bannedCodePatterns) {
        if ($rule.ExcludeFiles -contains $relPath) { continue }
        if ($cleanContent -match $rule.Pattern) {
            $codeRuleViolations.Add("$relPath 命中禁止项 [$($rule.Name)]")
        }
    }
}
if ($codeRuleViolations.Count -gt 0) {
    foreach ($msg in $codeRuleViolations) {
        Write-Host "  [FAIL] $msg" -ForegroundColor Red
    }
    throw "静态代码红线检查失败（共 $($codeRuleViolations.Count) 项违规），请统一使用 GalleryPageRoute / GlassToast / Sliver 懒加载 / showGalleryModalSheet / 沙盒缓存目录"
}
Write-GatePass 'lib/** 零裸 MaterialPageRoute / showSnackBar / shrinkWrap: true / Directory.systemTemp / 业务裸 showModalBottomSheet'

# 1.3 校验 applicationId 锁定与 V11.x 完整版本号 (versionName+versionCode)
$gradleFile = Join-Path $androidDir 'app\build.gradle.kts'
$gradleText = Get-Content -Raw -Encoding UTF8 -LiteralPath $gradleFile
if ($gradleText -notmatch 'applicationId\s*=\s*"com\.withyou\.couple_photo_prototype"') {
    throw 'build.gradle.kts 中 applicationId 遭到篡改，必须锁定 com.withyou.couple_photo_prototype'
}
$pubspecText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $repoRoot 'pubspec.yaml')
if ($pubspecText -notmatch '(?m)^[ \t]*version:[ \t]*((11\.\d+)\.\d+(?:-[0-9A-Za-z.-]+)?)\+(\d+)[ \t]*(?:#[^\r\n]*)?\r?$') {
    throw 'pubspec.yaml 版本号不符合 V11.x 规范（期望 version: 11.x.y+build）'
}
$expectedVersionName = $Matches[1]
$appMajorMinor = $Matches[2]
$expectedVersionCode = [int]$Matches[3]
$script:GateVersionLabel = "V$appMajorMinor"
Write-GatePass "applicationId = com.withyou.couple_photo_prototype 与 pubspec 版本 $expectedVersionName+$expectedVersionCode (V${appMajorMinor}) 校验通过"

# 1.4 校验 server_blueprint/ 全部 6 个文件完整存在且非空
$requiredBlueprintFiles = @(
    'server_blueprint\README.md',
    'server_blueprint\openapi.yaml',
    'server_blueprint\cloudflare_worker\wrangler.toml',
    'server_blueprint\cloudflare_worker\package.json',
    'server_blueprint\cloudflare_worker\tsconfig.json',
    'server_blueprint\cloudflare_worker\src\index.ts'
)
foreach ($relFile in $requiredBlueprintFiles) {
    $fullPath = Join-Path $repoRoot $relFile
    if (-not (Test-Path -LiteralPath $fullPath)) {
        throw "上云预备包缺失必需文件: $relFile"
    }
    $item = Get-Item -LiteralPath $fullPath
    if ($item.Length -lt 64) {
        throw "上云预备包文件内容异常过短: $relFile ($($item.Length) bytes)"
    }
}
Write-GatePass "server_blueprint/ 全部 $($requiredBlueprintFiles.Count) 个上云预备包文件完整性校验通过"

# 1.5 flutter analyze --no-pub
if (-not $SkipAnalyze) {
    Push-Location $repoRoot
    try {
        & $flutterBat analyze --no-pub
        if ($LASTEXITCODE -ne 0) { throw "flutter analyze --no-pub 失败 (exit=$LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
    Write-GatePass 'flutter analyze --no-pub 零错误零警告'
} else {
    Write-GateSkip '已按 -SkipAnalyze 跳过 flutter analyze'
}

# =========================================================================
# 关口 2：全量 flutter test
# =========================================================================
Write-GateHeader '关口 2/7：全量 flutter test'
if (-not $SkipTests) {
    $safeConcurrency = [Math]::Max(1, $TestConcurrency)
    Push-Location $repoRoot
    try {
        & $flutterBat test --no-pub "--concurrency=$safeConcurrency"
        if ($LASTEXITCODE -ne 0) { throw "全量 flutter test 失败 (exit=$LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
    Write-GatePass "全量 flutter test 100% 通过 (concurrency=$safeConcurrency)"
} else {
    Write-GateSkip '已按 -SkipTests 跳过全量 flutter test'
}

# =========================================================================
# 关口 3：Android Kotlin 编译 (:app:compileDebugKotlin)
# =========================================================================
Write-GateHeader '关口 3/7：Android Kotlin Debug 编译 (:app:compileDebugKotlin)'
Push-Location $androidDir
try {
    & .\gradlew.bat :app:compileDebugKotlin @kotlinStableGradleArgs
    if ($LASTEXITCODE -ne 0) { throw ":app:compileDebugKotlin 编译失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}
Write-GatePass ':app:compileDebugKotlin 编译零报错'

# =========================================================================
# 关口 4：自动发现并串跑全部 test\native_*.ps1 原生 JVM 测试脚本
# =========================================================================
Write-GateHeader '关口 4/7：全套原生 JVM 测试脚本 (test\native_*.ps1)'
if (-not $SkipNativeTests) {
    $nativeScripts = Get-ChildItem -Path (Join-Path $repoRoot 'test') -Filter 'native_*.ps1' | Sort-Object Name
    if ($nativeScripts.Count -eq 0) {
        throw '未发现任何 test\native_*.ps1 测试脚本'
    }
    $scriptNames = $nativeScripts | ForEach-Object { $_.Name }
    foreach ($requiredNative in @('native_v11_transport_test.ps1', 'native_v11_core_test.ps1')) {
        if ($scriptNames -notcontains $requiredNative) {
            throw "缺少 V11 必需原生测试脚本: test\$requiredNative"
        }
    }
    $nativePassed = 0
    foreach ($script in $nativeScripts) {
        Write-Host "  -> 运行 $($script.Name) ..." -ForegroundColor Gray
        & powershell -NoProfile -ExecutionPolicy Bypass -File $script.FullName
        if ($LASTEXITCODE -ne 0) {
            throw "原生测试脚本失败: $($script.Name) (exit=$LASTEXITCODE)"
        }
        $nativePassed++
    }
    Write-GatePass "全部 $nativePassed 套原生 JVM 测试脚本 100% 通过"
} else {
    Write-GateSkip '已按 -SkipNativeTests 跳过原生 JVM 测试脚本'
}

# =========================================================================
# 关口 5：版本号同步 + Debug & Release Merged AndroidManifest 零信任隐私与防降级门禁
# =========================================================================
Write-GateHeader "关口 5/7：版本号同步与 Debug & Release Merged AndroidManifest $($script:GateVersionLabel) 零信任门禁"

$localPropsPath = Join-Path $androidDir 'local.properties'
Sync-AndroidLocalPropertiesVersion `
    -LocalPropertiesPath $localPropsPath `
    -ExpectedVersionName $expectedVersionName `
    -ExpectedVersionCode $expectedVersionCode `
    -CheckOnly:$CheckOnly

Push-Location $androidDir
try {
    & .\gradlew.bat :app:processDebugMainManifest :app:processReleaseMainManifest @kotlinStableGradleArgs
    if ($LASTEXITCODE -ne 0) { throw "Manifest 合并任务失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}

$debugManifest = Find-MergedManifest -Variant 'debug'
$releaseManifest = Find-MergedManifest -Variant 'release'
Assert-V11ZeroTrustManifest -ManifestPath $debugManifest -Label 'Debug' -ExpectedVersionName $expectedVersionName -ExpectedVersionCode $expectedVersionCode
Assert-V11ZeroTrustManifest -ManifestPath $releaseManifest -Label 'Release' -ExpectedVersionName $expectedVersionName -ExpectedVersionCode $expectedVersionCode

if ($SkipBuild) {
    Write-Host ''
    Write-Host '========================================================================' -ForegroundColor Green
    Write-Host "  [$($script:GateVersionLabel) GATE 1-5 PASSED (SkipBuild)] 总耗时: $([math]::Round($stopwatch.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
    Write-Host '========================================================================' -ForegroundColor Green
    exit 0
}

# =========================================================================
# 关口 6：单架构 arm64-v8a Release APK 构建 + 包体净增量校验 + dexdump 实检
# =========================================================================
Write-GateHeader '关口 6/7：arm64-v8a Release APK 构建、包体净增量校验与 dexdump 实检'

Sync-AndroidLocalPropertiesVersion `
    -LocalPropertiesPath $localPropsPath `
    -ExpectedVersionName $expectedVersionName `
    -ExpectedVersionCode $expectedVersionCode `
    -CheckOnly:$CheckOnly `
    -QuietIfSynced

$symbolsDir = Join-Path $repoRoot 'build\app\outputs\symbols'
New-Item -ItemType Directory -Force -Path $symbolsDir | Out-Null

Push-Location $androidDir
try {
    & .\gradlew.bat assembleRelease @kotlinStableGradleArgs `
        '-Psplit-per-abi=true' `
        '-Ptarget-platform=android-arm64' `
        '-Ptarget=lib/main.dart' `
        '-Ptree-shake-icons=true' `
        '-Pobfuscate=true' `
        "-Psplit-debug-info=$symbolsDir"
    if ($LASTEXITCODE -ne 0) { throw "arm64-v8a Release APK 构建失败 (exit=$LASTEXITCODE)" }
} finally {
    Pop-Location
}

$apkCandidates = @(
    (Join-Path $repoRoot 'build\app\outputs\apk\release\app-arm64-v8a-release.apk'),
    (Join-Path $repoRoot 'build\app\outputs\flutter-apk\app-arm64-v8a-release.apk'),
    (Join-Path $androidDir 'app\build\outputs\apk\release\app-arm64-v8a-release.apk')
)
$releaseApk = $apkCandidates | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object { (Get-Item -LiteralPath $_).LastWriteTimeUtc } -Descending | Select-Object -First 1
if (-not $releaseApk) {
    throw '未找到构建产物 app-arm64-v8a-release.apk'
}

$apkInfo = Get-Item -LiteralPath $releaseApk
$apkBytes = [long]$apkInfo.Length
$apkMb = [math]::Round($apkBytes / 1MB, 2)
$baselineMb = [math]::Round($V10BaselineBytes / 1MB, 2)
$deltaBytes = $apkBytes - $V10BaselineBytes
$deltaMb = [math]::Round($deltaBytes / 1MB, 3)
$maxDeltaMb = [math]::Round($MaxNetIncreaseBytes / 1MB, 2)
$deltaSign = if ($deltaBytes -ge 0) { '+' } else { '' }

Write-Host "  APK 路径  : $releaseApk" -ForegroundColor Gray
Write-Host "  V10 基线  : $baselineMb MB ($V10BaselineBytes bytes)" -ForegroundColor Gray
Write-Host "  $($script:GateVersionLabel) 实测 : $apkMb MB ($apkBytes bytes)" -ForegroundColor Gray
Write-Host "  净增量    : ${deltaSign}${deltaMb} MB (${deltaSign}${deltaBytes} bytes，红线上限 +${maxDeltaMb} MB)" -ForegroundColor Gray

if ($deltaBytes -gt $MaxNetIncreaseBytes) {
    throw "违反包体红线！$($script:GateVersionLabel) arm64-v8a Release APK 净增量 ${deltaSign}${deltaMb} MB (${deltaBytes} bytes) 超过上限 +${maxDeltaMb} MB ($MaxNetIncreaseBytes bytes)"
}
Write-GatePass "单架构 arm64-v8a Release APK 构建与包体红线校验通过 ($apkMb MB / ${deltaSign}${deltaMb} MB)"

# 构建后再次复检 Release Merged Manifest（含 versionName/versionCode 防降级校验）
$releaseManifestPost = Find-MergedManifest -Variant 'release'
if ($releaseManifestPost) {
    Assert-V11ZeroTrustManifest -ManifestPath $releaseManifestPost -Label 'Release(PostBuild)' -ExpectedVersionName $expectedVersionName -ExpectedVersionCode $expectedVersionCode
    $releaseManifest = $releaseManifestPost
}

# dexdump.exe 实检 classes*.dex
$dexdump = Resolve-DexDumpExe
if (-not $dexdump) {
    throw '未能自动探测到 Android SDK dexdump.exe！请检查 android/local.properties 的 sdk.dir 或 ANDROID_HOME。'
}
Write-Host "  使用 dexdump: $dexdump" -ForegroundColor Gray

[xml]$manifestXml = Get-Content -Raw -Encoding UTF8 -LiteralPath $releaseManifest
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
        # 采集 androidx.startup.InitializationProvider 下声明的 Startup Initializers
        if ($tag -eq 'provider' -and $clsName -eq 'androidx.startup.InitializationProvider') {
            $metaNodes = $node.SelectNodes('meta-data')
            foreach ($mn in $metaNodes) {
                $val = $mn.GetAttribute('value', 'http://schemas.android.com/apk/res/android')
                $initName = $mn.GetAttribute('name', 'http://schemas.android.com/apk/res/android')
                if ($val -eq 'androidx.startup' -and -not [string]::IsNullOrWhiteSpace($initName)) {
                    [void]$manifestClasses.Add($initName)
                }
            }
        }
        # 采集 androidx.camera.core.impl.MetadataHolderService 下声明的 CameraX 配置 Provider 类
        if ($tag -eq 'service' -and $clsName -eq 'androidx.camera.core.impl.MetadataHolderService') {
            $metaNodes = $node.SelectNodes('meta-data')
            foreach ($mn in $metaNodes) {
                $val = $mn.GetAttribute('value', 'http://schemas.android.com/apk/res/android')
                if (-not [string]::IsNullOrWhiteSpace($val) -and $val -match '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_$]*)+$') {
                    [void]$manifestClasses.Add($val)
                }
            }
        }
        # 采集 com.google.mlkit.common.internal.MlKitComponentDiscoveryService 下声明的 MLKit Registrar 类
        if ($tag -eq 'service' -and $clsName -eq 'com.google.mlkit.common.internal.MlKitComponentDiscoveryService') {
            $metaNodes = $node.SelectNodes('meta-data')
            foreach ($mn in $metaNodes) {
                $val = $mn.GetAttribute('value', 'http://schemas.android.com/apk/res/android')
                $metaName = $mn.GetAttribute('name', 'http://schemas.android.com/apk/res/android')
                if ($val -eq 'com.google.firebase.components.ComponentRegistrar' -and -not [string]::IsNullOrWhiteSpace($metaName)) {
                    $registrarName = $metaName -replace '^com\.google\.firebase\.components:', ''
                    if (-not [string]::IsNullOrWhiteSpace($registrarName)) {
                        [void]$manifestClasses.Add($registrarName)
                    }
                }
            }
        }
    }
}

$dexTemp = Join-Path ([IO.Path]::GetTempPath()) ('v11-dexdump-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $dexTemp | Out-Null
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($releaseApk)
    $dexFiles = @()
    try {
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
    if ($dexFiles.Count -eq 0) {
        throw 'Release APK 内未发现任何 classes*.dex 文件！'
    }

    $classDescriptors = New-Object System.Collections.Generic.HashSet[string]
    $hasWorkDbInit = $false
    foreach ($dex in $dexFiles) {
        $dumpOut = & $dexdump $dex 2>$null
        if ($LASTEXITCODE -ne 0) { throw "dexdump 解析失败: $dex" }
        $inWorkDbImpl = $false
        $expectWorkDbInitType = $false
        foreach ($line in $dumpOut) {
            if ($line -match "Class descriptor\s*:\s*'([^']+)'") {
                $desc = $Matches[1]
                [void]$classDescriptors.Add($desc)
                $inWorkDbImpl = ($desc -eq 'Landroidx/work/impl/WorkDatabase_Impl;')
                $expectWorkDbInitType = $false
            } elseif ($inWorkDbImpl) {
                if ($line -match "^\s*name\s*:\s*'([^']+)'") {
                    $expectWorkDbInitType = ($Matches[1] -eq '<init>')
                } elseif ($expectWorkDbInitType -and $line -match "^\s*type\s*:\s*'([^']+)'") {
                    if ($Matches[1] -eq '()V') {
                        $hasWorkDbInit = $true
                    }
                    $expectWorkDbInitType = $false
                } elseif ($line -match '^\s*#\d+\s*:' -or $line -match '^\s*(Static|Instance) fields\b' -or $line -match '^\s*(Direct|Virtual) methods\b') {
                    $expectWorkDbInitType = $false
                }
            }
        }
    }

    $requiredDescriptors = New-Object System.Collections.Generic.List[string]
    @(
        'Landroidx/room/RoomDatabase;',
        'Landroidx/work/impl/WorkDatabase;',
        'Landroidx/work/impl/WorkDatabase_Impl;',
        'Landroidx/work/ListenableWorker;',
        'Landroidx/work/InputMerger;',
        'Landroidx/startup/Initializer;',
        'Landroidx/camera/camera2/Camera2Config$DefaultProvider;',
        'Lcom/withyou/couple_photo_prototype/MainActivity;',
        'Lcom/withyou/couple_photo_prototype/VaultSecurityController$Companion;',
        'Lcom/withyou/couple_photo_prototype/LibraryStateDb;',
        'Lcom/withyou/couple_photo_prototype/LibraryStateDb$Companion;',
        'Lcom/withyou/couple_photo_prototype/HapticCompositionEngine;',
        'Lcom/withyou/couple_photo_prototype/RitualReminderWorker;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget2x2Provider;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget4x2Provider;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidget4x4Provider;',
        'Lcom/withyou/couple_photo_prototype/BootCompletedReceiver;',
        'Lcom/withyou/couple_photo_prototype/VaultCryptoEngine;',
        'Lcom/withyou/couple_photo_prototype/VaultTransferJournalEngine;',
        'Lcom/withyou/couple_photo_prototype/BackupArchiveEngine;',
        'Lcom/withyou/couple_photo_prototype/Wye1CryptoStream;',
        'Lcom/withyou/couple_photo_prototype/X25519Pure;',
        'Lcom/withyou/couple_photo_prototype/SyncSecurityGuard;',
        'Lcom/withyou/couple_photo_prototype/CoupleCryptoEngine;',
        'Lcom/withyou/couple_photo_prototype/LibraryRelationalDb;',
        'Lcom/withyou/couple_photo_prototype/ThumbPyramidCache;',
        'Lcom/withyou/couple_photo_prototype/LanSyncServerController;',
        'Lcom/withyou/couple_photo_prototype/WebDavSyncController;',
        'Lcom/withyou/couple_photo_prototype/CoupleSyncChannelController;',
        'Lcom/withyou/couple_photo_prototype/QrScannerController;',
        'Lcom/withyou/couple_photo_prototype/QrScannerSpec;',
        'Lcom/google/zxing/qrcode/QRCodeReader;'
    ) | ForEach-Object { $requiredDescriptors.Add($_) }

    foreach ($mc in $manifestClasses) {
        $desc = 'L' + ($mc -replace '\.', '/') + ';'
        if (-not $requiredDescriptors.Contains($desc)) {
            $requiredDescriptors.Add($desc)
        }
    }

    $missing = @()
    foreach ($req in $requiredDescriptors) {
        if (-not $classDescriptors.Contains($req)) {
            $missing += $req
        }
    }
    if ($missing.Count -gt 0) {
        throw "R8 Full Mode 实检失败！以下关键/V11原生/Manifest 声明类缺失: $($missing -join ', ')"
    }
    if (-not $hasWorkDbInit) {
        throw 'R8 Full Mode 实检失败！WorkDatabase_Impl.<init>()V 无参构造器被裁删！'
    }
    Write-GatePass "dexdump R8 Full Mode 实检通过：共扫描 $($dexFiles.Count) 个 dex、$($classDescriptors.Count) 个类，全部 $($requiredDescriptors.Count) 个关键/V11原生/Manifest 类及 WorkDatabase_Impl.<init>()V 完整存活"
} finally {
    if (Test-Path -LiteralPath $dexTemp) {
        Remove-Item -LiteralPath $dexTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# =========================================================================
# 关口 7：复制归档至 C:\Users\momo\Desktop\11.0\（不覆盖旧包）+ SHA-256 报告
# =========================================================================
Write-GateHeader '关口 7/7：规范归档与 SHA-256 体积报告'

$archivedPath = $null
$apkHash = (Get-FileHash -LiteralPath $releaseApk -Algorithm SHA256).Hash

if (-not $NoArchive) {
    if (-not (Test-Path -LiteralPath $ArchiveDir)) {
        New-Item -ItemType Directory -Path $ArchiveDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmm'
    $safeSummary = ($StageSummary -replace '[\\/:*?"<>|\s]+', '_').Trim('_')
    if ([string]::IsNullOrWhiteSpace($safeSummary)) { $safeSummary = '双人实时共管完整版' }
    $fileName = "与你同框_V${appMajorMinor}_${safeSummary}_${stamp}.apk"
    $destPath = Join-Path $ArchiveDir $fileName
    $suffix = 2
    while (Test-Path -LiteralPath $destPath) {
        $destPath = Join-Path $ArchiveDir "与你同框_V${appMajorMinor}_${safeSummary}_${stamp}_${suffix}.apk"
        $suffix++
    }
    Copy-Item -LiteralPath $releaseApk -Destination $destPath
    $archivedHash = (Get-FileHash -LiteralPath $destPath -Algorithm SHA256).Hash
    if ($archivedHash -ne $apkHash) {
        throw "归档产物 SHA-256 校验不一致！源=$apkHash 目标=$archivedHash"
    }
    $archivedPath = $destPath
    Write-GatePass "已无覆盖归档至: $destPath"
} else {
    Write-GateSkip '已按 -NoArchive 跳过桌面归档'
}

Write-Host ''
Write-Host '========================================================================' -ForegroundColor Green
Write-Host "  [V${appMajorMinor} RELEASE GATE 7/7 100% PASSED]" -ForegroundColor Green
Write-Host "  APK 体积 : $apkMb MB ($apkBytes bytes) | 相对 V10: ${deltaSign}${deltaMb} MB" -ForegroundColor Green
Write-Host "  SHA-256  : $apkHash" -ForegroundColor Green
if ($archivedPath) {
    Write-Host "  归档路径 : $archivedPath" -ForegroundColor Green
}
Write-Host "  总耗时   : $([math]::Round($stopwatch.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
Write-Host '========================================================================' -ForegroundColor Green
