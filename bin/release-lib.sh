# Release helpers for bin/release.sh (feed writers and the parsing it relies on). Source it; don't run it. Pure functions: no network, no files.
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
    <title>SampleImages</title>
    <link>https://sampleimages.com/download</link>
    <item>
      <title>SampleImages $(xml_escape "$version")</title>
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
build_gt() { [[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && (( $1 > $2 )); }

# What the live latest.json says about the current release, from its HTTP status and content type:
#   none  (404: nothing released yet)   live  (200 JSON)   error  (anything else: don't guess)
live_state() {
    local code=$1 type=$2
    if [[ $code == 404 ]]; then echo none
    elif [[ $code == 200 && $type == *json* ]]; then echo live
    else echo error; fi
}

# sign_update's output ('sparkle:edSignature="…" length="…"') → "<signature> <length>", or nothing.
parse_sign_update() {
    local sig len
    sig=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$1")
    len=$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$1")
    [[ -n $sig && -n $len ]] && echo "$sig $len"
    return 0
}

# The dmg's file name for a version: SampleImages-<version>.dmg.
dmg_name() { echo "SampleImages-$1.dmg"; }
