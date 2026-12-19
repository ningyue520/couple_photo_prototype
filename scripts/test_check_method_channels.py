#!/usr/bin/env python3
"""
SLIM-03 跨端 MethodChannel 自动对账门禁的单元测试（正向 + 负向）。

覆盖：
1. 真实仓库对账全绿；
2. 删除已注册方法时必须失败；
3. 将方法移到错误通道时必须失败；
4. 仅在注释中出现的方法绝不能视为有效注册；
5. 合法多别名（"a", "b" ->）与控制器转发（controller.onMethodCall(call, result)）能够通过。
"""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path

from check_method_channels import audit_project


REPO_ROOT = Path(__file__).resolve().parent.parent


def _write_fixture(root: Path, dart_code: str, kotlin_files: dict[str, str]) -> None:
    dart_path = root / "lib/services/sample_service.dart"
    dart_path.parent.mkdir(parents=True, exist_ok=True)
    dart_path.write_text(dart_code, encoding="utf-8")

    kt_base = root / "android/app/src/main/kotlin/com/withyou/couple_photo_prototype"
    kt_base.mkdir(parents=True, exist_ok=True)
    for rel_name, content in kotlin_files.items():
        p = kt_base / rel_name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8")


class MethodChannelAuditTests(unittest.TestCase):
    def test_real_repository_passes_completely(self) -> None:
        report = audit_project(REPO_ROOT)
        self.assertTrue(
            report.ok,
            f"Real repo audit failed: missing={report.missing}, "
            f"dynamic={report.unresolved_dynamic_calls}, receivers={report.unresolved_channels}",
        )
        self.assertGreaterEqual(len(report.kotlin_channels), 16)
        self.assertIn("readVoiceFileBytes", report.kotlin_channels["couple_photo_prototype/voice_note"])
        self.assertIn("writeVoiceFileBytes", report.kotlin_channels["couple_photo_prototype/voice_note"])

    def test_deleting_registered_method_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class VoiceService {
                  static const MethodChannel _ch = MethodChannel('couple_photo_prototype/voice_note');
                  Future<void> run() async {
                    await _ch.invokeMethod<void>('readVoiceFileBytes');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        private val voice by lazy { VoiceController() }
                        fun configure() {
                            MethodChannel(messenger, "couple_photo_prototype/voice_note").setMethodCallHandler { call, result ->
                                voice.onMethodCall(call, result)
                            }
                        }
                    }
                    """,
                    "VoiceController.kt": """
                    class VoiceController {
                        fun onMethodCall(call: MethodCall, result: Result) {
                            when (call.method) {
                                "writeVoiceFileBytes" -> result.success(true)
                                else -> result.notImplemented()
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertFalse(report.ok)
            self.assertEqual(len(report.missing), 1)
            self.assertEqual(report.missing[0].method, "readVoiceFileBytes")

    def test_moving_method_to_wrong_channel_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class VoiceService {
                  static const MethodChannel _ch = MethodChannel('couple_photo_prototype/voice_note');
                  Future<void> run() async {
                    await _ch.invokeMethod<void>('readVoiceFileBytes');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        fun configure() {
                            MethodChannel(messenger, "couple_photo_prototype/voice_note").setMethodCallHandler { call, result ->
                                when (call.method) {
                                    "ping" -> result.success(true)
                                    else -> result.notImplemented()
                                }
                            }
                            MethodChannel(messenger, "couple_photo_prototype/storage").setMethodCallHandler { call, result ->
                                when (call.method) {
                                    "readVoiceFileBytes" -> result.success(true)
                                    else -> result.notImplemented()
                                }
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertFalse(report.ok)
            self.assertEqual(len(report.missing), 1)
            self.assertEqual(report.missing[0].channel, "couple_photo_prototype/voice_note")

    def test_commented_out_handler_does_not_count_as_registered(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class VoiceService {
                  static const MethodChannel _ch = MethodChannel('couple_photo_prototype/voice_note');
                  Future<void> run() async {
                    await _ch.invokeMethod<void>('readVoiceFileBytes');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        fun configure() {
                            MethodChannel(messenger, "couple_photo_prototype/voice_note").setMethodCallHandler { call, result ->
                                when (call.method) {
                                    // "readVoiceFileBytes" -> result.success(null)
                                    /* "readVoiceFileBytes" -> result.success(null) */
                                    else -> result.notImplemented()
                                }
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertFalse(report.ok)
            self.assertEqual(len(report.missing), 1)

    def test_aliases_and_controller_forwarding_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class SyncService {
                  static const String chName = 'couple_photo_prototype/couple_sync';
                  static const MethodChannel _ch = MethodChannel(chName);
                  Future<void> run() async {
                    await _ch.invokeMapMethod<String, Object?>('aliasOne');
                    await _ch.invokeListMethod<Object?>('aliasTwo');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        private val syncCtrl by lazy {
                            if (true) { SyncController() } else { SyncController() }
                        }
                        fun configure() {
                            MethodChannel(messenger, SyncController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
                                syncCtrl.onMethodCall(call, result)
                            }
                        }
                    }
                    """,
                    "SyncController.kt": """
                    class SyncController {
                        companion object {
                            const val METHOD_CHANNEL = "couple_photo_prototype/couple_sync"
                        }
                        fun onMethodCall(call: MethodCall, result: Result) {
                            when (call.method) {
                                "aliasOne", "aliasTwo" -> result.success(null)
                                else -> result.notImplemented()
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertTrue(report.ok, f"Expected pass, got missing={report.missing}")

    def test_nested_kotlin_block_comment_does_not_register_method(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class VoiceService {
                  static const MethodChannel _ch = MethodChannel('couple_photo_prototype/voice_note');
                  Future<void> run() async {
                    await _ch.invokeMethod<void>('readVoiceFileBytes');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        fun configure() {
                            MethodChannel(messenger, "couple_photo_prototype/voice_note").setMethodCallHandler { call, result ->
                                when (call.method) {
                                    /* outer /* inner */ "readVoiceFileBytes" -> result.success(null) */
                                    else -> result.notImplemented()
                                }
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertFalse(report.ok)
            self.assertEqual(len(report.missing), 1)

    def test_helper_mixed_literal_and_dynamic_call_reports_unresolved(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class SampleService {
                  static const MethodChannel _ch = MethodChannel('couple_photo_prototype/' + 'voice_note');
                  Future<void> _call(String method) async {
                    await _ch.invokeMethod<void>(method);
                  }
                  Future<void> run(String dynamicMethod) async {
                    await _call('readVoiceFileBytes');
                    await _call(dynamicMethod);
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        fun configure() {
                            MethodChannel(messenger, "couple_photo_prototype/voice_note").setMethodCallHandler { call, result ->
                                when (call.method) {
                                    "readVoiceFileBytes" -> result.success(null)
                                    else -> result.notImplemented()
                                }
                            }
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertFalse(report.ok)
            self.assertTrue(report.unresolved_dynamic_calls)

    def test_const_concatenation_and_event_channel_variable_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fixture(
                root,
                dart_code="""
                class EventDemo {
                  static const String _prefix = 'couple_photo_prototype/';
                  static const MethodChannel _ev = MethodChannel(_prefix + 'demo_events');
                  Future<void> run() async {
                    await _ev.invokeMethod<void>('listen');
                    await _ev.invokeMethod<void>('cancel');
                  }
                }
                """,
                kotlin_files={
                    "MainActivity.kt": """
                    class MainActivity {
                        fun configure() {
                            val ev = EventChannel(messenger, "couple_photo_prototype/demo_events")
                            ev.setStreamHandler(null)
                        }
                    }
                    """,
                },
            )
            report = audit_project(root)
            self.assertTrue(report.ok, f"Expected pass, got missing={report.missing}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
