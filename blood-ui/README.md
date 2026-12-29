# nanokeep in Blood `ui`

One window with Processes, Cleanup and Disk, on Blood 0.0.25 and [BloodHeroUI](https://github.com/Porabuild/BloodHeroUI) 0.2.0. It only looks and reports: there is no Trash, delete or quit button.

```bash
./check.sh
```

This tests and builds everything, compares the scans and takes pictures. `./measure.sh` takes the five numbers from `porting-plans/README.md`.

## Parts

- `../blood/`: the scanner. `feed.blood` reads all categories at the same time and sends each one to the window when it is done. `kept.blood` remembers the last result.
- `app/`: the window.
- `disk/`: the folder reader and size map behind the Disk page. It never follows links, never downloads files that are only in iCloud, and counts files with several names or clones once.
- `cleanup-clots/`: a trial of the Cleanup list in clots, in its own window. `cleanup.rx` is the source, `generate.sh` makes `generated.blood`, and `screen.blood` adds side-by-side rows, scrolling and resizing.
- `clots/`: clots 1901e64 by devagrawal09, MIT, see `clots/LICENSE`. Only `package.blood` and one line of `window_units.blood` differ: Blood 0.0.24 renamed `ui.engine.I64_MAX` to `std.i64.MAX`.

`THIRD_PARTY.md` names the work that the window contains, and `check.sh` copies the licences into the app.

## Themes

The menu at the bottom left offers Blood, Graphite, Midnight, Moss and Paper. `themes.blood` has ten colours for each, and the text on the size map keeps a contrast of about 4.5 to 1 or more. `--theme NAME` chooses one for a single run.

In the Blood theme the size map is drawn as liquid, by the Metal shader in `liquid.blood`. It moves when you open a folder or push it with the pointer, and stops drawing once it is still. The other themes draw flat cells.

These parts are drawn by hand, because BloodHeroUI has nothing for them:

- the size map, its labels and the liquid
- the rows inside an open Cleanup category, and the row of numbers on top of it
- the arrow in the title of the sorted column
- the path and size beside the folder trail

## Why a click is fast

A click only shows something that was made before it. While somebody uses the window, it prepares the table for every sort and filter that is one click away, and the map and list of every folder that is one click away. Reading processes, folders and the disk happens on other threads. They wake the window through a pipe, and between events it sleeps.

```bash
build/NanokeepBlood.app/Contents/MacOS/nanokeep-blood --bench-clicks ~/Downloads
```

This prints the window's own work for every kind of click. Drawing the frame comes on top, and `--bench-sort 200` measures both together.

## Files it writes

- `~/Library/Application Support/nanokeep/theme`: the name of the theme.
- `~/Library/Caches/nanokeep/cleanup` and `disk`: the last results, shown at the next start with their age. Only you can read them. The Cleanup page always scans again. The disk is read again when the result is older than an hour, or with "Read again".
