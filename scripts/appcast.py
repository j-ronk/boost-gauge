#!/usr/bin/python3
"""Writes a one-release Sparkle appcast to stdout. scripts/release.sh calls it after signing the DMG; the app's feed
is the appcast attached to the latest GitHub release, so only the newest version needs to be in it."""
import argparse
import email.utils
import sys
import time
from xml.sax.saxutils import escape, quoteattr


def appcast(a):
    when = email.utils.formatdate(a.date if a.date is not None else time.time(), usegmt=True)
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>{escape(a.title)}</title>
    <item>
      <title>Version {escape(a.version)}</title>
      <pubDate>{when}</pubDate>
      <sparkle:version>{escape(a.build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(a.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(a.min_system)}</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>{escape(a.notes_url)}</sparkle:releaseNotesLink>
      <enclosure url={quoteattr(a.url)} length="{a.length}" type="application/octet-stream" sparkle:edSignature={quoteattr(a.signature)}/>
    </item>
  </channel>
</rss>
"""


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--title", default="Boost Gauge")
    p.add_argument("--version", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--min-system", required=True)
    p.add_argument("--url", required=True)
    p.add_argument("--notes-url", required=True)
    p.add_argument("--length", type=int, required=True)
    p.add_argument("--signature", required=True)
    p.add_argument("--date", type=float, help="Unix time for pubDate; now if left out")
    a = p.parse_args()
    if a.length <= 0:
        sys.exit("appcast: length must be positive")
    if not a.signature.strip():
        sys.exit("appcast: empty signature")
    sys.stdout.write(appcast(a))


if __name__ == "__main__":
    main()
