# nanokeep in Blood `ui`, with one list in clots

A trial on Blood 0.0.25. It only looks and reports: there is no Trash, delete or quit button.

- `../blood/`: the scanner. `feed.blood` sends its results to a window, one category at a time.
- `app/`: one window with Processes, Cleanup and Disk, in Blood `ui`.
- `disk/`: the folder reader and size map behind the Disk page, adapted from [leech](https://github.com/cyriltovena/leech) a3a61fa by Cyril Tovena, MIT, see `disk/LICENSE`. It never follows links, never downloads files that are only in iCloud, and counts files with several names or clones once.
- `cleanup-clots/`: the Cleanup list in clots, in its own window. `cleanup.rx` is the source, `generate.sh` makes `generated.blood`, and `screen.blood` adds side-by-side rows, scrolling and resizing.
- `clots/`: clots 1901e64 by devagrawal09, MIT, see `clots/LICENSE`. Only `package.blood` and one line of `window_units.blood` differ: Blood 0.0.24 renamed `ui.engine.I64_MAX` to `std.i64.MAX`.

`./check.sh` tests, builds, compares both lists and takes pictures. `./measure.sh` takes the five numbers from `porting-plans/README.md`.
