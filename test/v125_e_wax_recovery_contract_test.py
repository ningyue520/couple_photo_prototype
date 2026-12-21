import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
NATIVE = ROOT / "android/app/src/main/kotlin/com/withyou/couple_photo_prototype"


class WaxRecoveryContractTest(unittest.TestCase):
    def test_both_wax_exports_keep_one_compression_level(self):
        source = (NATIVE / "WaxEnvelopeController.kt").read_text(encoding="utf-8")
        self.assertEqual(source.count("ZipOutputStream(BufferedOutputStream("), 2)
        self.assertIn('"album_payload.json"', source)
        self.assertIn('"capsule_payload.json"', source)
        self.assertNotRegex(source, r"\.setLevel\s*\(")

    def test_cold_recovery_only_clears_local_state_after_commit(self):
        source = (NATIVE / "MainActivity.kt").read_text(encoding="utf-8")
        start = source.index("val outcome = storageGate.withExclusiveAccess {")
        end = source.index("if (outcome.handled", start)
        recovery = source[start:end]
        self.assertRegex(recovery, r'optString\("phase"\)\s*==\s*BackupArchiveEngine\.TX_PHASE_COMMITTED')
        self.assertRegex(
            recovery,
            r"(?s)if \(committedBeforeRecovery\)\s*\{\s*try\s*\{\s*clearV11SyncArtifactsForRestore.*?clearImportHistoryArtifactsForRestore",
        )
        self.assertRegex(
            recovery,
            r"recovery\.status\s*==\s*BackupArchiveEngine\.TxRecoveryStatus\.CLEANED_COMMITTED\s*&&\s*!invalidatedInTx",
        )
        self.assertRegex(
            recovery,
            r"(?s)recovery\.status\s*==\s*BackupArchiveEngine\.TxRecoveryStatus\.ROLLED_BACK.*?LibraryStateDb\.clearAllForContext",
        )


if __name__ == "__main__":
    unittest.main()
