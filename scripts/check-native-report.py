#!/usr/bin/env python3
"""Fail closed when a requested native check did not actually execute."""
import argparse
import json
import math
from pathlib import Path


STUDIO_CHECKS = {"studio-row-ink-and-hit-targets", "studio-shortcut-columns",
                 "studio-guide-search", "studio-ocr-rendered-text"}


FLOW_CHECKS = {
    "selection-ink-crossing-hover-drag", "selection-ink-reverse-tip-first-drag", "selection-ink-duplicate-and-next",
    "selection-ink-nested-square", "selection-ink-group-transactions", "selection-ink-option-cancel",
    "selection-ink-mask-priority", "selection-ink-narrow-handle-priority", "selection-ink-4k-continuous",
    "selection-effects-modes", "selection-callout-watermark", "selection-brush-strength", "selection-effects-narrow",
    "flow-window-scroll-identity", "flow-grip-and-properties", "flow-size-and-repeat", "flow-loupe-and-shield", "flow-handoff-protect-marks",
    "flow-privacy-soft-mask-preview", "flow-privacy-vision-local", "flow-privacy-before-copy", "flow-privacy-cancel-error-empty", "flow-privacy-late-and-confirm", "flow-privacy-history-sealed",
    "preset-area-cancel-and-repeat", "preset-window-display-scroll-png",
    "flow-handoff-frozen-return", "scroll-live-bidirectional-and-auto", "scroll-native-seam-undo-and-recovery",
    "scroll-studio-layout-and-actions", "thumbnail-revision-and-restore", "thumbnail-navigate-and-recopy",
    "library-multi-drag-edited-png", "library-media-and-favorites"
}
AFTER_FLOW = {
    "preset-editor-third-continuous-reload", "preset-selection-success-cancel", "preset-isolation-fixed-follow",
    "preset-id-duplicate-delete", "preset-staged-edit-failure-handoff", "preset-io-warning-retry", "preset-library-preview-apply-removed",
    "preset-all-menu-next-png", "preset-actual-next-png-matrix",
    "delivery-mask-status", "delivery-plain-and-styled-scales", "delivery-copy-save-failure-cancel",
    "delivery-stale-revision", "delivery-drag-share-and-raw", "delivery-partial-and-retry",
    "selection-pan-hold-resume", "selection-pan-release-order", "selection-pan-cancel-focus",
    "fit-clear-24-and-reject-12-at-1x-2x", "fit-preview-cancel-undo", "fit-ambiguous-fixed-marked", "fit-segment-ink-and-hits",
    "pins-placement-wheel-zoom", "pins-hide-restore-clickthrough", "pins-immutable-copied-snapshot",
    "collage-ordered-selection-and-ax", "collage-switch-reorder-undo-plain", "collage-new-document-style-once",
    "collage-input-limits-cancel", "scroll-trim-stop-reset-resume", "scroll-trim-exact-rows-and-once",
    "scroll-trim-cancel-pending", "review-code-opaque-delivery", "review-drag-mask-undo-omission",
    "qr-partially-covered-payload-withheld", "qr-only-quick-inspect-confirm", "reader-duplicate-utf16-focus-copy",
    "reader-undo-mask-and-stale", "reader-code-without-payload", "reader-corrected-disconnect",
    "reader-keyboard-and-reflow",
}
MEDIA_CHECKS = {"recording-clip-copy-mp4", "recording-clip-silent-gif", "recording-clip-cancel-bounds",
                "recording-dual-meter-mute", "recording-safe-demo-overlay", "recording-clip-panel-layout"}

EDITOR_OFFSETS = [[0, 0], [-18, 0], [18, 0], [0, -22], [0, 22], [0, 0]]


def check_latency(samples, label, count=30, p95_limit=50, max_limit=100):
    if len(samples) != count or any(type(t) not in (int, float) or not math.isfinite(t) or t <= 0 for t in samples):
        raise ValueError(f"{label}: expected {count} timed input events")
    ordered = sorted(samples)
    p95, peak = ordered[math.ceil(count * .95)-1], ordered[-1]
    if p95 > p95_limit or peak > max_limit:
        raise ValueError(f"{label}: p95 {p95:.1f} ms, max {peak:.1f} ms exceeds {p95_limit}/{max_limit} ms")
    return {"p95Milliseconds": round(p95, 2), "maxMilliseconds": round(peak, 2)}


def validate(directory: Path, workflow_only: bool = False, editor_tabs: bool = False, login_items: bool = False) -> dict:
    for marker in ("checks-blocked.json", "checks-failure.json"):
        if (directory / marker).exists():
            raise ValueError((directory / marker).read_text())
    if login_items:
        report = json.loads((directory / "login-checks.json").read_text())
        checks = report.get("checks", [])
        if report.get("result") != "passed" or len(checks) != 7 or len(set(checks)) != 7:
            raise ValueError("Login item regression checks are incomplete")
        for flag in ["generalClipboardModified", "screenCaptureAttempted", "systemLoginItemModified"]:
            if report.get(flag) is not False:
                raise ValueError("Login item fixture isolation was not verified")
        return report
    if editor_tabs:
        report = json.loads((directory / "editor-performance.json").read_text())
        rows = report.get("measurements", [])
        expected = {(cycle, tab) for cycle in range(6) for tab in ["背景", "标注", "布局", "效果", "导出"]}
        if report.get("result") != "passed" or len(rows) != 30 or {(r["cycle"], r["tab"]) for r in rows} != expected:
            raise ValueError("Editor click checks did not complete all 30 transitions")
        if report.get("inputMode") != "local-mouse-events" or not report.get("previewReused") or not report.get("editsUnchanged"):
            raise ValueError("Editor click routing or preview reuse was not verified")
        if report.get("generalClipboardModified") is not False or report.get("screenCaptureAttempted") is not False:
            raise ValueError("Editor fixture isolation was not verified")
        if report.get("sourcePixels") != [3840, 2160] or any(
            type(row["cycle"]) != int or row.get("hitOffset") != EDITOR_OFFSETS[row["cycle"]] for row in rows
        ):
            raise ValueError("Expected a 4K editor fixture with centre and four edge hits")
        report["latency"] = check_latency([row.get("milliseconds") for row in rows], "Editor")
        return report
    report = json.loads((directory / ("workflow-checks.json" if workflow_only else "checks.json")).read_text())
    if report.get("result") != "passed" or not report.get("checks"):
        raise ValueError("Native checks were not completed successfully")
    if report.get("generalClipboardModified") is not False:
        raise ValueError("Private clipboard isolation was not verified")
    if not STUDIO_CHECKS.issubset(report["checks"]):
        raise ValueError("UI geometry, help or OCR regression checks incomplete")
    if workflow_only:
        if report.get("screenCaptureAttempted") is not False:
            raise ValueError("An offline workflow check unexpectedly captured the screen")
    elif report.get("ownWindowCapture", {}).get("result") != "passed" or report.get("screenCaptureAttempted") is not True:
        raise ValueError("Requested screen capture was skipped or blocked; this is not a pass")
    elif "scroll-live-owned-window-and-stitch" not in report["checks"]:
        raise ValueError("Missing live scroll capture")
    elif missing := (FLOW_CHECKS | AFTER_FLOW).difference(report["checks"]):
        raise ValueError("Missing Flow checks: " + str(sorted(missing)))
    else:
        routes = json.loads((directory / "preset-routes.json").read_text())
        modes = ["area", "previous", "window", "fullScreen", "scrolling"]
        if [row.get("mode") for row in routes] != modes or any(
                row.get("preset") != ("dusk" if row["mode"] == "area" else "mac-dark") or
                row.get("pngMatchesReference") is not True or len(row.get("pixels", [])) != 2 or
                any(type(n) is not int or n <= 0 for n in row["pixels"]) for row in routes):
            raise ValueError("Missing or mismatched generated-desktop capture output")
    return report



def validate_fit(samples, pilot=False):
    # Timings include analysis and the main thread handoff, not live mouse input.
    expected = {(s, i, k) for s in (1, 2) for i in range(24) for k in ("left", "center", "right")} if pilot else {
        (s, i, ("bubble", "card", "control", "ambiguous")[min(3, i // 8)]) for s in (1, 2) for i in range(36)}
    if len(samples) != len(expected) or {(r["scale"], r["scene"], r["type"]) for r in samples} != expected:
        raise ValueError("Fit benchmark lacks complete unique scale/scene coverage")
    for r in samples:
        ms, error = r["elapsedMS"], r.get("edgeError")
        if (type(ms) not in (float, int) or not math.isfinite(ms) or ms <= 0 or
                type(r["valid"]) != bool or type(r["proposed"]) != bool):
            raise ValueError("Invalid fit measurement")
        if r["scene"] < 24:
            if r["proposed"] != (error is not None) or r["valid"] and not (
                    r["proposed"] and type(error) in (float, int) and 0 <= error <= 2):
                raise ValueError("Missing proposal or invalid fit error")
            if not pilot and r["proposed"] and not r["valid"]:
                raise ValueError("An incorrect boundary was offered")
        elif r["proposed"] or not r["valid"]:
            raise ValueError("An ambiguous scene was not rejected")
    if not pilot and any(sum(r["valid"] for r in samples if r["scale"] == s and r["scene"] < 24) < 21 for s in (1, 2)):
        raise ValueError("Fewer than 21/24 correct fits on a scale")


def validate_after_flow(directory: Path) -> dict:
    relaunch = directory / "relaunch"
    for folder in [directory, relaunch]:
        for marker in ("checks-blocked.json", "checks-failure.json"):
            if (folder / marker).exists():
                raise ValueError((folder / marker).read_text())
    report = json.loads((directory / "after-flow-checks.json").read_text())
    second = json.loads((relaunch / "relaunch.json").read_text())
    for r in [report, second]:
        if r.get("result") != "passed" or r.get("generalClipboardModified") is not False or r.get("screenCaptureAttempted") is not False:
            raise ValueError("Unverified private after-flow capture or preset relaunch")
    if len(report["checks"]) != len(set(report["checks"])) or not AFTER_FLOW.issubset(report["checks"]):
        raise ValueError("Missing or duplicate after-flow checks")
    if json.loads((directory / "candidate.json").read_text()) != json.loads((relaunch / "candidate.json").read_text()):
        raise ValueError("Relaunch used another bundle")
    png = (directory / "follow-reference.png").read_bytes()
    if second.get("preset") != "mac-dark" or second.get("pixels") != [892, 670] or not png.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("Incorrect relaunch result")
    for name in ("follow-capture-1", "follow-capture-2", "follow-capture-3", "follow-after-reload", "relaunch/follow-relaunch"):
        if (directory / (name + ".png")).read_bytes() != png:
            raise ValueError("Third preset did not persist in " + name)
    switched = (directory / "follow-all-salt.png").read_bytes()
    if switched == png or not switched.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("Changing the preset in the editor menu did not change the next PNG")
    validate_fit(json.loads((directory / "fit-benchmark.json").read_text()))
    validate_fit(json.loads((directory / "fit-hover-pilot.json").read_text()), pilot=True)
    return report


def validate_recording(directory: Path, require_screen: bool = True) -> dict:
    for marker in ("checks-blocked.json", "checks-failure.json"):
        if (directory / marker).exists():
            raise ValueError((directory / marker).read_text())
    report = json.loads((directory / "recording-checks.json").read_text())
    needed = {"recording-four-audio-combinations", "recording-two-sources-single-aac-mix",
              "recording-zero-volume-silence", "recording-pause-video-and-audio-excluded",
              "recording-pause-duration-and-final-frame", "recording-independent-carbon-routing-and-suspension",
              "recording-mic-disabled-does-not-authorize", "recording-mic-denial-and-device-failure-preserve-choice",
              "recording-failed-export-retains-recoverable-source", "recording-atomic-save-and-private-file-clipboard",
              "recording-restart-index-and-delete-boundary", "recording-symlink-and-path-rejection",
              "recording-setup-result-error-minimum-layout", "recording-selection-hides-static-style-actions", "recording-native-save-panel-cancel-keeps-draft",
              "gif-silent-source-and-output", "gif-retry-preserves-source", "gif-mp4-coexistence",
              "gif-player-animation", "gif-native-reduced-motion-and-ax", "gif-atomic-save-and-dual-pasteboard", "gif-symlink-rejection",
              "recording-mode-control-alignment", "gif-hotkey-stop-short-clip", "gif-no-microphone-query", "gif-native-switch-preserves-video", "gif-synthetic-pause-autostop", "gif-bounded-duration",
              "gif-native-preview-copy-save-cancel"}
    needed.update(MEDIA_CHECKS)
    if require_screen:
        needed.update({"recording-handoff-adjust-and-return", "recording-real-own-window-live-stream", "recording-real-controller-pause-resume-save", "recording-real-area-display-4k60", "recording-capture-file-choice-exclusion", "gif-real-silent-pause-and-autostop", "recording-real-hud-state-and-format"})
    if report.get("result") != "passed" or not needed.issubset(report.get("checks", [])):
        raise ValueError("Recording regressions incomplete")
    if report.get("generalClipboardModified") is not False or report.get("hardwareMicrophoneCaptured") is not False:
        raise ValueError("Recording fixture isolation missing")
    rows = report.get("audioModes", [])
    if len(rows) != 5 or {r.get("mode") for r in rows} != set(range(5)):
        raise ValueError("Four audio combinations and zero gain not completed")
    for row in rows:
        if row.get("pausedGreenFrames") != 0 or not 1.85 < row.get("duration", 0) < 2.15 or row.get("audioTracks") != (0 if row["mode"] == 0 else 1):
            raise ValueError("Recording decoded media invalid")
        amplitudes = row.get("amplitudes440_880_2200Hz", [])
        if len(amplitudes) != 3 or not all(math.isfinite(x) for x in amplitudes) or amplitudes[2] >= .015:
            raise ValueError("Pause audio leaked")
        for i, enabled in enumerate([row["mode"] in (1, 3), row["mode"] in (2, 3)]):
            if not (amplitudes[i] > .03 if enabled else amplitudes[i] < .015):
                raise ValueError("Recording source mix does not match switches")
    if require_screen and (report.get("screenCaptureAttempted") is not True or report.get("liveCapture", {}).get("result") != "passed"):
        raise ValueError("Live screen recording skipped or blocked")
    if require_screen:
        live = report["liveCapture"]
        if not 4.94 < live.get("gifSeconds", 0) < 5.06 or not 10 < live.get("gifFrames", 0) <= 50:
            raise ValueError("GIF automatic stop or frame count invalid")
    return report



def validate_quick_recording(directory: Path) -> dict:
    for marker in ("checks-blocked.json", "checks-failure.json"):
        if (directory / marker).exists(): raise ValueError((directory / marker).read_text())
    report=json.loads((directory/"quick-recording-checks.json").read_text())
    needed={"quick-gif-preserves-selection","quick-entry-bypasses-setup","quick-release-starts-countdown","quick-inline-options-and-menu-level","quick-adjust-preserves-range-and-default","quick-drag-stays-in-selection","quick-denial-recovers-inline","quick-cancel-invalidates-old-countdown","quick-window-retains-identity","quick-fullscreen-to-area","quick-explicit-settings-and-start","quick-own-window-produces-video-once","quick-persistent-adjustment-setting","quick-all-eight-handles-and-move","quick-adjustment-return-starts-in-place"}
    if report.get("result")!="passed" or (set(report.get("checks",[]))!=needed or len(report.get("checks",[]))!=len(needed)): raise ValueError("Quick recording checks incomplete")
    if report.get("screenCaptureAttempted") is not True or report.get("generalClipboardModified") is not False or report.get("hardwareMicrophoneCaptured") is not False: raise ValueError("Quick capture fixture isolation missing")
    if report.get("transitions",[]).count("recording")!=1: raise ValueError("Quick flow duplicate or missing recording")
    for name in ["quick-gif.png","quick-ready.png","quick-more.png","quick-adjusted.png","quick-error.png","quick-output.mp4"]:
        if not (directory/name).is_file(): raise ValueError("Quick evidence missing: "+name)
    return report


def self_test() -> None:
    import tempfile
    import unittest

    class ReportTests(unittest.TestCase):
        def setUp(self):
            self.temp = tempfile.TemporaryDirectory(prefix="capture-report-tests-")
            self.addCleanup(self.temp.cleanup)
            self.directory = Path(self.temp.name)
            self.report = {"result": "passed", "checks": ["real-window", "scroll-live-owned-window-and-stitch", *STUDIO_CHECKS, *FLOW_CHECKS, *AFTER_FLOW], "generalClipboardModified": False,
                           "screenCaptureAttempted": True, "ownWindowCapture": {"result": "passed"}}

        def write(self):
            (self.directory / "checks.json").write_text(json.dumps(self.report))
            self.routes = self.directory / "preset-routes.json"
            self.routes.write_text(json.dumps([
                dict(mode=mode, preset="dusk" if mode == "area" else "mac-dark", pixels=[320, 217], pngMatchesReference=True)
                for mode in ["area", "previous", "window", "fullScreen", "scrolling"]]))

        def test_stale_window_preset_fails(self):
            self.write()
            rows = json.loads(self.routes.read_text())
            rows[2]["preset"] = "dusk"
            self.routes.write_text(json.dumps(rows))
            with self.assertRaisesRegex(ValueError, "generated-desktop"):
                validate(self.directory)

        def test_actual_capture_passes(self):
            self.write()
            self.assertEqual(validate(self.directory)["result"], "passed")

        def test_after_flow_requires_the_new_paths(self):
            self.report["checks"].remove("delivery-plain-and-styled-scales")
            self.write()
            with self.assertRaises(ValueError):
                validate(self.directory)

        def test_fit_rejects_partial_denominators_and_wrong_proposals(self):
            rows = [dict(scene=i, type=("bubble", "card", "control", "ambiguous")[min(3, i // 8)],
                         scale=s, proposed=i < 24, valid=True, elapsedMS=1, edgeError=1 if i < 24 else None)
                    for s in (1, 2) for i in range(36)]
            validate_fit(rows)
            for bad in (rows[:-1], rows[:-1] + rows[:1], [dict(rows[0], edgeError=3)] + rows[1:],
                        [dict(rows[0], elapsedMS=False)] + rows[1:], rows[:-1] + [dict(rows[-1], proposed=True)],
                        [dict(r, proposed=False, valid=False, edgeError=None) for r in rows[:4]] + rows[4:]):
                with self.assertRaises(ValueError):
                    validate_fit(bad)
            with self.assertRaises(ValueError):
                validate_fit(rows, pilot=True)

        def test_missing_scroll_does_not_pass(self):
            self.report["checks"].remove("scroll-live-owned-window-and-stitch")
            self.write()
            with self.assertRaises(ValueError):
                validate(self.directory)

        def test_permission_denial_cannot_pass(self):
            self.report.update(screenCaptureAttempted=False, ownWindowCapture={"result": "permission-required"})
            self.write()
            with self.assertRaises(ValueError):
                validate(self.directory)

        def test_skip_cannot_pass(self):
            self.report.update(screenCaptureAttempted=False, ownWindowCapture={"result": "not-requested"})
            self.write()
            with self.assertRaises(ValueError):
                validate(self.directory)

        def test_failure_or_block_overrides_stale_pass(self):
            self.write()
            for marker in ("checks-blocked.json", "checks-failure.json"):
                with self.subTest(marker=marker):
                    path = self.directory / marker
                    path.write_text('{"result":"blocked"}')
                    with self.assertRaises(ValueError):
                        validate(self.directory)
                    path.unlink()

        def test_missing_report_cannot_pass(self):
            with self.assertRaises(FileNotFoundError):
                validate(self.directory)

        def test_studio_cannot_skip_popup_alignment(self):
            self.report["checks"].remove("studio-row-ink-and-hit-targets")
            self.write()
            with self.assertRaises(ValueError):
                validate(self.directory)

        def test_offline_workflow_requires_isolation(self):
            self.report["screenCaptureAttempted"] = False
            path = self.directory / "workflow-checks.json"
            path.write_text(json.dumps(self.report))
            self.assertEqual(validate(self.directory, True)["result"], "passed")
            self.report["generalClipboardModified"] = True
            path.write_text(json.dumps(self.report))
            with self.assertRaises(ValueError):
                validate(self.directory, True)

        def test_editor_requires_complete_mouse_event_evidence(self):
            report = {"result": "passed", "inputMode": "local-mouse-events", "previewReused": True,
                      "editsUnchanged": True, "generalClipboardModified": False, "screenCaptureAttempted": False,
                      "sourcePixels": [3840, 2160],
                      "measurements": [{"cycle": cycle, "tab": tab, "milliseconds": 18, "hitOffset": EDITOR_OFFSETS[cycle]} for cycle in range(6)
                                       for tab in ["背景", "标注", "布局", "效果", "导出"]]}
            path = self.directory / "editor-performance.json"
            path.write_text(json.dumps(report))
            self.assertEqual(validate(self.directory, editor_tabs=True)["result"], "passed")
            for changes in [{"inputMode": "binding"}, {"previewReused": False},
                            {"measurements": report["measurements"][:-1] + [report["measurements"][0]]}]:
                with self.subTest(changes=changes):
                    path.write_text(json.dumps(dict(report, **changes)))
                    with self.assertRaises(ValueError):
                        validate(self.directory, editor_tabs=True)

        def test_editor_rejects_stalls_and_fake_or_missing_measurements(self):
            ok = [19] * 30
            for bad in ([], ok[:-1], [0], [False], [None], [float("nan")], [float("inf")], [500], [55, 58]):
                with self.subTest(bad=bad), self.assertRaises(ValueError):
                    check_latency(bad + ok[len(bad):] if 0 < len(bad) < 29 else bad, "editor")
            self.assertEqual(check_latency([100, 50] + ok[2:], "editor")["p95Milliseconds"], 50)

        def test_login_fixture_requires_isolation_and_complete_checks(self):
            report = {"result": "passed", "checks": [f"login-{i}" for i in range(7)],
                      "generalClipboardModified": False, "screenCaptureAttempted": False, "systemLoginItemModified": False}
            path = self.directory / "login-checks.json"
            path.write_text(json.dumps(report))
            self.assertEqual(validate(self.directory, login_items=True)["result"], "passed")
            for changes in [{"systemLoginItemModified": True}, {"checks": []}, {"result": "blocked"}]:
                path.write_text(json.dumps(dict(report, **changes)))
                with self.assertRaises(ValueError):
                    validate(self.directory, login_items=True)

        def test_recording_requires_complete_sources_and_no_paused_signal(self):
            checks = [*MEDIA_CHECKS, "recording-handoff-adjust-and-return", "recording-four-audio-combinations", "recording-two-sources-single-aac-mix", "recording-zero-volume-silence", "recording-pause-video-and-audio-excluded", "recording-pause-duration-and-final-frame", "recording-independent-carbon-routing-and-suspension", "recording-mic-disabled-does-not-authorize", "recording-mic-denial-and-device-failure-preserve-choice", "recording-failed-export-retains-recoverable-source", "recording-atomic-save-and-private-file-clipboard", "recording-restart-index-and-delete-boundary", "recording-symlink-and-path-rejection", "recording-setup-result-error-minimum-layout", "recording-selection-hides-static-style-actions", "recording-native-save-panel-cancel-keeps-draft",
              "gif-silent-source-and-output", "gif-retry-preserves-source", "gif-mp4-coexistence",
              "gif-player-animation", "gif-native-reduced-motion-and-ax", "gif-atomic-save-and-dual-pasteboard", "gif-symlink-rejection",
              "recording-mode-control-alignment", "gif-hotkey-stop-short-clip", "gif-no-microphone-query", "gif-native-switch-preserves-video", "gif-synthetic-pause-autostop", "gif-bounded-duration",
              "gif-native-preview-copy-save-cancel", "recording-real-own-window-live-stream", "recording-real-controller-pause-resume-save", "recording-real-area-display-4k60", "recording-capture-file-choice-exclusion", "gif-real-silent-pause-and-autostop", "recording-real-hud-state-and-format"]
            report = {"result":"passed", "checks":checks, "generalClipboardModified":False, "hardwareMicrophoneCaptured":False, "screenCaptureAttempted":True, "liveCapture":{"result":"passed","gifSeconds":5,"gifFrames":50}, "audioModes":[{"mode":i,"duration":2,"pausedGreenFrames":0,"audioTracks":0 if i==0 else 1,"amplitudes440_880_2200Hz":[.1 if i in (1,3) else 0,.1 if i in (2,3) else 0,0]} for i in range(5)]}
            path = self.directory / "recording-checks.json"
            path.write_text(json.dumps(report))
            self.assertEqual(validate_recording(self.directory)["result"], "passed")
            for change in [{"audioModes":report["audioModes"][:4]}, {"checks":checks[:-1]}, {"checks":checks[1:]}, {"screenCaptureAttempted":False}, {"hardwareMicrophoneCaptured":True}, {"liveCapture":{"result":"blocked"}},{"liveCapture":{"result":"passed","gifSeconds":6,"gifFrames":50}}]:
                path.write_text(json.dumps(dict(report, **change)))
                with self.assertRaises(ValueError): validate_recording(self.directory)
            report["audioModes"][3]["amplitudes440_880_2200Hz"][2]=.1
            path.write_text(json.dumps(report))
            with self.assertRaises(ValueError): validate_recording(self.directory)

        def test_quick_recording_rejects_missing_steps_duplicates_or_skipped_capture(self):
            checks=["quick-gif-preserves-selection","quick-entry-bypasses-setup","quick-release-starts-countdown","quick-inline-options-and-menu-level","quick-adjust-preserves-range-and-default","quick-drag-stays-in-selection","quick-denial-recovers-inline","quick-cancel-invalidates-old-countdown","quick-window-retains-identity","quick-fullscreen-to-area","quick-explicit-settings-and-start","quick-own-window-produces-video-once","quick-persistent-adjustment-setting","quick-all-eight-handles-and-move","quick-adjustment-return-starts-in-place"]
            report={"result":"passed","checks":checks,"transitions":["selecting","countdown","recording","completed"],"screenCaptureAttempted":True,"generalClipboardModified":False,"hardwareMicrophoneCaptured":False}
            for name in ["quick-gif.png","quick-ready.png","quick-more.png","quick-adjusted.png","quick-error.png","quick-output.mp4"]: (self.directory/name).write_bytes(b"report-validator-fixture")
            path=self.directory/"quick-recording-checks.json";path.write_text(json.dumps(report))
            self.assertEqual(validate_quick_recording(self.directory)["result"],"passed")
            for change in [{"checks":checks[:-1]},{"checks":checks+[checks[0]]},{"transitions":["recording","recording"]},{"screenCaptureAttempted":False},{"hardwareMicrophoneCaptured":True}]:
                path.write_text(json.dumps(dict(report,**change)))
                with self.assertRaises(ValueError): validate_quick_recording(self.directory)
            path.write_text(json.dumps(report));(self.directory/"quick-output.mp4").unlink()
            with self.assertRaises(ValueError): validate_quick_recording(self.directory)

    result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(ReportTests))
    if not result.wasSuccessful():
        raise SystemExit(1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", type=Path)
    parser.add_argument("--workflow-only", action="store_true")
    parser.add_argument("--after-flow", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--editor-tabs", action="store_true")
    parser.add_argument("--login-items", action="store_true")
    parser.add_argument("--quick-recording", action="store_true")
    parser.add_argument("--recording", action="store_true")
    parser.add_argument("--recording-offline", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    elif args.directory:
        if args.after_flow:
            report = validate_after_flow(args.directory)
        elif args.quick_recording:
            report = validate_quick_recording(args.directory)
        elif args.recording or args.recording_offline:
            report = validate_recording(args.directory, not args.recording_offline)
        else:
            report = validate(args.directory, args.workflow_only, args.editor_tabs, args.login_items)
        print(f"Native report verified: {len(report.get('measurements', report.get('checks', [])))} checks")
    else:
        parser.error("directory or --self-test is required")
