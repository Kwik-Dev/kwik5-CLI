#!/usr/bin/env python3
"""Composite the icons a `kwik icon` manifest names.

This is the *dumb* half of `kwik icon` (SPEC.md §29, docs/ICONS.md §4). It never
decides a size, a filename or a target: the Lua side owns the catalog and freezes
it in ``icons.json``, and this script obeys it. What it does own is the pixel
work a thin Go host must not grow: writing layered PSDs (``psd_tools``) and
resampling/masking images (``Pillow``).

Usage::

    create_icons.py new    --source SRC --out DIR --manifest DIR/icons.json
    create_icons.py render --out DIR --manifest DIR/icons.json
    create_icons.py inspect --psd FILE

``new`` places the source artwork into the master PSDs (reserved layer names:
``background``, ``icon``, ``foreground``, ``splash``; a ``_`` prefix is a guide
and is ignored), then renders every output in the manifest. ``render`` re-opens
those PSDs — which is what makes "refine in Photoshop, then re-run" work — and
re-renders the same outputs. ``inspect`` prints ``{size, layers}`` as JSON so the
test suite can assert the layer contract without a PSD reader in Lua.

Exit codes: 0 ok, 2 usage, 3 bad input (unreadable source, missing ``icon``
layer, missing master), 4 toolchain (psd_tools/Pillow/iconutil).
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

try:
    import numpy as np
    from PIL import Image, ImageChops, ImageDraw
    from psd_tools import PSDImage
    from psd_tools.api.layers import Group
except ImportError as exc:  # pragma: no cover - the CLI diagnoses this as exit 8
    print("kwik icon needs Pillow, numpy and psd-tools: %s" % exc, file=sys.stderr)
    print("install them: pip3 install pillow numpy psd-tools", file=sys.stderr)
    raise SystemExit(4)

RESERVED = ("background", "icon", "foreground", "splash")
SS = 4  # supersampling factor for masks


class InputError(Exception):
    """A diagnosed bad input (exit 3)."""


# ---------------------------------------------------------------------------
# resampling and masks
# ---------------------------------------------------------------------------


def _premultiplied(img: Image.Image) -> Image.Image:
    arr = np.asarray(img.convert("RGBA")).astype(np.float32) / 255.0
    arr[..., :3] *= arr[..., 3:4]
    return Image.fromarray((arr * 255.0).clip(0, 255).astype(np.uint8))


def _unpremultiplied(img: Image.Image) -> Image.Image:
    arr = np.asarray(img.convert("RGBA")).astype(np.float32)
    alpha = arr[..., 3:4]
    rgb = np.divide(arr[..., :3] * 255.0, np.maximum(alpha, 1.0), out=np.zeros_like(arr[..., :3]),
                    where=alpha > 0)
    out = np.concatenate([rgb.clip(0, 255), alpha], axis=-1)
    return Image.fromarray(out.clip(0, 255).astype(np.uint8))


def resize(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    """LANCZOS resize with an alpha premultiply.

    Straight RGBA resampling dark fringes every edge against transparency — the
    classic hand-rolled icon-cut bug. Premultiply, resample, divide back.
    """
    if img.size == size:
        return img.convert("RGBA")
    pre = _premultiplied(img).resize(size, Image.LANCZOS)
    return _unpremultiplied(pre)


def _squircle(size: tuple[int, int]) -> Image.Image:
    """A superellipse (|x|^4 + |y|^4 <= 1), the macOS icon silhouette."""
    w, h = size[0] * SS, size[1] * SS
    y, x = np.ogrid[-1:1:complex(h), -1:1:complex(w)]
    inside = (np.abs(x) ** 4 + np.abs(y) ** 4) <= 1.0
    mask = Image.fromarray((inside * 255).astype(np.uint8), mode="L")
    return mask.resize(size, Image.LANCZOS)


def mask_image(img: Image.Image, kind: str | None, radius_pct: float) -> Image.Image:
    if not kind or kind == "none":
        return img
    w, h = img.size
    big = Image.new("L", (w * SS, h * SS), 0)
    draw = ImageDraw.Draw(big)
    box = [0, 0, w * SS - 1, h * SS - 1]
    if kind == "circle":
        draw.ellipse(box, fill=255)
        mask = big.resize(img.size, Image.LANCZOS)
    elif kind == "squircle":
        mask = _squircle(img.size)
    else:  # rounded
        r = max(0, min(w, h) * SS * float(radius_pct) / 100.0)
        draw.rounded_rectangle(box, radius=int(round(r)), fill=255)
        mask = big.resize(img.size, Image.LANCZOS)
    out = img.copy()
    out.putalpha(ImageChops.multiply(img.convert("RGBA").getchannel("A"), mask))
    return out


def flatten(img: Image.Image, color: str | None) -> Image.Image:
    """Composite onto a solid colour and drop alpha (what iOS requires)."""
    if not color:
        return img.convert("RGBA")
    rgba = img.convert("RGBA")
    base = Image.new("RGBA", rgba.size, color)
    return Image.alpha_composite(base, rgba).convert("RGBA")


def solid(size: tuple[int, int], color: str) -> Image.Image:
    return Image.new("RGBA", size, color)


# ---------------------------------------------------------------------------
# placement
# ---------------------------------------------------------------------------


def load_source(path: str) -> Image.Image:
    if not os.path.isfile(path):
        raise InputError("source image not found: %s" % path)
    try:
        if path.lower().endswith(".psd"):
            psd = PSDImage.open(path)
            img = psd.composite()
            if img is None:
                raise InputError("source PSD has no composite: %s" % path)
            return img.convert("RGBA")
        return Image.open(path).convert("RGBA")
    except InputError:
        raise
    except Exception as exc:
        raise InputError("cannot read %s: %s" % (path, exc))


def fill_background(opts: dict, size: tuple[int, int]) -> Image.Image | None:
    bg = opts.get("background") or "none"
    if bg == "none":
        return None
    if bg.startswith("#"):
        return solid(size, bg)
    if os.path.isfile(bg):
        return place(load_source(bg), size, "cover", 0)
    raise InputError("background %r is neither a colour nor an image" % bg)


def place(src: Image.Image, size: tuple[int, int], fit: str, padding_pct: float) -> Image.Image:
    """Compose the artwork onto a transparent canvas of `size`."""
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    w, h = size
    if fit == "none":
        art = resize(src, (w, h))
        canvas.alpha_composite(art, (0, 0))
        return canvas

    inset = max(0.0, min(45.0, float(padding_pct))) / 100.0
    inner_w = max(1, int(round(w * (1 - 2 * inset))))
    inner_h = max(1, int(round(h * (1 - 2 * inset))))
    src_w, src_h = src.size
    if fit == "stretch":
        art = resize(src, (inner_w, inner_h))
        canvas.alpha_composite(art, ((w - inner_w) // 2, (h - inner_h) // 2))
        return canvas

    if fit == "cover":
        # `cover` fills the CANVAS (padding does not apply, or the "fill" would
        # be a band of transparency on two sides): scale to cover, then crop the
        # overflow symmetrically.
        scale = max(w / src_w, h / src_h)
        art_w = max(w, int(round(src_w * scale)))
        art_h = max(h, int(round(src_h * scale)))
        art = resize(src, (art_w, art_h))
        left = (art_w - w) // 2
        top = (art_h - h) // 2
        canvas.alpha_composite(art.crop((left, top, left + w, top + h)), (0, 0))
        return canvas

    scale = min(inner_w / src_w, inner_h / src_h)
    art_w = max(1, int(round(src_w * scale)))
    art_h = max(1, int(round(src_h * scale)))
    art = resize(src, (art_w, art_h))
    canvas.alpha_composite(art, ((w - art_w) // 2, (h - art_h) // 2))
    return canvas


# ---------------------------------------------------------------------------
# PSD masters
# ---------------------------------------------------------------------------


def _guides(size: tuple[int, int], safe_zone: int, canvas_dp: int) -> list[Image.Image]:
    """Transparent layers that document the Android safe zone in the PSD."""
    w, h = size
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    margin = int(round(w * (canvas_dp - safe_zone) / 2.0 / canvas_dp))
    d.rectangle([margin, margin, w - margin, h - margin], outline=(255, 0, 255, 160), width=max(1, w // 256))
    d.ellipse([margin, margin, w - margin, h - margin], outline=(0, 200, 255, 120), width=max(1, w // 256))
    return [layer]


def build_masters(doc: dict) -> dict[str, PSDImage.PSDImage]:
    opts = doc.get("options") or {}
    master = doc.get("master") or {"width": 1024, "height": 1024}
    size = (int(master["width"]), int(master["height"]))
    src = load_source(doc["source"])

    bg = fill_background(opts, size)
    art = place(src, size, opts.get("fit", "contain"), opts.get("padding", 10))
    if opts.get("foreground"):
        fg = place(load_source(opts["foreground"]), size, "contain", opts.get("padding", 10))
    else:
        fg = None

    layers: list[tuple[str, Image.Image]] = []
    if bg is not None:
        layers.append(("background", bg))
    layers.append(("icon", art))
    if fg is not None:
        layers.append(("foreground", fg))

    masters = {doc["masters"]["icon"]: _write_psd(size, layers, doc, safe_zone=True)}

    if doc["masters"].get("splash"):
        ssize = (int(doc.get("splashMaster", 1536)), int(doc.get("splashMaster", 1536)))
        s_bg = fill_background(opts, ssize) or solid(ssize, "#ffffff")
        if opts.get("splash"):
            s_art = place(load_source(opts["splash"]), ssize, "contain", opts.get("padding", 10))
        else:
            s_art = _scaled_centre(art, ssize, float(opts.get("splashScale", 60)) / 100.0)
        masters[doc["masters"]["splash"]] = _write_psd(
            ssize, [("background", s_bg), ("splash", s_art)], doc, safe_zone=False)
    return masters


def _scaled_centre(art: Image.Image, size: tuple[int, int], fraction: float) -> Image.Image:
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    edge = max(1, int(round(min(size) * fraction)))
    scaled = resize(art, (edge, edge))
    canvas.alpha_composite(scaled, ((size[0] - edge) // 2, (size[1] - edge) // 2))
    return canvas


def _write_psd(size: tuple[int, int], layers, doc: dict, safe_zone: bool) -> PSDImage.PSDImage:
    # "RGBA" (still an RGB PSD with an alpha channel) — with plain "RGB" the
    # document header advertises 3 channels and every layer's transparency is
    # read back as opaque black, which silently destroys the artwork's edges.
    psd = PSDImage.new("RGBA", size)
    for name, image in layers:
        if image.size != size:
            raise InputError("layer %r is %s, the master is %s" % (name, image.size, size))
        psd.append(psd.create_pixel_layer(image.convert("RGBA"), name=name))
    guides = psd.create_group(name="_guides")
    guides.visible = False
    for i, image in enumerate(_guides(size, int(doc.get("safeZone", 66)), 108) if safe_zone else []):
        guides.append(psd.create_pixel_layer(image, name="safe-zone"))
    psd.append(guides)
    return psd


def _walk_layers(layers, size, out: dict[str, Image.Image]) -> None:
    for layer in layers:
        if not layer.is_visible():
            continue
        if isinstance(layer, Group):
            if layer.name in RESERVED:
                sub: dict[str, Image.Image] = {}
                _walk_layers(layer, size, sub)
                canvas = Image.new("RGBA", size, (0, 0, 0, 0))
                for img in sub.values():
                    canvas.alpha_composite(img)
                out[layer.name] = canvas
            else:
                _walk_layers(layer, size, out)
            continue
        if layer.kind != "pixel":
            continue
        img = layer.topil()
        if img is None:
            continue
        canvas = Image.new("RGBA", size, (0, 0, 0, 0))
        canvas.alpha_composite(img.convert("RGBA"), (layer.left, layer.top))
        if layer.name in RESERVED:
            out[layer.name] = canvas


def read_psd_layers(path: str) -> tuple[tuple[int, int], dict[str, Image.Image]]:
    if not os.path.isfile(path):
        raise InputError("PSD master is missing: %s" % path)
    psd = PSDImage.open(path)
    size = (int(psd.width), int(psd.height))
    out: dict[str, Image.Image] = {}
    _walk_layers(psd, size, out)
    return size, out


# ---------------------------------------------------------------------------
# rendering a manifest
# ---------------------------------------------------------------------------


class Renderer:
    def __init__(self, doc: dict, out_dir: str, master_dir: str | None = None):
        self.doc = doc
        self.out = out_dir
        self.masters = master_dir or out_dir
        self.opts = doc.get("options") or {}
        icon_path = os.path.join(self.masters, doc["masters"]["icon"])
        size, icon_layers = read_psd_layers(icon_path)
        if "icon" not in icon_layers:
            raise InputError(
                "%s has no layer named 'icon'; rename the artwork layer to 'icon' "
                "(or re-run `kwik icon new`)" % icon_path)
        self.icon_size = size
        bg = icon_layers.get("background")
        art = icon_layers["icon"]
        full = Image.new("RGBA", size, (0, 0, 0, 0))
        if bg is not None:
            full.alpha_composite(bg)
        full.alpha_composite(art)
        self.icon_full = full
        self.icon_art = art
        self.foreground = icon_layers.get("foreground") or art
        self.background = bg

        self.splash_full = None
        if doc["masters"].get("splash"):
            spath = os.path.join(self.masters, doc["masters"]["splash"])
            ssize, slayers = read_psd_layers(spath)
            canvas = Image.new("RGBA", ssize, (0, 0, 0, 0))
            if slayers.get("background") is not None:
                canvas.alpha_composite(slayers["background"])
            art_layer = slayers.get("splash") or slayers.get("icon")
            if art_layer is None:
                raise InputError("%s has neither a 'splash' nor an 'icon' layer" % spath)
            canvas.alpha_composite(art_layer)
            self.splash_full = canvas

    def write(self, rel: str, image: Image.Image, alpha: bool) -> None:
        path = os.path.join(self.out, rel)
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        image = image.convert("RGBA")
        if not alpha:
            image = image.convert("RGB")
        image.save(path, "PNG", optimize=True)

    def icon_at(self, w: int, h: int, entry: dict) -> Image.Image:
        img = resize(self.icon_full, (w, h))
        if entry.get("mask"):
            img = mask_image(img, entry.get("mask"), float(entry.get("radius", 22.5)))
        if entry.get("flatten"):
            img = flatten(img, entry["flatten"])
        return img

    def foreground_at(self, edge: int, entry: dict) -> Image.Image:
        safe = int(entry.get("safeZone", 66))
        canvas_dp = int(self.doc.get("adaptiveCanvas", 108))
        inner = max(1, int(round(edge * safe / float(canvas_dp))))
        canvas = Image.new("RGBA", (edge, edge), (0, 0, 0, 0))
        art = resize(self.foreground, (inner, inner))
        canvas.alpha_composite(art, ((edge - inner) // 2, (edge - inner) // 2))
        return canvas

    def background_at(self, edge: int) -> Image.Image:
        if self.background is not None:
            return resize(self.background, (edge, edge))
        color = self.opts.get("background") or "none"
        if color == "none":
            color = "#ffffff"
        if not color.startswith("#"):
            return resize(place(load_source(color), (edge, edge), "cover", 0), (edge, edge))
        return solid((edge, edge), color)

    def feature_at(self, w: int, h: int, entry: dict) -> Image.Image:
        bg = self.opts.get("background") or "none"
        canvas = (solid((w, h), bg) if bg.startswith("#")
                  else Image.new("RGBA", (w, h), (0, 0, 0, 0)))
        edge = int(round(h * 0.6))
        art = resize(self.icon_full, (edge, edge))
        canvas.alpha_composite(art, ((w - edge) // 2, (h - edge) // 2))
        return canvas

    def render(self) -> None:
        for entry in self.doc["outputs"]:
            role = entry.get("role", "icon")
            path = os.path.join(self.out, entry["path"])
            if role == "text":
                os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(entry.get("content", ""))
                if entry.get("executable"):
                    os.chmod(path, 0o755)
                continue
            os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
            w, h = int(entry.get("width") or 0), int(entry.get("height") or 0)
            if role == "icon":
                self.write(entry["path"], self.icon_at(w, h, entry), entry.get("alpha", True))
            elif role == "foreground":
                self.write(entry["path"], self.foreground_at(w, entry), True)
            elif role == "background":
                self.write(entry["path"], self.background_at(w), False)
            elif role == "splash":
                self.write(entry["path"], resize(self.splash_full, (w, h)), entry.get("alpha", True))
            elif role == "feature":
                self.write(entry["path"], self.feature_at(w, h, entry), entry.get("alpha", True))
            elif role == "ico":
                self._ico(path, entry)
            elif role == "icns":
                self._icns(path, entry)
            else:
                raise InputError("unknown output role %r for %s" % (role, entry["path"]))

    def _ico(self, path: str, entry: dict) -> None:
        sizes = [int(n) for n in entry.get("sizes") or [256]]
        edge = max(sizes)
        base = self.icon_at(edge, edge, entry).convert("RGBA")
        base.save(path, format="ICO", sizes=[(n, n) for n in sizes])

    def _icns(self, path: str, entry: dict) -> None:
        if not shutil.which("iconutil"):
            print("kwik icon: iconutil not found; skipping %s" % os.path.basename(path),
                  file=sys.stderr)
            return
        iconset = os.path.join(self.out, entry.get("iconset", "desktop/icon.iconset"))
        if not os.path.isdir(iconset):
            raise InputError("the iconset folder for %s is missing: %s" % (path, iconset))
        tmp = tempfile.mkdtemp(prefix="kwik-iconset-")
        try:
            staged = os.path.join(tmp, "icon.iconset")
            shutil.copytree(iconset, staged)
            proc = subprocess.run(["iconutil", "--convert", "icns", "--output", path, staged],
                                  capture_output=True, text=True)
            if proc.returncode != 0:
                raise InputError("iconutil failed: %s" % (proc.stderr.strip() or proc.returncode))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


# ---------------------------------------------------------------------------
# verbs
# ---------------------------------------------------------------------------


def load_doc(path: str) -> dict:
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def cmd_new(args) -> int:
    doc = load_doc(args.manifest)
    os.makedirs(args.out, exist_ok=True)
    master_dir = args.out
    temp = None
    if doc.get("noPsd"):
        # PNG-only run: the masters are still needed to render, so they are
        # written somewhere disposable instead of into the project.
        temp = tempfile.mkdtemp(prefix="kwik-icon-masters-")
        master_dir = temp
    try:
        for name, psd in build_masters(doc).items():
            psd.save(os.path.join(master_dir, name))
        if not doc.get("psdOnly"):
            Renderer(doc, args.out, master_dir).render()
    finally:
        if temp:
            shutil.rmtree(temp, ignore_errors=True)
    return 0


def cmd_render(args) -> int:
    doc = load_doc(args.manifest)
    Renderer(doc, args.out, args.master_dir or args.out).render()
    return 0


def cmd_inspect(args) -> int:
    size, layers = read_psd_layers(args.psd)
    print(json.dumps({"size": [size[0], size[1]], "layers": sorted(layers)}, indent=2))
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="create_icons.py", add_help=True)
    sub = parser.add_subparsers(dest="verb", required=True)

    p_new = sub.add_parser("new")
    p_new.add_argument("--source", required=True)
    p_new.add_argument("--out", required=True)
    p_new.add_argument("--manifest", required=True)
    p_new.set_defaults(func=cmd_new)

    p_render = sub.add_parser("render")
    p_render.add_argument("--out", required=True)
    p_render.add_argument("--master-dir")
    p_render.add_argument("--manifest", required=True)
    p_render.set_defaults(func=cmd_render)

    p_inspect = sub.add_parser("inspect")
    p_inspect.add_argument("--psd", required=True)
    p_inspect.set_defaults(func=cmd_inspect)

    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except InputError as exc:
        print("kwik icon: %s" % exc, file=sys.stderr)
        return 3


if __name__ == "__main__":
    raise SystemExit(main())
