# V12.2 test build 5224

Compare 42ac74e through 3bbde95 and include verified follow-up fixes. Preserve the application ID, signing and on-disk formats. Keep old packages. Review shared media consistency, guest and widget isolation, viewer lifecycle and print privacy. Rerun the native scripts, JVM tests, Flutter analysis and suite, and inspect a split arm64 QA build.

N-12. Benchmark the same 32 MiB file in StageOneStreamTest before and after. Overlap authenticated frame processing with ordered plaintext hashing and writing only for large transfers. Bound memory by frame size. Preserve both SHA checks, frame authentication, header checks, authorization at publication, fsync and rename. Do not publish on interruption or error. Keep the single-envelope and yielding paths serial. Exercise partial final frames, bad digests and final revocation. Report the 35 ms target separately from heap limits (12 MiB at 32 MiB and 4 MiB growth vs 8 MiB) and device results.

## Candidate scope

Source 8d9c9f8, including the fourth stage. Targeted reviews are documented in [viewer](V12_2_FINAL_VIEWER.md), [data](V12_2_FINAL_DATA.md) and [privacy](V12_2_FINAL_PRIVACY.md). No full independent line-by-line signoff. The new interruption regression uses a fresh destination to expose a successful rename on Windows. Separate regressions retain and verify existing destination bytes on failure.

## Host verification

Six native matrices passed (63 + 51 + 98 + 30 + 26 + 492 checks). All 67 debug JVM tests passed with zero skips. Flutter analysis was clean.

32 MiB Windows JVM measurements in milliseconds, nine warm transfers per run. P95 here is the maximum.

| Run | Cold end to end | Warm P50 | Warm P95 |
| --- | ---: | ---: | ---: |
| Serial baseline | 126.798 | 113.526 | 135.370 |
| 512 KiB batches, focused | 130.929 | 103.037 | 264.686 |
| 512 KiB batches, full JVM suite | 115.691 | 104.815 | 159.775 |

The median improved but the tail worsened. The slowest focused transfer spent 192.824 ms in fsync alone. Keep durability and authentication. The 35 ms goal is open. In the full run, 32 MiB pool/runtime heap deltas were 3/4 MiB, growth vs 8 MiB was 0/0.5 MiB. These meet the host heap checks.

## Device checks still required

ADB listed no device. Upgrade over 5223 with local data and pairing intact. Check repeated touch during motion preparation, hidden search results after remote merge, capsule sealing on both widget types, and revoking access during legacy gallery permission prompts. Check actual TalkBack actions, split-screen large text, 120 Hz scrolling, two-phone sync with interruption and 30 large motion transfers, memory and temperature. No production release signoff.

## Delivery

All 1,326 Flutter tests passed. N-33 10,000-photo median 14.25 ms (9.28, 14.25, 21.60). QA arm64-v8a 12.2.0 build 5224, 35,370,147 bytes. Existing 5223 application ID and v2 QA signing certificate matched. Debug, release and QA manifests passed with 17 permissions each. One DEX with all 60 required classes and the Room constructor verified. Desktop copy checked against the build SHA-256, 501021ac990689c2cc197828290102dca3783b72daf1b807ed1801cf273f8929.
