import pathlib
import unittest


SOURCE = pathlib.Path(__file__).resolve().parents[1] / (
    "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/"
    "MediaImportController.kt"
)


class ImportMotionCommitContractTest(unittest.TestCase):
    def test_motion_commit_failure_cannot_be_reported_as_still_success(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index('error = "commit_failed"', source.index('private fun importFile('))
        end = source.index('val record = try {', start)
        block = source[start:end]
        self.assertIn('if (finalFile.exists() || finalMotionVideo.exists())', block)
        self.assertIn('throw java.io.IOException("Import destination already exists")', block)
        self.assertIn('MotionPhotoParser.companionTempFile(finalFile).exists()', block)
        self.assertIn('File(photosDir, "${finalFile.name}.commit.part").exists()', block)
        self.assertIn('File(photosDir, "${finalMotionVideo.name}.commit.part").exists()', block)
        self.assertIn('throw java.io.IOException("Motion companion is unavailable")', block)
        self.assertNotIn('catch (_: Throwable)', block)
        self.assertNotIn('MotionPhotoParser.MotionMediaMetadata(MotionPhotoParser.MEDIA_TYPE_STILL)', block)


if __name__ == "__main__":
    unittest.main()
