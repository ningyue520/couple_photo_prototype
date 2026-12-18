"""V12.3 local benchmark by default. Integrated gates require explicit opt-in."""
import argparse
import json
import math
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FLUTTER = "D:/Android/Flutter/bin/flutter.bat"
BENCH = "test/v12_2_stage1_n33_duplicate_merge_test.dart"
NATIVE = ("v11_core", "v11_r1_couple_sync", "v11_transport", "motion_parser",
          "backup_archive", "v70_vault_and_tx")
METRICS = {"cold_ms": 20, "late_percent": 3, "settled_mib": 5}


def device_metrics(data):
    """Compare only samples recorded with the same device and test conditions."""
    result = {}
    for name, count in METRICS.items():
        values = data[name]
        if not isinstance(values, list) or len(values) != count or any(
            type(v) not in (int, float) or not math.isfinite(v) or v < 0
            or (name == "late_percent" and v > 100)
            or (name != "late_percent" and v == 0) for v in values
        ):
            raise ValueError(f"Invalid {name} samples")
        if name == "cold_ms":
            result["cold_median_ms"] = statistics.median(values)
            result["cold_p95_ms"] = sorted(values)[18]
        elif name == "late_percent":
            result["worst_late_percent"] = max(values)
        else:
            result["growth_percent"] = (values[-1] - values[0]) * 100 / values[0]
    return result


def compare(old, new):
    for key in ("device_class", "scenario", "refresh_hz"):
        if not old.get(key) or old[key] != new.get(key):
            raise ValueError(f"Missing or mismatched {key}")
    if new["refresh_hz"] != 120:
        raise ValueError("The 120 Hz gate requires a 120 Hz run")
    before, after = device_metrics(old), device_metrics(new)
    return {
        "values": after,
        "regressions": [k for k in after if after[k] > before[k]],
        "passed": after["worst_late_percent"] <= 1 and after["growth_percent"] <= 10,
    }


def benchmark_ms(output):
    match = re.search(r"\[N-33-BENCH\] 10,000 photos analyze median=([\d.]+)ms", output)
    if not match or not 0 < float(match[1]) < 25:
        raise ValueError("Missing or out-of-range N-33 median")
    return float(match[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BASE", "CURRENT"))
    parser.add_argument("--integrated", type=int, metavar="BASE_BUILD_NUMBER",
                        help="After merge only. Verify a previously assembled 12.3.0 QA APK.")
    args = parser.parse_args()
    if args.integrated is not None and args.integrated <= 0:
        parser.error("Use a positive pre-ABI build number")
    output = ROOT / "build" / ("v123_integrated.json" if args.integrated else "v123_focus.json")
    output.parent.mkdir(exist_ok=True)
    report = {"status": "running", "device": "pending", "steps": {}}

    def save():
        output.write_text(json.dumps(report, indent=2), encoding="utf-8")

    def run(name, command, cwd=ROOT, capture=False):
        step = report["steps"][name] = {"status": "running"}
        save()
        start = time.monotonic()
        try:
            proc = subprocess.run(command, cwd=cwd, check=True, stdout=subprocess.PIPE if capture else None)
            step["status"] = "passed"
            return proc.stdout.decode("utf-8", "replace") if capture else None
        except (OSError, subprocess.CalledProcessError):
            step["status"] = "failed"
            raise
        finally:
            step["seconds"] = round(time.monotonic() - start, 2)
            save()

    try:
        save()
        report["commit"] = run("revision", ["git", "rev-parse", "HEAD"], capture=True).strip()
        report["dirty"] = bool(run("tree", ["git", "status", "--porcelain"], capture=True))
        try:
            devices = subprocess.check_output(["adb", "devices"], timeout=15)
            report["online_adb_targets"] = len(re.findall(rb"(?m)^[^\s]+\s+device\s*$", devices))
        except (OSError, subprocess.SubprocessError):
            report["online_adb_targets"] = None
        if args.compare:
            report["device"] = compare(*(json.loads(p.read_text(encoding="utf-8-sig")) for p in args.compare))
            print(report["device"])
        result = run("n33", [FLUTTER, "test", "--no-pub", BENCH, "--plain-name", "10,000",
                             "-r", "expanded"], capture=True)
        print(result.encode(sys.stdout.encoding, "replace").decode(sys.stdout.encoding))
        report["n33_median_ms"] = benchmark_ms(result)
        if args.integrated:
            verify = ["pwsh", "-NoProfile", "-File", "scripts/verify_v12_release.ps1",
                      "-BuildNumber", str(args.integrated), "-Version", "12.3.0"]
            run("analysis", [FLUTTER, "analyze", "--no-pub"])
            run("jvm", [str(ROOT / "android/gradlew.bat"), "--offline", ":app:testDebugUnitTest",
                        ":app:processDebugMainManifest", ":app:processReleaseMainManifest"],
                cwd=ROOT / "android")
            run("manifests", verify + ["-ManifestsOnly"])
            run("flutter", [FLUTTER, "test", "--no-pub", "--concurrency=1"])
            for suite in NATIVE:
                run(suite, ["pwsh", "-NoProfile", "-File", f"test/native_{suite}_test.ps1"])
            run("image_privacy", ["pwsh", "-NoProfile", "-File", "test/v123_codex_private_jpeg_test.ps1"])
            run("apk", verify)
        report["status"] = "passed"
        if args.compare and not report["device"]["passed"]:
            report["status"] = "failed"
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as exc:
        report["status"] = "failed"
        if isinstance(exc, subprocess.CalledProcessError) and exc.stdout:
            print(exc.stdout.decode("utf-8", "replace")[-1000:], file=sys.stderr)
        print(f"Gate failed: {type(exc).__name__}", file=sys.stderr)
    finally:
        save()
        print(output)
    return int(report["status"] != "passed")


if __name__ == "__main__":
    sys.exit(main())
