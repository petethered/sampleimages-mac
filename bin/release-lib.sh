# Feed writers for bin/release.sh. Source it; don't run it. Pure functions: no network, no files.
# Tested by bin/test-release.sh.

# Escapes text for XML/HTML: & < > " '
xml_escape() {
    local s=$1
    s=${s//&/&amp;}; s=${s//</&lt;}; s=${s//>/&gt;}; s=${s//\"/&quot;}; s=${s//\'/&apos;}
    printf '%s' "$s"
}

# The Sparkle feed, holding only the newest release (Sparkle needs nothing older).
# appcast_xml <version> <build> <url> <length> <edSignature> <minOS> <pubDateRFC822> <notes>
appcast_xml() {
    local version=$1 build=$2 url=$3 length=$4 sig=$5 minos=$6 pubdate=$7 notes=$8
    cat <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Capture</title>
    <link>https://capture.sampleimages.com/download</link>
    <item>
      <title>Capture $(xml_escape "$version")</title>
      <pubDate>$(xml_escape "$pubdate")</pubDate>
      <sparkle:version>$(xml_escape "$build")</sparkle:version>
      <sparkle:shortVersionString>$(xml_escape "$version")</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(xml_escape "$minos")</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>$(xml_escape "$notes")</p>]]></description>
      <enclosure url="$(xml_escape "$url")" length="$(xml_escape "$length")" type="application/octet-stream" sparkle:edSignature="$(xml_escape "$sig")"/>
    </item>
  </channel>
</rss>
EOF
}

# What the web download page reads (web/src/download/DownloadPage.tsx, type Release).
# manifest_json <version> <build> <url> <minOS> <publishedAtUnix>
manifest_json() {
    python3 -c 'import json, sys
v, b, u, m, p = sys.argv[1:]
print(json.dumps({"version": v, "build": int(b), "url": u, "minimumSystemVersion": m, "publishedAt": int(p)}, indent=2))' "$@"
}

# Succeeds when build number $1 is greater than build number $2 (integers).
version_gt() { [[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && (( $1 > $2 )); }
