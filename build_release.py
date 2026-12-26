"""配布用 zip を 配布 フォルダに作る: python build_release.py"""
import pathlib, zipfile
VER = "1.4.1"
here = pathlib.Path(__file__).resolve().parent
assert f"トラッキング v{VER}" in (here / "@トラッキング.anm2").read_text("utf-8"), "anm2 の版が違う"
text = (here / "配布用_はじめにお読みください.txt").read_text("utf-8")
assert f"v{VER}" in text, "説明の版が違う"
crlf = lambda s: s.replace("\n", "\r\n")
out = here / "配布" / f"TrackingTool_v{VER}.zip"          # GitHub では日本語のファイル名が崩れる
out.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for f in ("@トラッキング.anm2", "trk_core.lua", "trk_host.lua", "LICENSE"):
        z.write(here / f, "Script/Tracking/" + (f if f != "LICENSE" else "LICENSE.txt"))
    z.writestr("package.ini", crlf(f"[package]\nid=TrackingTool.ja\nname=トラッキング\ninformation=トラッキング v{VER}\n").encode("utf-8"))
    z.writestr("package.txt", crlf(text).encode("utf-8"))
    z.writestr("はじめにお読みください.txt", crlf(text).encode("utf-8-sig"))
print(out, out.stat().st_size, "bytes")
