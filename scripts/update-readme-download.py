#!/usr/bin/env python3
"""Points the README's download link at a release build.

    scripts/update-readme-download.py <owner/repo> <tag> <build number> <commit sha> [README.md]

Replaces everything between the <!-- download:start --> and <!-- download:end --> markers.
The build workflow runs this after publishing each release.
"""
import datetime
import re
import sys

START = "<!-- download:start -->"
END = "<!-- download:end -->"


def main() -> int:
    if len(sys.argv) not in (5, 6):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    repo, tag, build, sha = sys.argv[1:5]
    path = sys.argv[5] if len(sys.argv) == 6 else "README.md"

    today = datetime.datetime.now(datetime.timezone.utc).strftime("%-d %B %Y")
    url = f"https://github.com/{repo}/releases/download/{tag}/NotchShelf.dmg"
    commit = f"https://github.com/{repo}/commit/{sha}"
    block = (
        f"{START}\n"
        f"**[Download NotchShelf.dmg]({url})**: build {build}, "
        f"from commit [`{sha[:7]}`]({commit}), built {today}.\n"
        f"{END}"
    )

    with open(path, encoding="utf-8") as f:
        text = f.read()
    pattern = re.compile(re.escape(START) + r".*?" + re.escape(END), re.DOTALL)
    if not pattern.search(text):
        print(f"{path} has no {START} … {END} block", file=sys.stderr)
        return 1
    updated = pattern.sub(lambda _: block, text, count=1)
    with open(path, "w", encoding="utf-8") as f:
        f.write(updated)
    print(f"README now links to {tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
