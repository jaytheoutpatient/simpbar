#!/usr/bin/env python3
"""Apply the generated Zen userChrome.css to every Zen profile.

Zen/Firefox profile directory names contain a random suffix
(e.g. `abc123.Default (release)`), so a matugen `output_path` cannot point at
one reliably. matugen instead renders to a stable staging file, and this
post_hook copies it into each profile's chrome/ directory and makes sure the
legacy userChrome stylesheet pref is enabled.

Usage:
    zen-apply.py [generated userChrome.css]

Native installs (`~/.config/zen`) and the Flatpak layout
(`~/.var/app/app.zen_browser.zen/.config/zen`) are both handled.
"""

import glob
import os
import shutil
import sys

PREF = "toolkit.legacyUserProfileCustomizations.stylesheets"


def profile_dirs() -> list[str]:
    roots = [
        os.path.expanduser("~/.config/zen"),
        os.path.expanduser("~/.var/app/app.zen_browser.zen/.config/zen"),
    ]
    profiles: list[str] = []
    for root in roots:
        for path in glob.glob(os.path.join(root, "*")):
            if os.path.isdir(path):
                profiles.append(path)
    return profiles


def enable_pref(prefs: str) -> None:
    try:
        with open(prefs, "r", encoding="utf-8") as f:
            lines = f.readlines()
    except FileNotFoundError:
        lines = []

    out: list[str] = []
    found = False
    for line in lines:
        if PREF in line:
            found = True
            out.append(f'user_pref("{PREF}", true);\n')
        else:
            out.append(line)
    if not found:
        out.append(f'user_pref("{PREF}", true);\n')

    with open(prefs, "w", encoding="utf-8") as f:
        f.writelines(out)


def main() -> int:
    src = os.path.expanduser(
        sys.argv[1] if len(sys.argv) > 1 else "~/.config/simpbar/zen-userchrome.css"
    )
    if not os.path.isfile(src):
        print(f"zen-apply: {src} not generated, skipping", file=sys.stderr)
        return 0

    profiles = profile_dirs()
    if not profiles:
        print("zen-apply: no Zen profiles found, skipping", file=sys.stderr)
        return 0

    for profile in profiles:
        chrome = os.path.join(profile, "chrome")
        os.makedirs(chrome, exist_ok=True)
        shutil.copyfile(src, os.path.join(chrome, "userChrome.css"))
        enable_pref(os.path.join(profile, "prefs.js"))
        print(f"zen-apply: themed {profile}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
