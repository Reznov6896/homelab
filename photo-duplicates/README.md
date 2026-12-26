# Photo duplicates, compared by their decoded pixels

Finding duplicates in an Immich library. Photos are grouped only when their decoded pixels are identical. Videos are compared on samples, so their match is weaker. Nothing is deleted: the groups go to Immich's "Duplicates" page for a manual choice.

[`pixel-hash.sh`](pixel-hash.sh) does the first step for images, with any photo folder. It's a rewrite: the scripts of the original pass were made for one library, wrote straight to Immich's database and weren't kept, so the rest is only described here.

## Use

Needs `ffmpeg`. It reads the images and prints a hash of their pixels, and `uniq` shows the groups:

```bash
find ~/photos -iname '*.jpg' -print0 | xargs -0 ./pixel-hash.sh | sort | uniq -w 64 --all-repeated=separate
```

An image that can't be decoded to the end is listed apart, never grouped. HEIC isn't supported. [Tests](../tests/test-pixel-hash.sh).

## Why Immich did not see them

- The same export from an online photo service was imported several times into different folders, and the files don't come out with the same bytes each time. When the pixels are the same, this method finds the copies. When the image was compressed again, the pixels change and it misses them.
- For an external library, Immich's checksum depends on the file path, not its content (`sha1-path`). Measured: not one pair of identical checksums, while many files had the same name and size.

## What does not work

| Rule | Result |
| --- | --- |
| "Same size, looks the same" | **wrong in 48 %** of pairs: 60 of 126 differed once decoded (burst shots with the same byte size). The files had only been moved, and all were moved back using the log of moves |
| AI embedding distance | groups *similar* photos: the shots of a burst end up together |
| Nearest-neighbour search | incomplete: top-*k* truncates large groups, items without an embedding are invisible |

## Method

1. Decode everything and hash the pixels (SHA-256), not the file: copies differing only in metadata stay identical.
2. Group by exact hash equality: no threshold.
3. Videos: 12 frames from the first 2 s, plus a cross-check at 10, 50 and 90 % of the duration, which split 0.4 % of the groups (same start, different ending). Sound isn't compared.
4. Undecodable files: whole-file hash.

## Delivery

- Groups written into Immich's own "Duplicates" page. No file touched; an undo script restores the previous state.
- Before writing to Immich's database, the query behind the "Duplicates" page was read in its source (Immich v3.2): the page dissolves any group in which the logged-in user sees only one item, and items without EXIF silently disappear (none here).
- The groups were reviewed by hand in the app.

Trash: deleted items stay 60 days, then Immich deletes the files from disk, external libraries included (read in its code). Before the first purge, 5 trashed files were looked up in the backup's monthly snapshot (kept 2 years) and all 5 were there.

## Two hashing mistakes

- `ffmpeg … | sha256sum` returns 64 characters even when `ffmpeg` is killed halfway (OOM), and the exit code of a pipe is the last command's. Measured afterwards: 13 % of the hashes came from half-decoded images. Fix, also in `pixel-hash.sh`: hash inside ffmpeg (`-f hash -hash sha256`), and require exit code 0 and 64 characters.
- Of the items first reported as unreadable, 99.6 % had never been opened: Immich stores items under two roots (external libraries and uploads) and the hashing container mapped only one. Found by sorting the failures by exit code and path.

A few damaged photos and the items added after the pass were left out.
