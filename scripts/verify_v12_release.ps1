param(
    [string]$Apk = "$PSScriptRoot\..\build\app\outputs\apk\qaRelease\app-arm64-v8a-qaRelease.apk",
    [string]$BuildTools = 'D:\Android\Sdk\build-tools\36.0.0',
    [int]$BuildNumber = 3211,
    [string]$Version = '12.1.0',
    [switch]$ManifestsOnly
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
if (!$ManifestsOnly) { $Apk = (Resolve-Path -LiteralPath $Apk).Path }
# SLIM-03: 跨端 MethodChannel 通道级精确自动对账门禁
& python -I "$PSScriptRoot\check_method_channels.py" --root $root
if ($LASTEXITCODE -ne 0) { throw 'MethodChannel contract verification failed' }
# zipfile checks actual compression methods. Equal lengths alone cannot prove STORED.
@'
import hashlib, re, subprocess, sys, tempfile, zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

root, tools, apk = map(Path, sys.argv[1:4])
number, version, manifests_only = sys.argv[4:]
package = 'com.withyou.couple_photo_prototype'
allowed = {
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
}
ns = '{http://schemas.android.com/apk/res/android}'
blocked = r'FOREGROUND_SERVICE|com\.google\.mlkit\.vision\.DEPENDENCIES|datatransport|SystemForegroundService|NetworkStateProxy|AD_ID|firebase\.analytics|crashlytics|gms\.measurement|gms\.ads|umeng|bugly|sentry'
flags = dict(allowBackup='false', fullBackupContent='false', usesCleartextTraffic='false', enableOnBackInvokedCallback='true')

def check(ok, reason):
    if not ok:
        raise SystemExit('FAIL ' + reason)

def run(tool, *args):
    return subprocess.check_output([tools / tool, *args]).decode('utf8', 'replace')

def permissions(found):
    check(len(found) == 17 and set(found) == allowed, 'permission mismatch ' + str(set(found) ^ allowed))

def manifest(variant, code):
    path = root / 'build/app/intermediates/merged_manifest' / variant / ('process' + variant[0].upper() + variant[1:] + 'MainManifest/AndroidManifest.xml')
    doc = ET.parse(path).getroot()
    app = doc.find('application')
    check(doc.get(ns+'versionCode') == code and doc.get(ns+'versionName') == version, variant+' version')
    permissions([e.get(ns+'name') for e in doc if e.tag.startswith('uses-permission')])
    check(all(app.get(ns+k) == v for k,v in flags.items()), variant+' flags')
    check(not re.search(blocked, path.read_text('utf8'), re.I), variant+' forbidden components')
    print(variant, '17 permissions, manifest OK')
    return app

parts = {p for p in (root/'lib').rglob('*.dart') if re.search(r'^part of ', p.read_text('utf-8-sig')[:200], re.M)}
for pattern in ('lib/pages/viewer/*.dart', 'lib/pages/photo_viewer_page.dart',
                'lib/widgets/widget_delivery_history_section.dart', 'lib/widgets/co_view_voice_sync_bar.dart',
                'lib/widgets/couple_co_view_overlay.dart', 'lib/widgets/widget_studio_sheet.dart',
                'lib/services/sync/lan_coview_back_cue_codec.dart', 'lib/services/sync/couple_library_bridge.dart',
                'lib/services/sync/couple_space_store.dart', 'lib/services/sync/couple_sync_merge_engine.dart',
                'android/app/src/main/kotlin/**/CoupleSyncChannel*.kt'):
    matched = set(root.glob(pattern))
    check(matched, 'missing family '+pattern)
    parts.update(matched)
lengths = {p:len(p.read_text('utf-8-sig').splitlines()) for p in parts}
for p, lines in lengths.items():
    limit = 1300 if p.suffix=='.kt' else 1400 if p.name=='viewer_postcard_back.dart' else 1500
    check(lines <= limit, f'{p.name} {lines} > {limit}')
print('A-02',len(parts),'files, max',max(lengths.values()),'postcard',lengths[root/'lib/pages/viewer/viewer_postcard_back.dart'])

for variant in ('debug', 'release'):
    manifest(variant, number)
if manifests_only == 'True':
    sys.exit(0)
code = str(int(number) + 2000)
app = manifest('qaRelease', code)
size = apk.stat().st_size
check(size <= 100000000, 'size ' + str(size))
info = run('aapt2.exe', 'dump', 'badging', apk)
for field in [f"name='{package}'", f"versionCode='{code}'", f"versionName='{version}'", "minSdkVersion:'24'", "targetSdkVersion:'36'"]:
    check(field in info, field)
permissions(re.findall(r"uses-permission(?:-sdk-23)?: name='([^']+)'", run('aapt2.exe','dump','permissions',apk)))
xml = run('aapt2.exe','dump','xmltree',apk,'--file','AndroidManifest.xml')
for k,v in flags.items():
    check(re.search(k + r'\([^)]*\)=' + v + r'\b', xml), k)
check(not re.search(blocked, xml, re.I), 'APK components')
run('zipalign.exe','-c','4',apk)
sig = run('apksigner.bat','verify','--verbose','--print-certs',apk)
cert = 'e14220148dfa1909a24075d5fd55865c742d001785484588062b83d0ce11355a'
check(re.findall(r'Signer #\d+ certificate SHA-256 digest: (\w+)', sig) == [cert] and 'Verified using v2 scheme (APK Signature Scheme v2): true' in sig, 'QA signing')
required = {
        'Lcom/google/android/libraries/vision/visionkit/pipeline/alt/NativePipelineImpl;',
        'Lcom/google/mlkit/vision/text/internal/TextRegistrar;',
        'Lcom/google/mlkit/vision/text/chinese/ChineseTextRecognizerOptions;',

        'Landroidx/room/RoomDatabase;',
        'Landroidx/work/impl/WorkDatabase;',
        'Landroidx/work/impl/WorkDatabase_Impl;',
        'Landroidx/work/ListenableWorker;',
        'Landroidx/work/InputMerger;',
        'Landroidx/startup/Initializer;',
        'Lio/flutter/plugins/GeneratedPluginRegistrant;',
        'Landroidx/camera/camera2/Camera2Config$DefaultProvider;',
        'Lcom/withyou/couple_photo_prototype/MainActivity;',
        'Lcom/withyou/couple_photo_prototype/WithYouWidgetRenderer;',
        'Lcom/withyou/couple_photo_prototype/VaultSecurityController;',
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
        'Lcom/withyou/couple_photo_prototype/CoupleSyncChannelController;',
        'Lcom/withyou/couple_photo_prototype/QrScannerController;',
        'Lcom/withyou/couple_photo_prototype/QrScannerSpec;',
        'Lcom/google/zxing/qrcode/QRCodeReader;'
}
# Reject stale intermediate manifests even if every old component still exists.
declared = set()
for element in re.split(r'(?m)^ +E: ', xml):
    if element.startswith(('activity ', 'service ', 'provider ', 'receiver ')):
        match = re.search(r'android:name\([^)]*\)="([^"]+)"', element)
        check(match, 'component without a name')
        declared.add(match.group(1))
check(declared == {e.get(ns+'name') for e in app if e.tag in ('activity','provider','receiver','service')}, 'APK component mismatch')
for e in app:
    if e.tag not in ('activity','provider','receiver','service'):
        continue
    name = e.get(ns+'name')
    names = [name]
    for meta in e.findall('meta-data'):
        value = meta.get(ns+'value','')
        if value in ('androidx.startup','com.google.firebase.components.ComponentRegistrar'):
            names.append(meta.get(ns+'name').split(':')[-1])
        if name.endswith('MetadataHolderService') and '.' in value:
            names.append(value)
    for name in names:
        check(name in xml, 'APK missing ' + name)
        required.add('L' + name.replace('.','/') + ';')

classes = set()
class_sections = {}
tracked_signatures = {
    'Lio/flutter/plugins/GeneratedPluginRegistrant;': [
        r"name\s*:\s*'registerWith'\s+type\s*:\s*'\(Lio/flutter/embedding/engine/FlutterEngine;\)V'",
    ],
    'Landroidx/work/impl/WorkDatabase_Impl;': [
        r"name\s*:\s*'<init>'\s+type\s*:\s*'\(\)V'",
    ],
    'Lcom/withyou/couple_photo_prototype/WithYouWidgetRenderer;': [
        r"name\s*:\s*'INSTANCE'\s+type\s*:\s*'Lcom/withyou/couple_photo_prototype/WithYouWidgetRenderer;'",
        r"name\s*:\s*'evictThumbForSourcePath'\s+type\s*:\s*'\(Landroid/content/Context;Ljava/lang/String;\)V'",
    ],
    'Lcom/withyou/couple_photo_prototype/VaultSecurityController;': [
        r"name\s*:\s*'Companion'\s+type\s*:\s*'Lcom/withyou/couple_photo_prototype/VaultSecurityController\$Companion;'",
        r"name\s*:\s*'markCrossDeviceMigrationPending'\s+type\s*:\s*'\(Landroid/content/Context;\)V'",
    ],
    'Lcom/withyou/couple_photo_prototype/VaultSecurityController$Companion;': [
        r"name\s*:\s*'markCrossDeviceMigrationPending'\s+type\s*:\s*'\(Landroid/content/Context;\)V'",
    ],
    'Lcom/withyou/couple_photo_prototype/LibraryStateDb;': [
        r"name\s*:\s*'Companion'\s+type\s*:\s*'Lcom/withyou/couple_photo_prototype/LibraryStateDb\$Companion;'",
        r"name\s*:\s*'clearAllForContext'\s+type\s*:\s*'\(Landroid/content/Context;\)V'",
    ],
    'Lcom/withyou/couple_photo_prototype/LibraryStateDb$Companion;': [
        r"name\s*:\s*'clearAllForContext'\s+type\s*:\s*'\(Landroid/content/Context;\)V'",
    ],
}
with zipfile.ZipFile(apk) as z, tempfile.TemporaryDirectory() as tmp:
    files = set(z.namelist())
    check(z.testzip() is None and len(files)==len(z.infolist()), 'ZIP integrity')
    check({n.split('/')[1] for n in files if n.startswith('lib/')} == {'arm64-v8a'}, 'ABI')
    stored = {n for n in files if n.endswith(('.ogg','.tflite','.arsc','.prof','.profm'))}
    check({'resources.arsc','assets/dexopt/baseline.prof','assets/dexopt/baseline.profm'} <= stored, 'baseline')
    check(sum(n.endswith('.ogg') for n in stored)==8 and sum(n.endswith('.tflite') for n in stored)>=2, 'audio or FAST models')
    for model in ['fssd_25_8bit_gray_v2.tflite', 'fssd_25_8bit_v2.tflite']:
        check('assets/models_bundled/' + model in stored, model)
    check('assets/mlkit_label_default_model/mobile_ica_8bit_with_metadata_tflite' in files, 'label model')
    ocr_root = 'assets/mlkit-google-ocr-models/gocr/gocr_models/line_recognition_legacy_mobile/'
    for script in ('Hani', 'Latn'):
        for asset in ('assets.extra/LabelMap.pb', 'conv_model.fb', 'lstm_model.fb'):
            path = ocr_root + script + '_ctc/optical/' + asset
            check(path in files and z.getinfo(path).file_size > 0, 'OCR model ' + path)
    pipeline = 'lib/arm64-v8a/libmlkit_google_ocr_pipeline.so'
    check(pipeline in files and z.getinfo(pipeline).file_size > 0, 'OCR JNI')
    for n in stored:
        check(z.getinfo(n).compress_type == zipfile.ZIP_STORED and z.getinfo(n).file_size, 'STORED '+n)
    dex = [n for n in files if re.fullmatch(r'classes\d*\.dex',n)]
    for n in dex:
        dump = run('dexdump.exe', z.extract(n,tmp))
        classes.update(re.findall(r"Class descriptor\s*:\s*'([^']+)'",dump))
        for section in dump.split('Class descriptor')[1:]:
            desc = section.split("'")[1]
            if desc in tracked_signatures:
                class_sections[desc] = section
missing_members = []
for desc, patterns in tracked_signatures.items():
    sec = class_sections.get(desc, '')
    for pat in patterns:
        if not re.search(pat, sec):
            missing_members.append(f'{desc}::{pat}')
check(not missing_members and len(required)>=59 and not required-classes, 'R8 members or classes missing: classes=' + str(required-classes) + ' members=' + str(missing_members))
check(not any(re.search('WebDavSync|CloudSync|CloudSessionToken|WebDavAndEvents', c, re.I) for c in classes), 'retired transport')
print('DEX',len(dex),'classes',len(classes),'required',len(required),'reflected signatures=',sum(len(v) for v in tracked_signatures.values()),'OK, WebDavSyncController=0')
print(package,version,code,'arm64-v8a',size,'bytes; v2 QA cert',cert)
print('SHA256',hashlib.sha256(apk.read_bytes()).hexdigest())
'@ | python -I - $root $BuildTools $Apk $BuildNumber $Version $ManifestsOnly.IsPresent
if ($LASTEXITCODE -ne 0) { throw 'V12 verification failed' }
