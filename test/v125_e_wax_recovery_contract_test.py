import pathlib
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
        end = source.index("val leftoverRbTmp", start)
        recovery = source[start:end]
        self.assertNotIn("clearImportHistoryArtifactsForRestore", source)
        self.assertEqual(recovery.count("clearV11SyncArtifactsForRestore("), 1)
        commit, cache = recovery.split("onInvalidateWalCacheOnly =")
        self.assertIn("clearV11SyncArtifactsForRestore(", commit.split("onInvalidateStateWal =")[1])
        self.assertNotIn("clearV11SyncArtifactsForRestore(", cache)
        self.assertIn("LibraryStateDb.clearAllForContext", cache)
        self.assertIn("onVaultReplaced =", recovery)
        for status in ("NO_TX", "CLEANED_COMMITTED", "COMMITTED_CLEANUP_PENDING",
                       "ROLLED_BACK", "ROLLED_BACK_CLEANUP_PENDING", "ROLLBACK_INCOMPLETE"):
            self.assertIn("TxRecoveryStatus." + status, recovery)
        self.assertIn("checkStateAccessDuringRestore(fileName)", source.split("private fun writeStateAtomic")[1].split("val payload =")[0])


if __name__ == "__main__":
    unittest.main()
