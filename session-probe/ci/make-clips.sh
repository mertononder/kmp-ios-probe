#!/usr/bin/env bash
# Makes the probe's three synthetic clips (tones only, no speech) and writes them in three containers:
#   <clip>.ogg  Ogg/Opus source (the shape of a typical voice-prompt library)
#   <clip>.m4a  AAC-LC 48 kbps mono 48 kHz, transcoded from the source
#   <clip>.mp4  the Opus stream remuxed into MP4
#   <clip>.caf  the Opus stream remuxed into CAF
# and manifest.json with every file's duration as ffprobe reports it. Writes into ../clips; needs ffmpeg/ffprobe.
set -euo pipefail
cd "$(dirname "$0")/../clips"
make() { # name seconds filter
  ffmpeg -v error -y -f lavfi -i "$3" -t "$2" -ac 1 -ar 48000 -c:a libopus -b:a 32k "$1.ogg"
  ffmpeg -v error -y -i "$1.ogg" -c:a aac -b:a 48k -ac 1 -ar 48000 "$1.m4a"
  ffmpeg -v error -y -i "$1.ogg" -c:a copy "$1.mp4"
  ffmpeg -v error -y -i "$1.ogg" -c:a copy "$1.caf"
}
make c1 0.95 "sine=frequency=660:sample_rate=48000,afade=t=in:d=0.02,afade=t=out:st=0.9:d=0.05"
make c2 1.62 "aevalsrc=0.4*sin(2*PI*(440+60*t)*t):s=48000,afade=t=in:d=0.02,afade=t=out:st=1.55:d=0.07"
make c3 0.41 "sine=frequency=880:sample_rate=48000,afade=t=in:d=0.01,afade=t=out:st=0.37:d=0.04"
{
  echo "{"
  first=1
  for f in c1 c2 c3; do for e in ogg m4a mp4 caf; do
    d="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$f.$e")"
    [ $first -eq 1 ] || echo ","
    first=0
    printf '  "%s.%s": %s' "$f" "$e" "$d"
  done; done
  echo ""
  echo "}"
} > manifest.json
cat manifest.json
