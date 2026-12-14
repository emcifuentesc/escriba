#!/bin/bash
# Prints a one-item Sparkle appcast for a release.
# Usage: appcast.sh <version> <build-number> <dmg-url> <sign_update output: sparkle:edSignature="…" length="…"> <notes.md>
# The release notes go inline as Markdown, which Sparkle's update window shows as native text; the full release page
# is linked for the browser.
set -euo pipefail

version=$1
build=$2
url=$3
signature=$4
notes=$(sed 's/]]>/]] >/g' "$5")

cat <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Escriba</title>
    <link>https://github.com/emcifuentesc/escriba</link>
    <item>
      <title>Escriba $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[$notes]]></description>
      <sparkle:fullReleaseNotesLink>https://github.com/emcifuentesc/escriba/releases/tag/v$version</sparkle:fullReleaseNotesLink>
      <enclosure url="$url" type="application/x-apple-diskimage" $signature />
    </item>
  </channel>
</rss>
EOF
