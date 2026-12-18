#!/usr/bin/env python3
"""Collect the actual native UI for review. An empty review never qualifies a candidate."""
import argparse
import html
import json
from pathlib import Path
import plistlib
import re
import runpy
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
native = runpy.run_path(str(ROOT / "scripts/check-native-report.py"))
# Paths are relative to one isolated run. Required states cannot disappear from
# review just because a view stopped producing screenshots.
SCENES = {
    "预设记忆与重启": "native/follow-editor native/follow-menu native/follow-library native/follow-reference native/follow-capture-1 native/follow-capture-2 native/follow-capture-3 native/follow-after-reload native/relaunch/follow-relaunch native/follow-all-salt",
    "版本反馈与三种成品": "native/delivery-mask native/delivery-plain native/delivery-plain-editor native/delivery-styled-pixels native/delivery-plain-pixels native/delivery-original-pixels",
    "拖选平移与按需贴合": "native/selection-hold-space native/fit-bubble native/fit-card native/fit-control native/fit-ambiguous native/fit-preview native/fit-rejected",
    "逐行定位与遮码": "native/reader-row native/reader-narrow native/reader-code native/reader-duplicate-code native/privacy-code-manual native/privacy-code-result",
    "对照图、长图与置顶": "native/recent-compare native/compare-styled native/compare-plain native/scroll-trim-light native/scroll-trim-dark native/scroll-trim-result native/pins-hidden",
    "预选与精确框选": "native/window-preview native/frozen-window-locked native/selection-adjustment native/selection-narrow",
    "浮条、尺寸与取色": "native/selection-moved-toolbar native/selection-corners native/selection-pixels native/selection-loupe native/selection-record-return",
    "强调和隐私": "native/selection-spotlight native/selection-callout native/selection-watermark native/selection-brush-narrow native/privacy-review native/privacy-strengthen native/privacy-error native/privacy-omissions native/privacy-empty",
    "截后版本与图库": "native/thumbnail-modified-light native/thumbnail-modified-dark native/thumbnail-copied-light native/thumbnail-copied-dark native/library-selection-light native/library-selection-dark native/library-media-light native/library-media-dark",
    "演示、交接和裁剪": "live/recording-clip-minimum live/recording-clip-gif-dark live/recording-meter-muted live/recording-demo-frame live/recording-handoff",
    "标注与命中": "native/selection-arrow-hover native/selection-arrow-selected native/selection-ink-group native/selection-arrow-narrow native/selection-ink-appearance",
    "样式、识别与错误": "native/selection-custom-style native/selection-narrow-palette native/selection-reader-detail native/selection-write-error",
    "滚动与恢复": "native/scroll-live native/scroll-bidirectional native/scroll-running-light native/scroll-paused-dark native/scroll-missing-light native/scroll-seam-dark",
    "编辑器与切页": "native/editor-light native/editor-dark editor-compact/tab-标注 editor-standard/tab-导出",
    "菜单与设置": "native/menu native/v030-settings native/v030-settings-minimum-dark native/guide-search native/studio-row",
    "截后与找回": "native/thumbnail native/compact-presets native/compact-library native/compact-pin native/compact-collage",
    "录制选区与错误": "quick/quick-ready quick/quick-adjusted quick/quick-gif quick/quick-more quick/quick-error",
    "录制、暂停与返回": "live/recording-hud live/recording-paused live/gif-paused live/gif-resumed live/recording-result live/gif-result-minimum",
}
DESKTOP = {"status-menu-settings", "shortcut-escape", "shortcut-rebind", "global-capture-and-cancel",
           "global-capture-return-private-copy", "global-record-selection-return", "global-stop-silent-gif",
           "overlay-not-in-gif", "accessibility-preview-and-transport", "recent-gif-private-copy"}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def read(path):
    return json.loads(path.read_text())


def evidence(run):
    require(run.parent == ROOT / "artifacts" and re.fullmatch(r"verify-[A-Za-z0-9-]+", run.name), "Invalid run")
    app = ROOT / ".build" / run.name / "Capture.app"
    scan = read(run / "privacy-scan.json")
    require(scan["result"] == "passed" and scan["binaryChecked"], "Missing binary privacy scan")
    core = (run / "core.log").read_text()
    require(re.search(r"Test run with [1-9]\d* tests in .* passed after",core), "Missing successful core test run")
    for validator in ("report-validator", "experience-validator"):
        require((run / (validator+".log")).read_text().strip().endswith("OK"), "Missing "+validator)

    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    identity = dict(candidate=run.name, version=info["CFBundleShortVersionString"], build=info["CFBundleVersion"])
    require(read(run / "built.json") == identity, "Candidate identity changed")
    executable = app / "Contents/MacOS/Capture"
    started = (run / "built.json").stat().st_mtime_ns
    require(executable.stat().st_mtime_ns <= started, "Executable changed after checks began")
    for suite in ("workflow", "login-items", "native", "native/relaunch", "editor-standard", "editor-compact", "desktop", "quick", "live"):
        folder = run / suite
        require(read(folder / "candidate.json") == identity, f"{suite}: wrong application bundle")
        for item in folder.iterdir():
            if item.suffix in (".json", ".png"):
                require(not item.is_symlink() and item.stat().st_mtime_ns >= started, f"{suite}: stale {item.name}")
        for failure in ("checks-failure.json", "checks-blocked.json"):
            require(not (folder / failure).exists(), f"{suite}: {failure}")
    check = native["validate"]
    check(run / "workflow", workflow_only=True)
    check(run / "login-items", login_items=True)
    check(run / "native")
    native["validate_after_flow"](run / "native")
    native["validate_recording"](run / "live")
    native["validate_quick_recording"](run / "quick")
    scroll = read(run / "native/scroll-live-checks.json")
    require(scroll["result"] == "passed" and scroll["cancelled"] and scroll["escape"]
            and len(scroll["mouseHits"]) >= 5 and scroll["injectedSteps"] > 0, "Incomplete scroll evidence")
    clip = read(run / "live/recording-flow.json")
    require(clip["realMicrophone"] is False and clip["keyboardListener"] is False
            and clip["mp4Frames"] > 0 and clip["outsideFrames"] == 0 and clip["gifFrameCount"] > 1
            and len({clip["original"], clip["mp4"], clip["gif"]}) == 3, "Incomplete clip evidence")
    d = read(run / "desktop/desktop-controls.json")
    require(d.get("result") == "passed" and DESKTOP.issubset(d["checks"])
            and d.get("hardwareMicrophoneCaptured") is False and d.get("generalClipboardModified") is False,
            "Missing desktop or isolation evidence")
    performance = {}
    for mode, size in [("standard", [1120, 760]), ("compact", [900, 640])]:
        r = check(run / ("editor-" + mode), editor_tabs=True)
        require(r.get("windowPoints") == size, "Wrong editor size: " + mode)
        performance[mode] = r["latency"]
    moves = read(run / "native/selection-interactions.json")
    require(moves.get("sourcePixels") == [3840,2160] and moves.get("inputMode") == "local-mouse-events"
            and moves.get("hoverRoute") == "mouseMoved" and moves.get("dragRoute") == "sendEvent"
            and moves.get("nativeDraws", 0) >= 60, "Missing real 4K event or draw evidence")
    for group in ("hoverMS", "dragMS"):
        performance[group] = native["check_latency"](moves[group], group)
    return identity, performance


def gallery(run):
    names = set()
    groups = {}
    for title, paths in SCENES.items():
        groups[title] = [p + ".png" for p in paths.split()]
        names.update(groups[title])
    for name in names:
        p = run / name
        with p.open("rb") as f:
            require(f.read(8) == b"\x89PNG\r\n\x1a\n" and p.stat().st_size > 256, "Invalid render: " + name)
    extras = sorted(str(p.relative_to(run)) for p in run.glob("*/*.png")
                    if str(p.relative_to(run)) not in names and p.parent.name != "workflow")
    if extras:
        groups["其余实际状态"] = extras
    return groups


def collect(run):
    identity, timings = evidence(run)
    groups = gallery(run)
    review = dict(**identity, result="pending", groups={})
    lines = ['<!doctype html><html lang="zh-CN"><meta charset=utf-8><title>Capture · 体验复核</title>',
             '<style>body{margin:4%;font:15px/1.5 system-ui;background:#f1f4fa;color:#1c2941}section{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,460px),1fr));gap:24px}img{width:100%;object-fit:contain;max-height:530px}a{display:grid;align-content:center;gap:8px;text-decoration:none;color:#2544b1}h2{margin:40px 0 16px}</style>',
             '<h1>Capture · ' + html.escape(run.name) + '</h1><p>点图检查原像素；核对边缘、主操作、焦点、错误恢复。评审填写到同目录 experience-review.json。</p>',
             '<pre>' + html.escape(json.dumps(timings, indent=2)) + '</pre>']
    for group, paths in groups.items():
        lines.append(f"<h2>{group}</h2><section>")
        review["groups"][group] = dict(result="pending", visual="", interaction="", images=paths)
        for p in paths:
            path = html.escape(p)
            lines.append(f'<a href="{path}" target="_blank"><img loading="lazy" src="{path}" alt="{path}">{path}</a>')
        lines.append("</section>")
    (run / "review.html").write_text("\n".join(lines) + "</html>")
    path = run / "experience-review.json"
    if not path.exists():
        path.write_text(json.dumps(review, ensure_ascii=False, indent=2) + "\n")
    print("Ready for visual and interaction review (NOT approved):", run / "review.html")


def reviewed(report, identity, groups):
    require(all(report.get(k) == v for k, v in identity.items()), "Review is not for this candidate")
    require(report.get("result") == "passed" and set(report["groups"]) == set(groups), "Review incomplete")
    for group, images in groups.items():
        row = report["groups"][group]
        require(row["result"] == "passed" and row["images"] == images, f"{group}: unreviewed or changed images")
        for key in ("visual", "interaction"):
            require(isinstance(row[key], str) and row[key].strip(), f"{group}: missing {key} observation")


def verify(run):
    identity, timings = evidence(run)
    path = run / "experience-review.json"
    groups = gallery(run)
    reviewed(read(path), identity, groups)
    for p in [*run.glob("*/*"), *run.glob("native/relaunch/*")]:
        if p.suffix in (".png", ".json"):
            require(p.stat().st_mtime_ns <= path.stat().st_mtime_ns, "Evidence changed after review: " + p.name)
    subprocess.run(["python3", str(ROOT / "scripts/signing.py"), "verify",
                    str(ROOT / ".build" / run.name / "Capture.app")], check=True, stdout=subprocess.DEVNULL)
    print("Functional and experience gates passed for", run.name, timings)


class GateTests(unittest.TestCase):
    def test_review_cannot_be_automatic_or_reused(self):
        groups = {"选区": ["a.png"]}
        identity = {"candidate": "verify-A", "version": "0.14.0", "build": "29"}
        row = dict(visual="边缘留白一致", interaction="按 Esc 返回", images=["a.png"], result="passed")
        report = dict(**identity, result="passed", groups={"选区": row})
        reviewed(report, identity, groups)
        for change in ({"result": "pending"}, {"candidate": "verify-B"}, {"groups": {}}):
            with self.assertRaises(ValueError):
                reviewed(dict(report, **change), identity, groups)
        for change in ({"images": ["b.png"]}, {"result": "pending"}, {"visual": " "}, {"interaction": ""}):
            with self.assertRaises(ValueError):
                reviewed(dict(report, groups={"选区": dict(row, **change)}), identity, groups)

    def test_empty_gallery_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(FileNotFoundError):
                gallery(Path(tmp))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", nargs="?", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--self-test", action="store_true")
    mode.add_argument("--collect", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=["check-experience"], verbosity=2)
    elif args.run:
        (collect if args.collect else verify)(args.run.resolve())
    else:
        parser.error("Provide artifacts/verify-… or use --self-test")
