# V12.3 gate contract

Run python -B scripts/v123_gates.py after offline package resolution. Default scope is read-only ADB target counting and the isolated N-33 analysis benchmark. The 25 ms ceiling is for grouping only. Reports under build record the revision, dirty bit, pending device evidence and completed checks. No raw device IDs or logs are stored.

Use --compare baseline.json current.json with anonymized measurements from the same device, fixed library, thermal state, brightness, build mode and gesture route. Use the same device_class alias and scenario label in both files. Set refresh_hz to 120. Supply cold_ms as 20 cold launches to usable photos, late_percent as three late-frame percentages and settled_mib as five process measurements after 100-photo loops. Higher values warn. Any pass above 1% late frames or growth above 10% fails. Never label missing devices or synthetic fixtures as physical acceptance.

Only after merging both lanes use --integrated N with a prepared 12.3.0 QA split and matching Flutter version settings generated in android/local.properties by Flutter tooling, N before the +2000 arm64 offset. The runner invokes the existing analyzer, JVM, manifests, Flutter tests, six native suites, private image checks and APK verifier serially. A passing automated report still requires independent two-phone, upgrade, recovery and privacy acceptance. Never publish from this runner.

Run python -B test/v123_codex_gates_test.py to exercise invalid baselines, timing limits, P95 and memory growth.
