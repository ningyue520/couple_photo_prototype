import 'package:flutter/services.dart';

import '../models/wax_envelope_model.dart';
import 'diagnostic_log_service.dart';

/// 火漆信封原生通道桥接服务（`couple_photo_prototype/envelope`）。
///
/// 同时承载 `.withyou-album` 单册无损协作包与 `.withyou-capsule` 时光胶囊信：
/// - 100% 离线加密/打包（底层复用 WYE1 256KB 分块 AES-256-GCM 协议）；
/// - 明文封面头 `coverMeta` 充当全局 AAD，错口令 `<50ms` 秒判；
/// - 拆封落盘支持按 `sha256` 去重增量合并及直入私密暗室。
class WaxEnvelopeService {
  WaxEnvelopeService({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/envelope',
  );

  static final WaxEnvelopeService instance = WaxEnvelopeService();

  /// 超过该体积阈值（95MB）时在导出面板温和提示开启副本 3840px 高清瘦身开关。
  static const int shareSizeWarningThresholdBytes = 95 * 1024 * 1024;

  final MethodChannel _channel;

  /// 封缄并导出单册 `.withyou-album` 火漆信封。
  Future<WaxEnvelopeExportResult> exportSingleAlbum({
    required String albumPayloadJson,
    required String whispersJson,
    required List<String> photoPaths,
    List<String> motionPaths = const <String>[],
    String? audioPath,
    String greeting = '',
    String senderLabel = '',
    String themeId = 'warm_paper',
    String? passphrase,
    bool compressCopyForShare = false,
    WaxEnvelopeDeliveryMode deliveryMode = WaxEnvelopeDeliveryMode.share,
  }) async {
    try {
      final cleanPassphrase = passphrase?.trim();
      final cleanAudio = audioPath?.trim();
      final raw = await _channel.invokeMethod<Object?>(
        'exportSingleAlbum',
        <String, dynamic>{
          'albumPayloadJson': albumPayloadJson,
          'whispersJson': whispersJson,
          'photoPaths': photoPaths,
          'motionPaths': motionPaths,
          if (cleanAudio != null && cleanAudio.isNotEmpty)
            'audioPath': cleanAudio,
          'greeting': greeting.trim(),
          'senderLabel': senderLabel.trim(),
          'themeId': themeId.trim().isEmpty ? 'warm_paper' : themeId.trim(),
          if (cleanPassphrase != null && cleanPassphrase.isNotEmpty)
            'passphrase': cleanPassphrase,
          'compressCopyForShare': compressCopyForShare,
          'deliveryMode': deliveryMode.wireValue,
        },
      );
      return WaxEnvelopeExportResult.fromRaw(raw);
    } on MissingPluginException {
      return const WaxEnvelopeExportResult(
        status: 'failure',
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'envelope_export_failed',
      );
      DiagnosticLogService.instance.record(
        module: 'envelope',
        action: 'export_single_album',
        code: code,
      );
      return WaxEnvelopeExportResult(status: 'failure', errorCode: code);
    }
  }

  /// 封缄并导出 `.withyou-capsule` 时光胶囊信，寄给 TA 后同样锁定等待到期日。
  Future<WaxEnvelopeExportResult> exportTimeCapsule({
    required String capsulePayloadJson,
    List<String> photoPaths = const <String>[],
    String greeting = '',
    String senderLabel = '',
    String themeId = 'warm_paper',
    required int unlockAtMs,
    required String sealStyle,
    String? passphrase,
    WaxEnvelopeDeliveryMode deliveryMode = WaxEnvelopeDeliveryMode.share,
  }) async {
    try {
      final cleanPassphrase = passphrase?.trim();
      final raw = await _channel.invokeMethod<Object?>(
        'exportTimeCapsule',
        <String, dynamic>{
          'capsulePayloadJson': capsulePayloadJson,
          'photoPaths': photoPaths,
          'greeting': greeting.trim(),
          'senderLabel': senderLabel.trim(),
          'themeId': themeId.trim().isEmpty ? 'warm_paper' : themeId.trim(),
          'unlockAtMs': unlockAtMs,
          'sealStyle': sealStyle.trim().isEmpty
              ? 'amberHearts'
              : sealStyle.trim(),
          if (cleanPassphrase != null && cleanPassphrase.isNotEmpty)
            'passphrase': cleanPassphrase,
          'deliveryMode': deliveryMode.wireValue,
        },
      );
      return WaxEnvelopeExportResult.fromRaw(raw);
    } on MissingPluginException {
      return const WaxEnvelopeExportResult(
        status: 'failure',
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'capsule_export_failed',
      );
      DiagnosticLogService.instance.record(
        module: 'envelope',
        action: 'export_time_capsule',
        code: code,
      );
      return WaxEnvelopeExportResult(status: 'failure', errorCode: code);
    }
  }

  /// 预检火漆信封（`uri == null` 时由原生通过 SAF 选择 `.withyou-album`/`.withyou-capsule` 文件）。
  Future<WaxEnvelopeInspectResult> inspectEnvelope({String? uri}) async {
    try {
      final cleanUri = uri?.trim();
      final raw = await _channel.invokeMethod<Object?>(
        'inspectEnvelope',
        <String, dynamic>{
          if (cleanUri != null && cleanUri.isNotEmpty) 'uri': cleanUri,
        },
      );
      return WaxEnvelopeInspectResult.fromRaw(raw);
    } on MissingPluginException {
      return const WaxEnvelopeInspectResult(
        status: 'failure',
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'envelope_inspect_failed',
      );
      DiagnosticLogService.instance.record(
        module: 'envelope',
        action: 'inspect_envelope',
        code: code,
      );
      return WaxEnvelopeInspectResult(status: 'failure', errorCode: code);
    }
  }

  /// 提交 6 位口令解密预检会话（错口令 `<50ms` 返回 `errorCode = 'wrong_passphrase'`）。
  Future<WaxEnvelopeInspectResult> unlockEnvelope({
    required String sessionId,
    required String passphrase,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'unlockEnvelope',
        <String, dynamic>{
          'sessionId': sessionId.trim(),
          'passphrase': passphrase.trim(),
        },
      );
      return WaxEnvelopeInspectResult.fromRaw(raw);
    } on MissingPluginException {
      return const WaxEnvelopeInspectResult(
        status: 'failure',
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'wrong_passphrase',
      );
      DiagnosticLogService.instance.record(
        module: 'envelope',
        action: 'unlock_envelope',
        code: code,
      );
      return WaxEnvelopeInspectResult(
        status: 'failure',
        sessionId: sessionId,
        encrypted: true,
        errorCode: code,
      );
    }
  }

  /// 正式破蜡落盘导入（按 `existingSha256List` 去重，支持直入暗室与异常原子回滚）。
  Future<WaxEnvelopeCommitResult> commitEnvelopeImport({
    required String sessionId,
    List<String> existingSha256List = const <String>[],
    bool importToVault = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'commitEnvelopeImport',
        <String, dynamic>{
          'sessionId': sessionId.trim(),
          'existingSha256List': existingSha256List,
          'importToVault': importToVault,
        },
      );
      return WaxEnvelopeCommitResult.fromRaw(raw);
    } on MissingPluginException {
      return const WaxEnvelopeCommitResult(
        status: 'failure',
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'envelope_commit_failed',
      );
      DiagnosticLogService.instance.record(
        module: 'envelope',
        action: 'commit_envelope_import',
        code: code,
      );
      return WaxEnvelopeCommitResult(status: 'failure', errorCode: code);
    }
  }

  /// 取消并释放原生预检会话的临时解密缓存文件。
  Future<bool> cancelEnvelopeSession(String sessionId) async {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return true;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'cancelEnvelopeSession',
        <String, dynamic>{'sessionId': trimmed},
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 消费从微信/系统文件管理器外部点击 `.withyou-album`/`.withyou-capsule` 唤起时暂存的 URI。
  Future<String?> consumePendingEnvelopeUri() async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'consumePendingEnvelopeUri',
      );
      if (raw is String && raw.trim().isNotEmpty) {
        return raw.trim();
      }
      if (raw is Map) {
        final uri = raw['uri']?.toString().trim();
        if (uri != null && uri.isNotEmpty) return uri;
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
