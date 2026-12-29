"""Build the optional iOS transport, relocate its library dependencies and sign the local copies."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys

def output(*args):
    return subprocess.check_output(args, text=True).strip()

def run(*args):
    subprocess.run(args, check=True)

destination = Path(sys.argv[1]) / "Contents/Frameworks"
destination.mkdir(exist_ok=True, parents=True)
plugin = destination / "IOSFiles.dylib"
flags = shlex.split(output("pkg-config", "--cflags", "--libs", "libimobiledevice-1.0", "libplist-2.0"))
run("xcrun", "clang", "-O2", "-dynamiclib", "Tools/IOSFiles.c", "-ISources/CPhone/include", *flags,
    "-Wl,-headerpad_max_install_names", "-Wl,-install_name,@loader_path/IOSFiles.dylib", "-o", plugin)

copied = {}
def relocate(binary):
    commands = ["install_name_tool", "-id", "@loader_path/" + binary.name]
    lines = output("otool", "-L", binary).splitlines()
    for line in lines[2:]:
        old = line.strip().split(" (compatibility version", 1)[0]
        if old.startswith(("/System/", "/usr/lib/")):
            continue
        source = Path(old).resolve(strict=True)
        target = destination / source.name
        if target.name in copied and copied[target.name] != source:
            raise RuntimeError(f"Ambiguous dependency {target.name}")
        if target.name not in copied:
            copied[target.name] = source
            shutil.copyfile(source, target)
            os.chmod(target, 0o755)
            relocate(target)
        commands.extend(["-change", old, "@loader_path/" + target.name])
    run(*commands, binary)
    run("codesign", "--force", "--sign", "-", binary)

relocate(plugin)
licenses = destination.parent / "Resources" / "Licenses"
licenses.mkdir(exist_ok=True, parents=True)
for path in copied.values():
    if path.name.startswith("libcrypto."):
        license_path = path.parent.parent / "LICENSE.txt"
        if license_path.exists():
            shutil.copyfile(license_path, licenses / "OpenSSL.txt")
