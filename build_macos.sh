#!/usr/bin/env bash
# Baut ein eigenständiges macOS-Installationspaket (.dmg mit Standalone .app-Bundle)
# für Arena DJ Soundboard – inklusive eingebettetem Python, NumPy, FFmpeg/FFplay
# und nativer macOS-Menüleisten-App (funktioniert auch auf Macs ohne Homebrew).
set -euo pipefail

cd "$(dirname "$0")"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "❌ Dieses Skript muss auf macOS ausgeführt werden." >&2
  exit 1
fi

APP_NAME="Arena DJ Soundboard"
EXEC_NAME="ArenaDJSoundboard"
BUNDLE_ID="dev.uwiii.arenadjsoundboard"
PKG_VERSION="${1:-1.0.0}"
ARCH="$(uname -m)"

DIST_DIR="$(pwd)/dist"
OUT_DMG="$DIST_DIR/Arena-DJ-Soundboard-${PKG_VERSION}-${ARCH}.dmg"

# Python-Interpreter wählen (bevorzugt .venv mit installiertem numpy)
if [ -x ".venv/bin/python" ]; then
  PYTHON_BIN="$(pwd)/.venv/bin/python"
else
  PYTHON_BIN="$(command -v python3)"
fi

for tool in swiftc sips iconutil hdiutil otool install_name_tool codesign ffmpeg ffprobe ffplay; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "❌ Benötigtes Werkzeug fehlt: $tool" >&2
    exit 1
  fi
done

if ! "$PYTHON_BIN" -c "import numpy" >/dev/null 2>&1; then
  echo "❌ NumPy ist in $PYTHON_BIN nicht installiert (z. B. .venv/bin/pip install numpy)." >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

APP_DIR="$STAGE_DIR/dmg_root/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
APP_RES_DIR="$RESOURCES_DIR/app"
BIN_RES_DIR="$RESOURCES_DIR/bin"
PY_RES_DIR="$RESOURCES_DIR/python"

echo "🍎 Baue ${APP_NAME} v${PKG_VERSION} (${ARCH}) als Standalone-.dmg ..."

# 1. App-Bundle-Struktur anlegen
mkdir -p \
  "$MACOS_DIR" \
  "$FRAMEWORKS_DIR" \
  "$APP_RES_DIR/static" \
  "$BIN_RES_DIR" \
  "$PY_RES_DIR/bin" \
  "$PY_RES_DIR/lib"

# 2. Info.plist schreiben
cat >"$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>de</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${EXEC_NAME}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${PKG_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${PKG_VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>12.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Arena DJ Soundboard stellt die DJ-Oberfläche im lokalen WLAN für iPads und Smartphones bereit.</string>
</dict>
</plist>
EOF

# 3. Nativen Swift-Menüleisten-Launcher kompilieren
echo "⚙️  Kompiliere native macOS-Menüleisten-App ..."
swiftc -O -framework Cocoa \
  packaging/macos/ArenaDJSoundboardLauncher.swift \
  -o "$MACOS_DIR/$EXEC_NAME"

# 4. Natives macOS-Icon (.icns) aus static/icon-512.png erzeugen
echo "🎨 Erzeuge macOS AppIcon.icns ..."
ICONSET_DIR="$STAGE_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
SRC_ICON="static/icon-512.png"

sips -z 16 16     "$SRC_ICON" --out "$ICONSET_DIR/icon_16x16.png"      >/dev/null
sips -z 32 32     "$SRC_ICON" --out "$ICONSET_DIR/icon_16x16@2x.png"   >/dev/null
sips -z 32 32     "$SRC_ICON" --out "$ICONSET_DIR/icon_32x32.png"      >/dev/null
sips -z 64 64     "$SRC_ICON" --out "$ICONSET_DIR/icon_32x32@2x.png"   >/dev/null
sips -z 128 128   "$SRC_ICON" --out "$ICONSET_DIR/icon_128x128.png"    >/dev/null
sips -z 256 256   "$SRC_ICON" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$SRC_ICON" --out "$ICONSET_DIR/icon_256x256.png"    >/dev/null
sips -z 512 512   "$SRC_ICON" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
cp "$SRC_ICON"                      "$ICONSET_DIR/icon_512x512.png"
sips -z 1024 1024 "$SRC_ICON" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

# 5. Arena DJ Soundboard Programmdateien kopieren (ohne data/, ohne MP3s!)
echo "📂 Kopiere Arena DJ Soundboard Programmdateien ..."
cp server.py server_audio.py qr_svg.py README.md "$APP_RES_DIR/"
cp -R static/* "$APP_RES_DIR/static/"

# Aktuellen Git-Stand als BUILD_INFO.json einbetten (für integrierten GitHub-Updater)
"$PYTHON_BIN" - "$PKG_VERSION" "$APP_RES_DIR/BUILD_INFO.json" <<'EOF'
import json, subprocess, sys
from pathlib import Path

version = sys.argv[1]
dest = Path(sys.argv[2])
info = {
    "version": version,
    "branch": "main",
    "commit": "",
    "short": version,
    "subject": f"Arena DJ Soundboard v{version}",
    "date": "",
}
try:
    out = subprocess.check_output(
        ["git", "log", "-1", "--format=%H|%h|%s|%ci", "HEAD"],
        text=True,
        stderr=subprocess.DEVNULL,
    ).strip()
    if "|" in out:
        full_h, short_h, subj, dt = out.split("|", 3)
        info.update({"commit": full_h, "short": short_h, "subject": subj, "date": dt[:16]})
except Exception:
    pass

dest.write_text(json.dumps(info, indent=2), encoding="utf-8")
EOF

# CA-Zertifikate für HTTPS (GitHub-Updater, yt-dlp, Spotify-Metadata) einbetten
CA_SOURCE="$("$PYTHON_BIN" -c 'import os, ssl; p = ssl.get_default_verify_paths().cafile or ""; print(p if os.path.isfile(p) else "/etc/ssl/cert.pem")')"
if [ -f "$CA_SOURCE" ]; then
  cp -L "$CA_SOURCE" "$RESOURCES_DIR/cert.pem"
elif [ -f "/etc/ssl/cert.pem" ]; then
  cp -L "/etc/ssl/cert.pem" "$RESOURCES_DIR/cert.pem"
fi

# 6. Python-Runtime + NumPy + FFmpeg/FFprobe/FFplay + alle dylibs eigenständig bündeln & relokieren
echo "🐍 Bündele eigenständiges Python, NumPy, FFmpeg/FFplay & Bibliotheken ..."
"$PYTHON_BIN" - "$APP_DIR" "$(command -v ffmpeg)" "$(command -v ffprobe)" "$(command -v ffplay)" <<'EOF'
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

import numpy

app_dir = Path(sys.argv[1]).resolve()
ffmpeg_src = Path(os.path.realpath(sys.argv[2]))
ffprobe_src = Path(os.path.realpath(sys.argv[3]))
ffplay_src = Path(os.path.realpath(sys.argv[4]))

contents = app_dir / "Contents"
frameworks = contents / "Frameworks"
resources = contents / "Resources"
bin_dir = resources / "bin"
py_root = resources / "python"

py_ver = f"{sys.version_info.major}.{sys.version_info.minor}"
base_prefix = Path(sys.base_prefix).resolve()

# --- A. Python-Binary, libpython und Standardbibliothek kopieren ---
py_lib_src = base_prefix / "Python"
if not py_lib_src.is_file():
    # Fallback für nicht-Framework-Python
    candidates = list((base_prefix / "lib").glob(f"libpython{py_ver}*.dylib"))
    if not candidates:
        raise RuntimeError(f"Konnte libpython unter {base_prefix} nicht finden.")
    py_lib_src = candidates[0]

py_exe_candidates = [
    base_prefix / "Resources" / "Python.app" / "Contents" / "MacOS" / "Python",
    base_prefix / "bin" / f"python{py_ver}",
    base_prefix / "bin" / "python3",
    Path(os.path.realpath(sys.executable)),
]
py_exe_src = next((Path(os.path.realpath(p)) for p in py_exe_candidates if p.exists()), None)
if py_exe_src is None:
    raise RuntimeError("Konnte Python-Executable nicht finden.")

py_lib_dst = py_root / "Python"
py_exe_dst = py_root / "bin" / "python3"
shutil.copy2(os.path.realpath(py_lib_src), py_lib_dst)
shutil.copy2(py_exe_src, py_exe_dst)
os.chmod(py_lib_dst, 0o755)
os.chmod(py_exe_dst, 0o755)

stdlib_src = base_prefix / "lib" / f"python{py_ver}"
stdlib_dst = py_root / "lib" / f"python{py_ver}"

STDLIB_SKIP = {
    "__pycache__",
    "site-packages",
    "test",
    "tests",
    "idlelib",
    "tkinter",
    "turtledemo",
    "ensurepip",
    "lib2to3",
}

def ignore_stdlib(dirpath, names):
    rel = Path(dirpath).relative_to(stdlib_src)
    ignored = [n for n in names if n == "__pycache__" or n.endswith(".pyc")]
    if rel == Path("."):
        ignored.extend(n for n in names if n in STDLIB_SKIP)
    return set(ignored)

shutil.copytree(stdlib_src, stdlib_dst, symlinks=False, ignore=ignore_stdlib)

# NumPy + dist-info in gebündelte site-packages kopieren
site_dst = stdlib_dst / "site-packages"
site_dst.mkdir(parents=True, exist_ok=True)
numpy_src = Path(numpy.__file__).resolve().parent
numpy_site_src = numpy_src.parent

def ignore_pyc(_dirpath, names):
    return {n for n in names if n == "__pycache__" or n.endswith(".pyc")}

shutil.copytree(numpy_src, site_dst / "numpy", symlinks=False, ignore=ignore_pyc)
for dist_info in numpy_site_src.glob("numpy-*.dist-info"):
    shutil.copytree(dist_info, site_dst / dist_info.name, symlinks=False, ignore=ignore_pyc)
# Optional: numpy.libs (falls Wheel-Build vorhanden)
for extra_libs in numpy_site_src.glob("numpy*.libs"):
    shutil.copytree(extra_libs, site_dst / extra_libs.name, symlinks=False, ignore=ignore_pyc)

# --- B. ffmpeg, ffprobe, ffplay kopieren ---
bundled_bins = []
for name, src in (("ffmpeg", ffmpeg_src), ("ffprobe", ffprobe_src), ("ffplay", ffplay_src)):
    dst = bin_dir / name
    shutil.copy2(src, dst)
    os.chmod(dst, 0o755)
    bundled_bins.append((dst, src))

# --- C. Alle nicht-systemischen dylibs rekursiv einsammeln ---
def otool_deps(path: Path) -> list[str]:
    out = subprocess.check_output(["otool", "-L", str(path)], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        dep = line.strip().split(" (", 1)[0]
        if dep:
            deps.append(dep)
    return deps

def is_external_dep(dep: str) -> bool:
    return not dep.startswith(("/System/", "/usr/lib/", "@loader_path/", "@executable_path/"))

def resolve_dep_path(dep: str, source_binary: Path) -> Path | None:
    if dep.startswith("/"):
        p = Path(dep)
        if p.exists():
            return p
    if dep.startswith("@rpath/"):
        rel = dep[len("@rpath/"):]
        out = subprocess.check_output(["otool", "-l", str(source_binary)], text=True)
        lines = out.splitlines()
        for idx, line in enumerate(lines):
            if "cmd LC_RPATH" in line:
                for j in range(idx + 1, min(idx + 5, len(lines))):
                    if "path " in lines[j]:
                        rpath = lines[j].strip().split("path ", 1)[1].split(" (offset", 1)[0]
                        cand = Path(rpath) / rel
                        if cand.exists():
                            return cand
        # Fallback in üblichen Homebrew-Pfaden
        for base in (Path("/opt/homebrew/lib"), Path("/usr/local/lib")):
            cand = base / rel
            if cand.exists():
                return cand
    return None

# Map: install_name_basename -> real source Path
copied_dylibs: dict[str, Path] = {}
# Map: original source Path -> list of aliases (basenames) needed in Frameworks/
queue: list[tuple[Path, str]] = []  # (source_path, target_basename)

def enqueue_binary_deps(target_file: Path, source_file: Path):
    for dep in otool_deps(target_file):
        if not is_external_dep(dep):
            continue
        # Python-Framework-Verweis von python3 wird separat auf @executable_path/../Python umgebogen
        if target_file == py_exe_dst and dep.endswith("/Python"):
            continue
        if target_file == py_lib_dst and dep.endswith("/Python"):
            continue
        resolved = resolve_dep_path(dep, source_file)
        if resolved is None:
            raise RuntimeError(f"Konnte Abhängigkeit '{dep}' von {source_file} nicht auflösen.")
        basename = Path(dep).name
        if basename not in copied_dylibs:
            queue.append((resolved, basename))

for dst, src in bundled_bins:
    enqueue_binary_deps(dst, src)

enqueue_binary_deps(py_lib_dst, py_lib_src)
enqueue_binary_deps(py_exe_dst, py_exe_src)

lib_dynload_dst = stdlib_dst / "lib-dynload"
lib_dynload_src = stdlib_src / "lib-dynload"
dynload_modules = sorted(lib_dynload_dst.glob("*.so"))
for mod in dynload_modules:
    enqueue_binary_deps(mod, lib_dynload_src / mod.name)

while queue:
    src_path, basename = queue.pop(0)
    if basename in copied_dylibs:
        continue
    real_src = Path(os.path.realpath(src_path))
    dst_path = frameworks / basename
    shutil.copy2(real_src, dst_path)
    os.chmod(dst_path, 0o755)
    copied_dylibs[basename] = real_src

    # sdl2-compat lädt libSDL3.dylib dynamisch per dlopen(@loader_path/libSDL3.dylib)
    if basename.startswith("libSDL2"):
        for sdl3_cand in (
            Path("/opt/homebrew/lib/libSDL3.0.dylib"),
            Path("/opt/homebrew/lib/libSDL3.dylib"),
            Path("/usr/local/lib/libSDL3.0.dylib"),
            Path("/usr/local/lib/libSDL3.dylib"),
        ):
            if sdl3_cand.exists():
                if "libSDL3.0.dylib" not in copied_dylibs:
                    queue.append((sdl3_cand, "libSDL3.0.dylib"))
                break

    for dep in otool_deps(dst_path):
        if not is_external_dep(dep):
            continue
        dep_base = Path(dep).name
        if dep_base == basename:
            continue
        resolved = resolve_dep_path(dep, real_src)
        if resolved is None:
            raise RuntimeError(f"Konnte transitive Abhängigkeit '{dep}' von {real_src} nicht auflösen.")
        if dep_base not in copied_dylibs:
            queue.append((resolved, dep_base))

# Symlink libSDL3.dylib -> libSDL3.0.dylib anlegen, falls libSDL3 gebündelt wurde
if (frameworks / "libSDL3.0.dylib").exists() and not (frameworks / "libSDL3.dylib").exists():
    os.symlink("libSDL3.0.dylib", frameworks / "libSDL3.dylib")

# --- D. Alle Mach-O Pfade per install_name_tool relokieren ---
def run_int(args: list[str]):
    res = subprocess.run(["install_name_tool", *args], capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"install_name_tool fehlgeschlagen: {res.stderr.strip()}")

# 1) Alle dylibs in Contents/Frameworks/
for basename in sorted(copied_dylibs):
    dylib = frameworks / basename
    args = ["-id", f"@loader_path/{basename}"]
    for dep in otool_deps(dylib):
        if not is_external_dep(dep):
            continue
        dep_base = Path(dep).name
        if dep_base == basename:
            continue
        args.extend(["-change", dep, f"@loader_path/{dep_base}"])
    run_int(args + [str(dylib)])

# 2) ffmpeg, ffprobe, ffplay in Contents/Resources/bin/
for dst, _ in bundled_bins:
    args = []
    for dep in otool_deps(dst):
        if is_external_dep(dep):
            args.extend(["-change", dep, f"@executable_path/../../Frameworks/{Path(dep).name}"])
    if args:
        run_int(args + [str(dst)])

# 3) Python shared lib in Contents/Resources/python/Python
py_lib_args = ["-id", "@loader_path/Python"]
for dep in otool_deps(py_lib_dst):
    if is_external_dep(dep) and not dep.endswith("/Python"):
        py_lib_args.extend(["-change", dep, f"@loader_path/../../Frameworks/{Path(dep).name}"])
run_int(py_lib_args + [str(py_lib_dst)])

# 4) python3 binary in Contents/Resources/python/bin/python3
py_exe_args = []
for dep in otool_deps(py_exe_dst):
    if not is_external_dep(dep):
        continue
    if dep.endswith("/Python"):
        py_exe_args.extend(["-change", dep, "@executable_path/../Python"])
    else:
        py_exe_args.extend(["-change", dep, f"@executable_path/../../../Frameworks/{Path(dep).name}"])
if py_exe_args:
    run_int(py_exe_args + [str(py_exe_dst)])

# 5) C-Erweiterungen in Contents/Resources/python/lib/pythonX.Y/lib-dynload/
#    Relativer Weg zu Contents/Frameworks: 5 Ebenen hoch
for mod in dynload_modules:
    args = []
    for dep in otool_deps(mod):
        if is_external_dep(dep):
            args.extend(["-change", dep, f"@loader_path/../../../../../Frameworks/{Path(dep).name}"])
    if args:
        run_int(args + [str(mod)])

# --- E. Sicherheitsprüfung: keine absoluten Homebrew/usr-local Pfade mehr im gesamten Bundle ---
leaks = []
check_targets = (
    [frameworks / b for b in copied_dylibs]
    + [dst for dst, _ in bundled_bins]
    + [py_lib_dst, py_exe_dst]
    + dynload_modules
    + [p for p in site_dst.rglob("*") if p.is_file() and p.suffix in (".so", ".dylib")]
)
for target in check_targets:
    for dep in otool_deps(target):
        if dep.startswith(("/opt/homebrew/", "/usr/local/", "/Library/Frameworks/")):
            leaks.append(f"{target.relative_to(app_dir)} -> {dep}")

if leaks:
    raise RuntimeError("Nicht relokierte Bibliotheks-Referenzen gefunden:\n  " + "\n  ".join(leaks))

print(f"   ✓ {len(copied_dylibs)} Bibliotheken + Python {py_ver} + NumPy + FFmpeg/FFplay vollständig relokiert.")
EOF

# 7. Ad-hoc Code-Signierung (auf Apple Silicon nach install_name_tool zwingend erforderlich)
echo "🔐 Signiere App-Bundle (ad-hoc) ..."
sign_file() {
  codesign --force --sign - "$1" 2>/dev/null || codesign --force --sign - "$1"
}
while IFS= read -r -d '' f; do
  sign_file "$f"
done < <(find "$FRAMEWORKS_DIR" -maxdepth 1 -type f -name "*.dylib" -print0)
while IFS= read -r -d '' f; do
  sign_file "$f"
done < <(find "$PY_RES_DIR" -type f \( -name "*.so" -o -name "*.dylib" \) -print0)
sign_file "$PY_RES_DIR/Python"
sign_file "$PY_RES_DIR/bin/python3"
sign_file "$BIN_RES_DIR/ffmpeg"
sign_file "$BIN_RES_DIR/ffprobe"
sign_file "$BIN_RES_DIR/ffplay"
sign_file "$MACOS_DIR/$EXEC_NAME"
sign_file "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

# 8. DMG-Inhalt vorbereiten (App + Applications-Verknüpfung + kurze Anleitung)
DMG_ROOT="$STAGE_DIR/dmg_root"
ln -s /Applications "$DMG_ROOT/Applications"

cat >"$DMG_ROOT/Installation.txt" <<EOF
Arena DJ Soundboard v${PKG_VERSION} für macOS
=============================================

Installation:
1. Ziehe "Arena DJ Soundboard.app" in den Ordner "Applications" (Programme).
2. Öffne "Arena DJ Soundboard" aus dem Programme-Ordner oder über Spotlight.
3. Oben rechts in der Menüleiste erscheint das Kopfhörer-Symbol – der Browser
   öffnet sich automatisch unter http://localhost:8080.

Hinweis beim allerersten Start auf einem anderen Mac:
Da das Paket nicht kostenpflichtig über Apple notarisiert ist, zeigt macOS beim
ersten Öffnen ggf. einen Sicherheitshinweis an. Öffne dann:
Systemeinstellungen → Datenschutz & Sicherheit → ganz unten "Dennoch öffnen".

Deine Musik, Cue-Points und Einstellungen werden dauerhaft gespeichert unter:
~/Library/Application Support/Arena DJ Soundboard
EOF

# 9. Komprimiertes .dmg erzeugen
echo "💿 Erzeuge komprimiertes Disk-Image (.dmg) ..."
mkdir -p "$DIST_DIR"
rm -f "$OUT_DMG"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$DMG_ROOT" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$OUT_DMG" >/dev/null

DMG_SIZE="$(du -sh "$OUT_DMG" | awk '{print $1}')"
echo "✅ Erfolgreich erstellt: $OUT_DMG ($DMG_SIZE)"
echo "👉 Doppelklicke die .dmg-Datei und ziehe '${APP_NAME}.app' in Programme (Applications)."
