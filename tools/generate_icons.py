#!/usr/bin/env python3
"""从 resource/favoricon.png 生成各平台应用图标。

母图是直角的 OlivOS 脸谱（OlivOS logo）。应用从外面看的图标按 OlivOS
脸谱网站默认值（百分比模式 36%，100% 为边长一半）切圆角，圆角外透明。
iOS 图标保持满幅不透明，由系统裁切圆角（App Store 要求无 alpha）。

用法（仓库根目录）：
    python tools/generate_icons.py

依赖 Pillow：pip install pillow
"""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageOps

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "resource" / "favoricon.png"
REMOTE_BADGE = ROOT / "resource" / "remote_launcher_badge.png"

# 与 https://avatar.olivos.run 默认的圆角百分比一致（100% = 边长一半）。
CORNER_RADIUS_PCT = 36

ANDROID_ICONS = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}

# 远程版徽章位置以 xxxhdpi（192）图标为基准，其他尺寸按比例缩放。
REMOTE_BADGE_BASE_SIZE = 192
REMOTE_BADGE_POSITION = (17, 109)

WINDOWS_ICON = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
BRANDING_ICON = ROOT / "assets" / "branding" / "olivos.png"
WINDOWS_SIZES = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]


def load_source() -> Image.Image:
    if not SOURCE.exists():
        raise SystemExit(f"找不到源图标：{SOURCE}")
    with Image.open(SOURCE) as image:
        source = image.convert("RGBA")

    if source.width != source.height:
        side = min(source.width, source.height)
        source = ImageOps.fit(source, (side, side), method=Image.Resampling.LANCZOS)

    # 源图若带透明像素，先压到角落的底色上，保证后续圆角遮罩之外全是透明。
    alpha_min, _ = source.getchannel("A").getextrema()
    if alpha_min < 255:
        background = Image.new("RGBA", source.size, source.getpixel((0, 0)))
        background.alpha_composite(source)
        source = background
    return source


def with_rounded_corners(source: Image.Image) -> Image.Image:
    """按网站默认的百分比圆角裁出透明圆角。"""
    side = source.width
    radius = side * CORNER_RADIUS_PCT / 200.0
    # 超采样绘制遮罩，避免大尺寸图标圆角出现锯齿。
    scale = 4
    mask = Image.new("L", (side * scale, side * scale), 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle(
        [0, 0, side * scale - 1, side * scale - 1],
        radius=radius * scale,
        fill=255,
    )
    mask = mask.resize((side, side), Image.Resampling.LANCZOS)
    rounded = source.copy()
    rounded.putalpha(mask)
    return rounded


def with_remote_badge(image: Image.Image) -> Image.Image:
    """在已缩放到目标尺寸的圆角图标左下角叠加远程版徽章。"""
    if not REMOTE_BADGE.exists():
        raise SystemExit(f"找不到远程版徽章：{REMOTE_BADGE}")
    with Image.open(REMOTE_BADGE) as badge_image:
        badge = badge_image.convert("RGBA")
    scale = image.width / REMOTE_BADGE_BASE_SIZE
    badge_size = max(1, round(badge.width * scale))
    badge = badge.resize((badge_size, badge_size), Image.Resampling.LANCZOS)
    x = round(REMOTE_BADGE_POSITION[0] * scale)
    y = round(REMOTE_BADGE_POSITION[1] * scale)
    result = image.copy()
    result.alpha_composite(badge, (x, y))
    return result


def resized(source: Image.Image, size: int, *, opaque: bool = False) -> Image.Image:
    image = source.convert("RGB" if opaque else "RGBA")
    return image.resize((size, size), Image.Resampling.LANCZOS)


def generate_android(source: Image.Image) -> None:
    base = ROOT / "android" / "app" / "src" / "main" / "res"
    remote_base = ROOT / "android" / "app" / "src" / "remote" / "res"
    for folder, size in ANDROID_ICONS.items():
        target = base / folder / "ic_launcher.png"
        target.parent.mkdir(parents=True, exist_ok=True)
        resized(source, size).save(target, optimize=True)
        print(f"android  {target.relative_to(ROOT)}  {size}x{size}")

        remote_target = remote_base / folder / "ic_launcher_remote.png"
        remote_target.parent.mkdir(parents=True, exist_ok=True)
        with_remote_badge(resized(source, size)).save(remote_target, optimize=True)
        print(f"android  {remote_target.relative_to(ROOT)}  {size}x{size}")


def generate_from_contents(source: Image.Image, contents: Path, opaque: bool) -> None:
    data = json.loads(contents.read_text(encoding="utf-8"))
    written: dict[str, int] = {}
    for entry in data.get("images", []):
        filename = entry.get("filename")
        size_text = entry.get("size")
        scale_text = entry.get("scale")
        if not filename or not size_text or not scale_text:
            continue
        base_size = float(size_text.split("x", 1)[0])
        scale = int(scale_text.removesuffix("x"))
        pixels = round(base_size * scale)
        previous = written.get(filename)
        if previous is not None and previous != pixels:
            raise ValueError(f"{filename} 需要两种尺寸：{previous} 与 {pixels}")
        written[filename] = pixels

    for filename, pixels in written.items():
        target = contents.parent / filename
        resized(source, pixels, opaque=opaque).save(target, optimize=True)
        print(f"asset    {target.relative_to(ROOT)}  {pixels}x{pixels}")


def generate_windows(source: Image.Image) -> None:
    WINDOWS_ICON.parent.mkdir(parents=True, exist_ok=True)
    source.save(WINDOWS_ICON, format="ICO", sizes=WINDOWS_SIZES)
    with Image.open(WINDOWS_ICON) as image:
        actual = sorted(image.info.get("sizes", []))
    print(f"windows  {WINDOWS_ICON.relative_to(ROOT)}  {actual}")


def main() -> None:
    raw = load_source()
    rounded = with_rounded_corners(raw)
    print(
        f"source   {SOURCE.relative_to(ROOT)}  {raw.width}x{raw.height}  "
        f"corner {CORNER_RADIUS_PCT}%"
    )

    BRANDING_ICON.parent.mkdir(parents=True, exist_ok=True)
    resized(rounded, 256).save(BRANDING_ICON, optimize=True)
    print(f"branding {BRANDING_ICON.relative_to(ROOT)}  256x256")

    generate_android(rounded)
    # iOS 图标由系统统一裁切圆角，源文件必须满幅不透明。
    generate_from_contents(
        raw,
        ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset" / "Contents.json",
        opaque=True,
    )
    generate_from_contents(
        rounded,
        ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset" / "Contents.json",
        opaque=False,
    )
    generate_windows(rounded)


if __name__ == "__main__":
    main()
