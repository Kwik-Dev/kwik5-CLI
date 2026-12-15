#!/usr/bin/env python3
"""Pack a book's assets into a static bookshop folder the store can fetch.

This is the console half of `BookServer/compress_assets/` — the Solar2D app the
template shipped, which shell-outs to a generated `.command` and therefore needs
the Simulator. The store does not care who wrote the files, only that
`<URL><book>/assets.json` lists them:

    bookshop/<book>/assets.json              { "<assetDir>": [ { "<page>": {date,size} }, … ] }
    bookshop/<book>/<assetDir>/<page>.zip    one archive per page folder
    bookshop/<book>/bg.png                   the online thumbnail (page1 bg@4x)

`assets.json` is exactly the shape `downloadManager.saveDownloadablesAsJson()`
decodes, and `date` / `size` are the archive's mtime and byte size — the pair
`isUpdateAvailable()` compares against what is installed, so a book that was just
downloaded reads as `saved` rather than `update`.

Archives are rooted at `<page>/`: the runtime extracts an archive into
`Application Support/<book>/<assetDir>/` and then moves `<page>` up one level.

    kwik script run pack_assets bookFree bookOne

    # then serve it — any static server will do
    python3 -m http.server 8080 --directory BookServer

The project is the nearest ancestor of the working directory with a `Solar2D/App`
or `Photoshop` folder, or `--project <dir>`.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import zipfile

ASSET_DIRS = ["audios", "sprites", "videos", "thumbnails", "particles", "PNGs", "WWW", "images"]


def project_root(start: str) -> str | None:
    here = os.path.abspath(start)
    while True:
        if os.path.isdir(os.path.join(here, "Solar2D", "App")):
            return here
        parent = os.path.dirname(here)
        if parent == here:
            return None
        here = parent


def pack(project: str, book: str, server: str, quiet: bool = False) -> int:
    src_assets = os.path.join(project, "Solar2D", "App", book, "assets")
    if not os.path.isdir(src_assets):
        print(f"{book}: no assets folder at {src_assets}", file=sys.stderr)
        return 1

    out = os.path.join(server, book)
    os.makedirs(out, exist_ok=True)
    manifest: dict[str, list[dict[str, dict[str, int]]]] = {}
    packed = 0

    for asset in ASSET_DIRS:
        asset_dir = os.path.join(src_assets, asset)
        if not os.path.isdir(asset_dir):
            continue
        pages = sorted(
            d for d in os.listdir(asset_dir)
            if len(d) > 2 and os.path.isdir(os.path.join(asset_dir, d))
        )
        if not pages:
            continue
        entries = []
        for page in pages:
            page_dir = os.path.join(asset_dir, page)
            files = []
            for root, _dirs, names in os.walk(page_dir):
                for name in names:
                    files.append(os.path.join(root, name))
            zip_path = os.path.join(out, asset, f"{page}.zip")
            if not files:
                # A page folder with no files in it — a model that declares
                # `audios = {}` still gets the empty long/short/sync folders — used to
                # pack an empty archive (22 bytes, PK\x05\x06) and a manifest entry, so
                # the store downloaded it and failed with "Unzip error". There is nothing
                # to serve, so record nothing; and delete a stale archive from an earlier
                # pack, or the tree keeps advertising audio the book does not have.
                if os.path.exists(zip_path):
                    os.remove(zip_path)
                continue
            os.makedirs(os.path.join(out, asset), exist_ok=True)
            with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
                for full in files:
                    # rooted at <page>/ — see the module docstring
                    zf.write(full, os.path.join(page, os.path.relpath(full, page_dir)))
            st = os.stat(zip_path)
            entries.append({page: {"date": int(st.st_mtime), "size": st.st_size}})
            packed += 1
        if entries:
            manifest[asset] = entries

    if not manifest:
        print(f"{book}: nothing to pack — {src_assets} has no known asset folder "
              f"({', '.join(ASSET_DIRS)})", file=sys.stderr)
        return 1

    with open(os.path.join(out, "assets.json"), "w", encoding="utf-8") as fh:
        json.dump(manifest, fh)

    # the online thumbnail the library shows before a book is downloaded
    for candidate in ("bg@4x.png", "bg@2x.png", "bg.png"):
        bg = os.path.join(src_assets, "images", "page1", candidate)
        if os.path.exists(bg):
            with open(bg, "rb") as src, open(os.path.join(out, "bg.png"), "wb") as dst:
                dst.write(src.read())
            break

    if not quiet:
        print(f"{book}: {packed} page archive(s), {len(manifest)} asset folder(s) -> {out}")
    return 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="pack_assets", description=__doc__.split("\n")[0])
    ap.add_argument("books", nargs="*", help="book app under Solar2D/App (default: all of them)")
    ap.add_argument("--project", default=None, help="project root (default: search upwards)")
    ap.add_argument("--server", default=None,
                    help="bookshop folder to write (default: <project>/BookServer/bookshop)")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)

    project = args.project or project_root(os.getcwd())
    if not project:
        print("pack_assets: no Solar2D/App above this directory — pass --project <dir>",
              file=sys.stderr)
        return 2

    server = args.server or os.path.join(project, "BookServer", "bookshop")

    books = args.books
    if not books:
        apps = os.path.join(project, "Solar2D", "App")
        books = sorted(
            d for d in os.listdir(apps)
            if os.path.isdir(os.path.join(apps, d, "assets"))
        )
        if not books:
            print(f"pack_assets: no book app with an assets folder under {apps}", file=sys.stderr)
            return 2

    status = 0
    for book in books:
        status = max(status, pack(project, book, server, args.quiet))
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
