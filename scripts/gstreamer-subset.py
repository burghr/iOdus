#!/usr/bin/env python3
"""Copies the part of GStreamer that winegstreamer needs into a runtime folder.

Usage: gstreamer-subset.py <unpacked GStreamer> <runtime folder>

Only x86_64, only the plugins below, and the libraries that they link to. H.264
and AAC use the decoders of macOS (applemedia, osxaudio), so the runtime contains
no decoder for these formats. The plugins have LGPL or more liberal licenses.
"""
import re, shutil, subprocess, sys
from pathlib import Path

PLUGINS = """app applemedia audioconvert audioparsers audioresample avi coreelements
deinterlace id3demux isomp4 mpegpsdemux mpegtsdemux mpg123 osxaudio pbtypes playback
typefindfunctions videoconvertscale videofilter videoparsersbad volume wavparse""".split()
# The license folder (share/licenses) of each library that is not part of GStreamer.
LICENSES = {"libglib": "glib", "libgobject": "glib", "libgmodule": "glib", "libgio": "glib", "libintl": "proxy-libintl",
            "libpcre2": "pcre2", "libffi": "libffi", "liborc": "orc", "libz": "zlib", "libmpg123": "mpg123",
            "libMoltenVK": "moltenvk"}
GSTREAMER_LICENSES = ["gstreamer-1.0", "gst-plugins-base-1.0", "gst-plugins-bad-1.0"]


def run(*args):
    return subprocess.run([str(a) for a in args], capture_output=True, text=True, check=True).stdout


def links(file):
    """The names of the @rpath libraries that a file needs."""
    lines = run("otool", "-arch", "x86_64", "-L", file).splitlines()[1:]
    names = {line.split()[0] for line in lines if line.strip()}
    return {n.removeprefix("@rpath/") for n in names if n.startswith("@rpath/")} - {file.name}


def copy(source, target, rpath):
    run("lipo", source.resolve(), "-thin", "x86_64", "-output", target)
    target.chmod(0o755)
    if rpath not in re.findall(r"^\s+path (\S+)", run("otool", "-l", target), re.M):
        run("install_name_tool", "-add_rpath", rpath, target)
    run("codesign", "--force", "--sign", "-", target)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    source, runtime = Path(sys.argv[1]), Path(sys.argv[2])
    bridge = runtime / "lib/wine/x86_64-unix/winegstreamer.so"
    out = runtime / "lib/gstreamer"
    shutil.rmtree(out, ignore_errors=True)
    (out / "lib").mkdir(parents=True)
    (out / "plugins").mkdir()

    todo = links(bridge) - {"ntdll.so"}
    for plugin in PLUGINS:
        file = source / f"lib/gstreamer-1.0/libgst{plugin}.dylib"
        copy(file, out / "plugins" / file.name, "@loader_path/../lib")
        todo |= links(file)
    licenses, done = set(GSTREAMER_LICENSES), set()
    while todo:
        name = todo.pop()
        if name in done:
            continue
        done.add(name)
        file = source / "lib" / name
        if not file.exists():
            sys.exit(f"Missing library: {name}")
        copy(file, out / "lib" / name, "@loader_path")
        todo |= links(file)
        if not name.startswith("libgst"):
            license = next((v for k, v in LICENSES.items() if name.startswith(k)), None)
            if not license:
                sys.exit(f"No license is known for {name}. Add it to LICENSES.")
            licenses.add(license)

    run("install_name_tool", "-add_rpath", "@loader_path/../../gstreamer/lib", bridge)
    run("codesign", "--force", "--sign", "-", bridge)
    for license in sorted(licenses):
        shutil.copytree(source / "share/licenses" / license, runtime / "LICENSES/gstreamer" / license, dirs_exist_ok=True)
    print(f"== GStreamer: {len(PLUGINS)} plugins, {len(done)} libraries")


main()
