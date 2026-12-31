"""Lets BariStore install watch apps on an Apple Watch Series 3 or older. Run it in a-Shell on the iPhone:

    python3 series3.py          patch BariStore
    python3 series3.py undo     put BariStore's own files back

BariStore (https://github.com/barismd/BariStore, MIT) signs only the arm64_32 and arm64 code of a watch app and turns
away watches older than Series 4. A Series 3 runs armv7k code, which has the same 32-bit Mach-O layout as arm64_32,
so a few lines are enough. Updating BariStore undoes them: run this again after an update.
"""
import os
import sys

# file: [(what BariStore has, what it gets instead)]; each left side must be there exactly once.
EDITS = {
    "sign/codesign.py": [
        ("self.watch = is_arm64_32(head)\n", "self.watch = is_arm64_32(head) or is_armv7k(head)\n"),
        ("or is_arm64_32(data[off:off + 8]):\n",
         "or is_arm64_32(data[off:off + 8]) or is_armv7k(data[off:off + 12]):\n"),
        ("def is_arm64_32(data):\n",
         'def is_armv7k(data):\n'
         '    """A thin Mach-O of Series 0 to 3\'s armv7k code."""\n'
         '    return data[:4] == THIN_32 and len(data) >= 12 and _le32(data, 4) == 12 '
         'and _le32(data, 8) & 0xFFFFFF == 12\n'
         '\n\n'
         'def is_arm64_32(data):\n'),
    ],
    "device/watch.py": [
        ("def oldest_model(files):\n",
         'def oldest_model(files):\n'
         '    """1 where the app has armv7k code, which the old watches run, else what BariStore says."""\n'
         '    for path, data in files:\n'
         '        if "/" not in path and (codesign.is_armv7k(data) or data[:4] == b"\\xca\\xfe\\xba\\xbe" and any(\n'
         '                s[0] == 12 and s[1] & 0xFFFFFF == 12 for s in codesign.fat_slices(data))):\n'
         '            return 1\n'
         '    return newer_model(files)\n'
         '\n\n'
         'def newer_model(files):\n'),
    ],
}
KEPT = ".before-series3"


def read(path):
    with open(path, encoding="utf-8", newline="") as file:
        return file.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="") as file:
        file.write(text)


def main():
    args = sys.argv[1:]
    folders = [a for a in args if a != "undo"]
    app = folders[0] if folders else os.path.join(os.path.expanduser("~"), "Documents", ".baristore", "app", "baristore")
    paths = {name: os.path.join(app, *name.split("/")) for name in EDITS}
    for path in paths.values():
        if not os.path.isfile(path):
            sys.exit("BariStore is not where expected: %s" % path)

    if "undo" in args:
        kept = [path for path in paths.values() if os.path.isfile(path + KEPT)]
        for path in kept:
            os.replace(path + KEPT, path)
        print("BariStore's own files are back." if kept else "There is nothing to undo.")
        return

    # Work out every change first, so that a BariStore that differs is left untouched.
    changed = {}
    for name, edits in EDITS.items():
        text = read(paths[name])
        if "is_armv7k" in text:
            continue
        for has, gets in edits:
            if text.count(has) != 1:
                sys.exit("This BariStore differs from the one the patch was made for (%s). Nothing was changed." % name)
            text = text.replace(has, gets)
        compile(text, paths[name], "exec")
        changed[name] = text
    for name, text in changed.items():
        write(paths[name] + KEPT, read(paths[name]))
        write(paths[name], text)
    if changed:
        print("Done. Close BariStore and start it again.")
    else:
        print("Already done.")


if __name__ == "__main__":
    main()
