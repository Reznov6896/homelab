#!/bin/bash
# Runs pixel-hash.sh on small images made by ffmpeg. Works in a new temporary folder and leaves it there.
set -u
SCRIPT="$(cd "$(dirname "$0")/../photo-duplicates" && pwd)/pixel-hash.sh"
T=$(mktemp -d); cd "$T" || exit 1
ok=0; ko=0
is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
}
make() { ffmpeg -nostdin -v error "$@" || exit 1; }
hash_of() { "$SCRIPT" "$1" 2> /dev/null | cut -c1-64; }
same() { if [ -n "$(hash_of "$1")" ] && [ "$(hash_of "$1")" = "$(hash_of "$2")" ]; then echo same; else echo different; fi; }

make -f lavfi -i testsrc2=s=640x480 -frames:v 1 -q:v 2 "it's a photo.jpg"
make -i "it's a photo.jpg" -c copy -metadata comment="other metadata" copy.jpg
# the same picture with a comment block (FF FE, length, text) after the first two bytes
{ head -c 2 copy.jpg; printf '\xff\xfe\x00\x0fanother date.'; tail -c +3 copy.jpg; } > dated.jpg
make -i copy.jpg -q:v 10 compressed-again.jpg
make -i copy.jpg lossless.png
make -i copy.jpg -vf "drawbox=x=300:y=200:w=2:h=2:color=red:t=fill" retouched.png
head -c $(($(stat -c %s copy.jpg) / 2)) copy.jpg > cut.jpg
make -f lavfi -i color=black:s=400x300 -frames:v 1 wide.png; make -f lavfi -i color=black:s=300x400 -frames:v 1 tall.png
make -f lavfi -i "color=red@1.0:s=64x64,format=rgba" -frames:v 1 opaque.png; make -f lavfi -i "color=red@0.0:s=64x64,format=rgba" -frames:v 1 transparent.png
make -f lavfi -i testsrc=s=64x64:r=1:d=3 long.gif; make -f lavfi -i testsrc=s=64x64:r=1:d=1 short.gif
echo "not an image" > text.jpg; cp copy.jpg photo.heic

is "the bytes of the dated copy differ" 1 "$(cmp -s copy.jpg dated.jpg; echo $?)"
is "other metadata, same pixels" same "$(same "it's a photo.jpg" dated.jpg)"
is "a compressed copy is another image" different "$(same copy.jpg compressed-again.jpg)"
is "a few pixels changed is another image" different "$(same lossless.png retouched.png)"
is "same colour, other shape is another image" different "$(same wide.png tall.png)"
is "same colour, transparent, is another image" different "$(same opaque.png transparent.png)"
is "same first frame, longer animation is another image" different "$(same long.gif short.gif)"
for f in cut.jpg text.jpg photo.heic missing.jpg; do
  is "$f gives no hash" "exit 1, 0 lines" "$("$SCRIPT" "$f" > out 2> /dev/null; echo "exit $?, $(wc -l < out) lines")"
done
is "one bad image doesn't hide the others" 2 "$("$SCRIPT" copy.jpg cut.jpg dated.jpg 2> /dev/null | wc -l)"
is "the command of the page groups the copies" 3 "$(find . -name '*.jpg' -print0 | xargs -0 "$SCRIPT" 2> /dev/null | sort | uniq -w 64 --all-repeated=separate | grep -c jpg)"
is "no argument, nothing runs" 2 "$("$SCRIPT" 2> /dev/null; echo $?)"
echo "$ok passed, $ko failed"
[ "$ko" -eq 0 ]
