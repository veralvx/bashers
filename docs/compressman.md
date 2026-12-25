# compressman: why it works as it does

A directory of games, loose or in archives, to the format its emulator reads: CHD for the disc
consoles, RVZ for GameCube and Wii, ZIP for cartridges. `--decompress` reverses it and `--validate`
only reports. `compressman --help` is the manual. What it rests on:

- **A source is deleted last.** The converter must exit 0, its own verify pass,
  an independent proof hold (CHD size or frame count, RVZ disc SHA-1, ZIP
  CRC-32) and the output be on disk. The reverse asks the same of the extracted
  files. A duplicate under `--flatten` is deleted only while the output it
  duplicates still verifies.
- **A cue whose frames cannot be counted keeps its sources**: a `FILE` without a
  `TRACK`, two sector sizes in one file, or a track of an unusual type. chdman
  drops the first, and `chdman verify` compares a CHD with itself. A CHD whose
  extracted cue is of that kind is kept too, and one with subcode, which a cue
  cannot hold.
- **chdman reads a cue's keywords in capitals only**, and passes over a `file`,
  `track` or `pregap`: the bin, or the layout, would be lost. Such a sheet is
  refused, and one with no `TRACK`, on which chdman never ends.
- **`--m3u` writes a playlist anew only if all its lines are discs of the set.**
  In one with other lines it changes those of discs whose file is gone.
- **An RVZ holds one disc**, so a WBFS of several is refused.
- **Of a cue, a CHD keeps the tracks and gaps**, and not `CATALOG`, `ISRC`,
  `FLAGS`, CD-TEXT or an `INDEX` past 01.
- **An output directory is locked while something is converted into it.** The
  lock of a run is on the directory it began in, and `-r` there meets another
  run in a directory inside.
- **A file a sheet references is never an image of its own**, in any console's
  run. A lone data track converts, verifies and matches its own size, so every
  check passes while the set's audio is orphaned. So `.cue`, `.gdi`, `.ccd`
  and `.mds` files are read first, with names compared ignoring case, and a
  sheet with a missing reference also holds back the images that carry its
  name, alone or with a track's suffix. The sheet is the last file deleted, so an interrupted run leaves
  nothing unowned, and a track that another sheet still references is kept.
- **Two sheets do not hold an image back**: an `.mds` without its `.mdf`, which
  burning tools write beside a whole `.iso`, and, for the consoles that take no
  sheets (PSP, Wii, GameCube), one over a single `.iso`.
- **A sidecar in an archive follows the CHD whatever its name is**, and a
  different file already in its place fails the item: the archive, its only other
  copy, is about to go.
- **Gaps need no exception.** chdman (0.289) keeps `PREGAP` and `POSTGAP` out of
  `FRAMES`, so the frame count is compared for those cues too.
- **A GD-ROM CHD comes back as `.gdi`**: chdman refuses a single cue and bin for
  it. The tracks of a `.gdi` return byte for byte. Those of a Redump cue do not:
  chdman puts the gap before track 2 at the end of track 1, so the whole is
  identical and the files are cut elsewhere.
