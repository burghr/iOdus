#!/usr/bin/env python3
"""Checks the installed iOdus runtimes with a small test program (graphics-check.c).

For each runtime: load the Xbox runtime DLL, then draw with Direct3D 11 and 12. A
D3DMetal 4 runtime runs the Direct3D checks with Metal 3 and with Metal 4 (macOS 27).

The checks use temporary copies of the runtimes (APFS clones, so they need little
space) with new prefixes, and the DLLs of the app. They do not change the installed
runtimes, the prefixes, or the saves. They need no account and start no game.
A small window opens for each Direct3D check.

Usage: check-runtimes.py [--app /Applications/iOdus.app] [--logs <new folder>] [runtime ID ...]
Needs x86_64-w64-mingw32-gcc (brew install mingw-w64). The exit code is 1 when a check fails.
"""
import argparse, json, os, platform, re, shutil, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SUPPORT = Path.home() / "Library/Application Support/iOdus"
GPTK = "gptk-3.0-3"
D3D12_LAYER = "d3d12_d3dmetal.dll"


def gptk_manifest():
    """The values of GameRuntime.gptk: this runtime has no runtime.json."""
    wine = f"{GPTK}/Game Porting Toolkit.app/Contents/Resources/wine"
    return {"id": GPTK, "wine": f"{wine}/bin/wine64", "wineserver": f"{wine}/bin/wineserver",
            "components": ["xgameruntime.dll", "windows.web.dll", "twinapi.appcore.dll", "iodus_wintypes.dll",
                           "api-ms-win-core-psm-appnotify-l1-1-0.dll", "api-ms-win-core-debug-minidump-l1-1-0.dll",
                           "d3d11.dll", "winhttp.dll"],
            "overrides": {"api-ms-win-core-psm-appnotify-l1-1-0": "native", "d3d11": "native,builtin",
                          "winhttp": "native,builtin"}}


def installed():
    found = {}
    if (SUPPORT / "Runtime" / gptk_manifest()["wine"]).exists():
        found[GPTK] = (SUPPORT / "Runtime" / GPTK, gptk_manifest())
    for file in sorted((SUPPORT / "Runtimes").glob("*/runtime.json")):
        found[file.parent.name] = (file.parent, json.loads(file.read_text()))
    return found


class Runtime:
    """A temporary copy of a runtime, prepared as GameRuntime.prepare does it."""

    def __init__(self, source, manifest, work, app, log):
        self.manifest, self.log = manifest, log
        self.root, self.prefix = work / "runtime", work / "prefix"
        clone = self.root / GPTK if manifest["id"] == GPTK else self.root
        clone.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["cp", "-cR", str(source), str(clone)], check=True)
        self.prefix.mkdir()
        self.wine, self.server = self.root / manifest["wine"], self.root / manifest["wineserver"]
        self.dlls = app / "Contents/Resources/runtime"
        if manifest.get("signedLoader"):
            link = self.root / manifest["signedLoader"]
            link.unlink(missing_ok=True)
            link.symlink_to(app / "Contents/Helpers/WineLoader.app/Contents/MacOS/wine")
        if overlay := manifest.get("overlay"):
            (self.root / overlay["folder"]).mkdir(parents=True, exist_ok=True)
            for name, component in overlay["files"].items():
                shutil.copy(self.dlls / component, self.root / overlay["folder"] / name)
        self.has_metal_choice = manifest.get("environment", {}).get("WINE_BUILTIN_BY_FILE_NAME") == D3D12_LAYER
        if self.has_metal_choice:
            shutil.copy(self.dlls / "compat/highball-d3d12-shim.dll", self.root / "lib/wine/x86_64-windows/d3d12.dll")

    def environment(self, changes):
        env = {k: os.environ[k] for k in ("HOME", "PATH", "TMPDIR", "USER", "LANG") if k in os.environ}
        env |= {"WINEPREFIX": str(self.prefix), "WINEDEBUG": "err+all,fixme-all", "ROSETTA_ADVERTISE_AVX": "1"}
        if libraries := self.manifest.get("libraries"):
            env["DYLD_FALLBACK_LIBRARY_PATH"] = f"{self.root / libraries}:/usr/lib"
        for key, value in self.manifest.get("environment", {}).items():
            env[key] = value.replace("{root}", str(self.root)).replace("{prefix}", str(self.prefix))
        for key, value in changes.items():
            env.pop(key, None)
            if value is not None:
                env[key] = value
        return env

    def run(self, arguments, changes={}, timeout=180, program=None):
        """Returns (exit code or None after the timeout, output). A file, not a pipe:
        Wine's background processes keep a pipe open after the program ends."""
        with open(self.log, "a+b") as log:
            log.write(f"\n== {' '.join(map(str, arguments))} {changes or ''}\n".encode())
            log.flush()
            start = log.seek(0, os.SEEK_END)
            process = subprocess.Popen([str(program or self.wine), *map(str, arguments)], env=self.environment(changes),
                                       stdin=subprocess.DEVNULL, stdout=log, stderr=log, cwd=self.prefix)
            try:
                code = process.wait(timeout)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                code = None
            log.seek(start)
            return code, log.read().decode(errors="replace")

    def prepare(self):
        code, _ = self.run(["wineboot", "--init"], {"WINEDLLOVERRIDES": "mscoree=;mshtml="})
        system32 = self.prefix / "drive_c/windows/system32"
        if code != 0 or not system32.is_dir():
            return "wineboot failed" if code is not None else "wineboot did not finish"
        for name in self.manifest.get("components", []):
            (system32 / name).unlink(missing_ok=True)
            shutil.copy(self.dlls / name, system32 / name)
        for dll, value in self.manifest.get("overrides", {}).items():
            if self.run(["reg", "add", r"HKCU\Software\Wine\DllOverrides", "/v", dll, "/d", value, "/f"])[0] != 0:
                return f"the DLL override for {dll} failed"
        return None

    def check(self, program, mode, changes):
        code, output = self.run([program, mode], changes, timeout=90)
        # The program can end before its last line when it crashes.
        result = re.search(r"result=(.*)", output)
        if code is None:
            return False, "did not finish in 90 seconds"
        if not result:
            return False, f"crashed (code {code})"
        if result[1].strip() != "ok" or code != 0:
            return False, result[1].strip()
        facts = []
        if adapter := re.search(r"adapter=(.*?) vendor=", output):
            facts.append(adapter[1])
        if frames := re.search(r"frames=(\d+) ms=(\d+)", output):
            facts.append(f"{frames[1]} frames in {int(frames[2]) / 1000:.1f} s")
        return True, ", ".join(facts)

    def stop(self):
        """Stops only the Wine processes of the temporary prefix."""
        self.run(["-k"], program=self.server, timeout=30)
        self.run(["-w"], program=self.server, timeout=30)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, default=Path("/Applications/iOdus.app"))
    parser.add_argument("--logs", type=Path)
    parser.add_argument("runtimes", nargs="*")
    options = parser.parse_args()
    app = options.app.resolve()
    if not (app / "Contents/Resources/runtime/xgameruntime.dll").exists():
        sys.exit(f"{app} has no Xbox runtime DLLs.")
    available = installed()
    if unknown := [r for r in options.runtimes if r not in available]:
        sys.exit(f"Not installed: {', '.join(unknown)}. Installed: {', '.join(available)}")
    version = subprocess.run(["/usr/libexec/PlistBuddy", "-c", "Print CFBundleShortVersionString",
                              str(app / "Contents/Info.plist")], capture_output=True, text=True).stdout.strip()
    macos = int(platform.mac_ver()[0].split(".")[0])
    logs = options.logs or Path(tempfile.mkdtemp(prefix="iodus-runtime-logs-"))
    logs.mkdir(parents=True, exist_ok=True)
    print(f"iOdus {version}, macOS {platform.mac_ver()[0]}\nLogs: {logs}\n", flush=True)

    failed = 0
    with tempfile.TemporaryDirectory(prefix="iodus-runtime-check-", ignore_cleanup_errors=True) as folder:
        program = Path(folder).resolve() / "graphics-check.exe"
        subprocess.run(["x86_64-w64-mingw32-gcc", "-O2", "-Wall", "-o", str(program), str(HERE / "graphics-check.c"),], check=True)

        def report(name, ok, text, start):
            nonlocal failed
            failed += not ok
            print(f"  {'ok    ' if ok else 'FAILED'}  {name:<24} {text} ({time.time() - start:.0f} s)", flush=True)

        for name in options.runtimes or available:
            print(name, flush=True)
            work = program.parent / name
            work.mkdir()
            log = logs / f"{name}.log"
            log.write_bytes(b"")
            start = time.time()
            runtime = Runtime(*available[name], work, app, log)
            try:
                problem = runtime.prepare()
                report("new prefix", not problem, problem or "", start)
                if problem:
                    continue
                checks = [("Xbox runtime DLL", "xbox", {})]
                if runtime.has_metal_choice:
                    # As in GameLauncher.startGame: 0 is Metal 3, not set is Metal 4.
                    for metal, value in [("Metal 3", "0")] + ([("Metal 4", None)] if macos >= 27 else []):
                        checks += [(f"Direct3D {d}, {metal}", d, {"D3DM_MTL4": value}) for d in ("11", "12")]
                else:
                    checks += [(f"Direct3D {d}", d, {}) for d in ("11", "12")]
                for title, mode, changes in checks:
                    start = time.time()
                    report(title, *runtime.check(program, mode, changes), start)
            finally:
                runtime.stop()
                shutil.rmtree(work, ignore_errors=True)
    print(f"\n{failed} failed" if failed else "\nAll checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
