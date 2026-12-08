# WithYou 3182 Couple Space Remediation

The reviewed candidate is `f93d2c4`, imported from the supplied 3182 review bundle. Keep this candidate's pairing and media features, the existing sync protocol, and compatibility with persisted snapshots.

## Acceptance

- Unbind retains local albums. A different relationship never receives old album data automatically. Legacy personal albums with ambiguous provenance remain personal. Sharing by explicit per-album action still works.
- Queued and in-flight work may send or encrypt only for the space that authorized it. Recheck space, transport, and visibility after asynchronous disk reads and before sending. Test switching spaces during a blocked media read and revoking album access before resumption. Replacing a transport in the same space preserves pending local edits. A late pull must not advance the active cursor, and an old pairing transport cannot stop the active native listener. Verify late starts after disposal and queued background stops after foreground recovery.
- The couple hub and sync center distinguish a verified binding, a live authenticated peer, and a completed sync. Pairing alone never marks the connection or sync step complete. Failed native listener startup and peer connection timeouts have distinct user feedback.
- Capture focused failures, run the targeted and full Dart suites, and verify Kotlin compilation and both merged manifests without packaging. Review the final diff and report hardware coverage separately.

## Release blockers requiring a device run

Both MuMu guests currently expose 10.0.2.15 on separate NATs. The installed candidate is 11.8.0 with Android versionCode 3182. Clipboard pairing can establish the relationship, but the earlier run did not establish an authenticated LAN session or receive an original photo. The patched checkout has not been installed.

The checkout declares 11.8.0+3183. The highest versionCode in the archived V11 APKs and on both MuMu instances was 3182. Verify that the signed candidate keeps versionCode 3183 or higher and uses the existing signing identity, then check that an in-place upgrade retains albums and the paired space. Android builds can override the checkout version.

On two devices with mutually reachable addresses on the same network, verify pairing, interactive sync, receipt of an original photo and whisper, and recovery from backgrounding or Wi-Fi loss. Unbind and pair with a different test account, then verify former albums stay local until explicitly shared.
