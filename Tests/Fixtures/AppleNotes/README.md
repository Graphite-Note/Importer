# AppleNotes

A made-up library of Apple's Notes, written after published descriptions of its form: Apple publishes none, and nothing of a real library is in it.

`make-library.py` writes `export` with Python's own SQLite, so that the reader is tested on a database SQLite wrote: pages of 1 KB, some of them SQLite's own maps of the others, a note's text over several pages, and the last changes left in the write-ahead log. The database and its log are base64 text, their names ending in `.base64`, which the tests decode. `expected` is the vault the library must import as, written by the tests with `IMPORTER_RECORD_EXPECTED=1`. Read a newly written one through by hand before committing it.
