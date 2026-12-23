#!/usr/bin/env python3
"""
File: make-library.py
---------------------
Layer: Tests
Description: Writes the made-up library of Apple's Notes in `export`, its database by SQLite itself: small pages, rows
             over several of them, and the last changes left in the write-ahead log. The database is written as base64
             text, which the tests decode. It reads nothing.

Authors: Bahey Shalash
Version: 0.1
Date: 23/12/2026
"""

import base64
import gzip
import pathlib
import shutil
import sqlite3
import struct
import tempfile

EXPORT = pathlib.Path(__file__).resolve().parent / "export"
ACCOUNT = "Accounts/11111111-1111-4111-8111-111111111111"


def identifier(number):
    return f"{number:08X}-0000-4000-8000-{number:012X}"


# Protocol Buffers messages.

def varint(number):
    number &= (1 << 64) - 1
    result = bytearray()
    while True:
        result.append(number & 0x7F | (0x80 if number > 0x7F else 0))
        number >>= 7
        if not number:
            return bytes(result)


def number(field, value):
    return varint(field << 3) + varint(value)


def data(field, value):
    value = value.encode() if isinstance(value, str) else value
    return varint(field << 3 | 2) + varint(len(value)) + value


def fraction(field, value):
    return varint(field << 3 | 5) + struct.pack("<f", value)


# A note's text: runs of (text, paragraph, style).

def paragraph(kind=None, indent=0, done=None, quote=0):
    fields = b"" if kind is None else number(1, kind)
    if indent:
        fields += number(4, indent)
    if done is not None:
        fields += data(5, data(1, b"\x01" * 16) + number(2, int(done)))
    if quote:
        fields += number(8, quote)
    return data(2, fields)


TITLE, HEADING, SUBHEADING, BODY, CODE = paragraph(0), paragraph(1), paragraph(2), paragraph(3), paragraph(4)
BOLD, ITALIC, UNDERLINED, STRUCK = number(5, 1), number(5, 2), number(6, 1), number(7, 1)


def attached(key, kind, style=BODY):
    return ("\ufffc", style, data(12, data(1, key) + data(2, kind)))


def text(runs):
    message = data(2, "".join(run[0] for run in runs))
    for run in runs:
        run = (*run, b"", b"")
        message += data(5, number(1, len(run[0].encode("utf-16-le")) // 2) + (run[1] or BODY) + run[2])
    return message


def note_document(runs):
    return gzip.compress(number(1, 0) + data(2, number(1, 0) + number(2, 0) + data(3, text(runs))), mtime=0)


# The objects by which Notes merges a table.

class Objects:
    NAMES = ["identity", "crRows", "UUIDIndex", "crColumns", "cellColumns", "self", "crTableColumnDirection"]
    KINDS = ["com.apple.CRDT.NSNumber", "com.apple.CRDT.NSString", "com.apple.CRDT.NSUUID", "com.apple.notes.CRTable", "com.apple.notes.ICTable"]

    def __init__(self):
        self.objects, self.identifiers = [], []

    def add(self, value):
        self.objects.append(value)
        return len(self.objects) - 1

    def map(self, kind, parts):
        entries = b"".join(data(3, number(1, self.NAMES.index(name)) + data(2, value)) for name, value in parts)
        return self.add(data(13, number(1, self.KINDS.index(kind)) + entries))

    def uuid(self, value):
        self.identifiers.append(value)
        return self.map("com.apple.CRDT.NSUUID", [("UUIDIndex", number(2, len(self.identifiers) - 1))])

    @staticmethod
    def reference(place):
        return number(6, place)

    def dictionary(self, pairs):
        return b"".join(data(1, data(1, self.reference(key)) + data(2, self.reference(value))) for key, value in pairs)

    def ordered(self, seed, count):
        listed, contents, elements, items = b"", [], [], []
        for index in range(count):
            place, item = bytes([seed, index, 1] + [0] * 13), bytes([seed, index, 2] + [0] * 13)
            place_object, item_object = self.uuid(place), self.uuid(item)
            listed += data(2, number(1, index) + data(2, place))
            contents.append((place_object, item_object))
            elements.append((item_object, item_object))
            items.append(item_object)
        ordering = data(1, data(1, b"") + listed) + data(2, self.dictionary(contents))
        return self.add(data(16, data(1, ordering) + data(2, self.dictionary(elements)))), items

    def message(self):
        fields = b"".join(data(3, value) for value in self.objects) + b"".join(data(4, name) for name in self.NAMES)
        fields += b"".join(data(5, kind) for kind in self.KINDS) + b"".join(data(6, value) for value in self.identifiers)
        return gzip.compress(number(1, 0) + data(2, number(1, 0) + number(2, 0) + data(3, fields)), mtime=0)


def table(rows):
    objects = Objects()
    # Notes writes the table's own object first.
    own = objects.add(b"")
    row_set, row_items = objects.ordered(1, len(rows))
    column_set, column_items = objects.ordered(2, len(rows[0]))
    columns = []
    for column, column_item in enumerate(column_items):
        cells = [(row_items[row], objects.add(data(10, text(rows[row][column])))) for row in range(len(rows)) if rows[row][column]]
        columns.append((column_item, objects.add(data(6, objects.dictionary(cells)))))
    cell_columns = objects.add(data(6, objects.dictionary(columns)))
    direction = objects.map("com.apple.CRDT.NSString", [("self", data(4, "CRTableColumnDirectionLeftToRight"))])
    objects.map("com.apple.notes.ICTable", [("crRows", objects.reference(row_set)), ("crColumns", objects.reference(column_set)),
                                            ("cellColumns", objects.reference(cell_columns)), ("crTableColumnDirection", objects.reference(direction))])
    objects.objects[own] = objects.objects.pop()
    return objects.message()


def gallery(keys):
    objects = Objects()
    listed = b""
    for key in keys:
        listed += data(1, data(2, objects.reference(objects.map("com.apple.CRDT.NSString", [("self", data(4, key))]))))
    objects.add(data(5, listed))
    return objects.message()


# The database.

ENTITIES = [(1, "ICCloudSyncingObject", 0), (3, "ICBaseAttachment", 1), (4, "ICAttachment", 3), (5, "ICInlineAttachment", 3), (10, "ICMedia", 1),
            (11, "ICNote", 1), (12, "ICNoteContainer", 1), (13, "ICAccount", 12), (14, "ICFolder", 12), (18, "ICNoteData", 0)]
ENTITY = {name: key for key, name, _ in ENTITIES}
COLUMNS = {
    "INTEGER": ["ZMARKEDFORDELETION", "ZISPASSWORDPROTECTED", "ZISPINNED", "ZFOLDERTYPE", "ZACCOUNT7", "ZOWNER", "ZPARENT", "ZFOLDER", "ZNOTEDATA", "ZNOTE", "ZNOTE1",
                "ZMEDIA", "ZPARENTATTACHMENT"],
    "TIMESTAMP": ["ZCREATIONDATE", "ZCREATIONDATE1", "ZCREATIONDATE3", "ZMODIFICATIONDATE", "ZMODIFICATIONDATE1"],
    "VARCHAR": ["ZIDENTIFIER", "ZTITLE", "ZTITLE1", "ZTITLE2", "ZNAME", "ZFILENAME", "ZTYPEUTI", "ZTYPEUTI1", "ZURLSTRING", "ZALTTEXT", "ZTOKENCONTENTIDENTIFIER",
                "ZADDITIONALINDEXABLETEXT", "ZSNIPPET", "ZSMARTFOLDERQUERYJSON", "ZGENERATION1", "ZFALLBACKIMAGEGENERATION"],
    "BLOB": ["ZMERGEABLEDATA1", "ZCRYPTOTAG"],
}


class Library:
    def __init__(self, path):
        self.connection = sqlite3.connect(path, isolation_level=None)
        run = self.connection.execute
        run("PRAGMA page_size = 1024")
        run("PRAGMA auto_vacuum = 2")
        run("PRAGMA journal_mode = WAL")
        run("PRAGMA wal_autocheckpoint = 0")
        columns = ", ".join(f"{name} {kind}" for kind, names in COLUMNS.items() for name in names)
        run(f"CREATE TABLE ZICCLOUDSYNCINGOBJECT ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, {columns} )")
        run("CREATE TABLE ZICNOTEDATA ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZNOTE INTEGER, ZCRYPTOTAG BLOB, ZDATA BLOB )")
        run("CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER)")
        run("CREATE INDEX ZICNOTEDATA_ZNOTE_INDEX ON ZICNOTEDATA (ZNOTE)")
        for key, name, parent in ENTITIES:
            run("INSERT INTO Z_PRIMARYKEY VALUES (?, ?, ?, 0)", (key, name, parent))

    def add(self, entity, **values):
        values = {"Z_ENT": ENTITY[entity], "Z_OPT": 1, **values}
        names = ", ".join(values)
        return self.connection.execute(f"INSERT INTO ZICCLOUDSYNCINGOBJECT ({names}) VALUES ({', '.join('?' * len(values))})", list(values.values())).lastrowid

    def note(self, title, runs, folder, key, created=700000000.0, modified=760000000.5, **values):
        note = self.add("ICNote", ZTITLE1=title, ZFOLDER=folder, ZIDENTIFIER=key, ZCREATIONDATE3=created, ZMODIFICATIONDATE1=modified, **values)
        body = note_document(runs) if isinstance(runs, list) else runs
        place = self.connection.execute("INSERT INTO ZICNOTEDATA (Z_ENT, Z_OPT, ZNOTE, ZDATA) VALUES (?, 1, ?, ?)", (ENTITY["ICNoteData"], note, body)).lastrowid
        self.connection.execute("UPDATE ZICCLOUDSYNCINGOBJECT SET ZNOTEDATA = ? WHERE Z_PK = ?", (place, note))
        return note


def picture(name):
    """What stands for a picture: words, as the tests only copy it."""
    return f"The picture {name}, made up.\n".encode()


def main():
    files = {}
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder) / "NoteStore.sqlite"
        library = Library(path)
        account = library.add("ICAccount", ZNAME="iCloud", ZIDENTIFIER="11111111-1111-4111-8111-111111111111")
        notes = library.add("ICFolder", ZTITLE2="Notes", ZOWNER=account, ZIDENTIFIER="DefaultFolder-CloudKit")
        garden = library.add("ICFolder", ZTITLE2="Garden", ZOWNER=account, ZIDENTIFIER=identifier(1))
        beds = library.add("ICFolder", ZTITLE2="Raised beds", ZOWNER=account, ZPARENT=garden, ZIDENTIFIER=identifier(2))
        deleted = library.add("ICFolder", ZTITLE2="Recently Deleted", ZOWNER=account, ZFOLDERTYPE=1, ZIDENTIFIER="TrashFolder-CloudKit")
        library.add("ICFolder", ZTITLE2="Everything pinned", ZOWNER=account, ZSMARTFOLDERQUERYJSON='{"pinned":true}', ZIDENTIFIER=identifier(3))

        # A note with every style. Its rows are written, then moved into the database itself.
        inline = "com.apple.notes.inlinetextattachment."
        plan = library.note("Garden plan", [
            ("Garden plan\n", TITLE), ("Spring\n", HEADING), ("Before March\n", SUBHEADING),
            ("Order ",), ("seeds", BODY, BOLD), (" and ",), ("compost", BODY, ITALIC), (", ",), ("not", BODY, UNDERLINED), (" ",), ("peat", BODY, STRUCK), (". 🌱 Area: 12 m",),
            ("2", BODY, number(8, 1)), ("\n",), ("Important", BODY, number(14, 3)), (" and ",), ("red", BODY, data(10, fraction(1, 0.8) + fraction(2, 0.1) + fraction(3, 0.1) + fraction(4, 1.0))),
            ("\n",), ("See ",), ("the seed list", BODY, data(9, f"applenotes://showNote?identifier={identifier(12).lower()}")), (" or ",),
            attached(identifier(20), inline + "link"), (", and ",), ("the shop", BODY, data(9, "https://example.com/seeds")), (". ",), attached(identifier(21), inline + "hashtag"), ("\n",),
            ("Dig\n", paragraph(103, done=True)), ("Water\n", paragraph(103, done=False)), ("Twice a day in summer\n", paragraph(103, indent=1, done=False)),
            ("Beans\n", paragraph(100)), ("Climbing\n", paragraph(101, indent=1)), ("Peas\n", paragraph(100)), ("First\n", paragraph(102)), ("Second\n", paragraph(102)),
            ("rows = 4\n", CODE), ("    spacing = 30\n", CODE), ("Plant what you eat.\n", paragraph(3, quote=1)), ("Beds:\n",), attached(identifier(22), "com.apple.notes.table"), ("\n",),
            attached(identifier(23), "public.png"), ("\n",), attached(identifier(24), "com.apple.paper"), ("\n",), attached(identifier(25), "com.apple.notes.gallery"),
        ], garden, identifier(11), ZISPINNED=1)
        library.add("ICInlineAttachment", ZNOTE1=plan, ZIDENTIFIER=identifier(20), ZTYPEUTI1=inline + "link", ZALTTEXT="Seed list", ZTOKENCONTENTIDENTIFIER=f"applenotes:note/{identifier(12).lower()}?ownerIdentifier=_made")
        library.add("ICInlineAttachment", ZNOTE1=plan, ZIDENTIFIER=identifier(21), ZTYPEUTI1=inline + "hashtag", ZALTTEXT="#garden", ZTOKENCONTENTIDENTIFIER="GARDEN")
        library.add("ICAttachment", ZNOTE=plan, ZIDENTIFIER=identifier(22), ZTYPEUTI="com.apple.notes.table",
                    ZMERGEABLEDATA1=table([[[("Bed", BODY, BOLD)], [("Plant", BODY, BOLD)]], [[("1",)], [("Beans | peas",)]], [[("2",)], []]]))
        photo = library.add("ICMedia", ZIDENTIFIER=identifier(40), ZFILENAME="Bed.png")
        library.add("ICAttachment", ZNOTE=plan, ZIDENTIFIER=identifier(23), ZTYPEUTI="public.png", ZMEDIA=photo)
        files[f"{ACCOUNT}/Media/{identifier(40)}/Bed.png"] = picture("Bed")
        library.add("ICAttachment", ZNOTE=plan, ZIDENTIFIER=identifier(24), ZTYPEUTI="com.apple.paper", ZFALLBACKIMAGEGENERATION="1_AB")
        files[f"{ACCOUNT}/FallbackImages/{identifier(24)}/1_AB/FallbackImage.png"] = picture("of the drawing")
        pages = library.add("ICAttachment", ZNOTE=plan, ZIDENTIFIER=identifier(25), ZTYPEUTI="com.apple.notes.gallery", ZMERGEABLEDATA1=gallery([identifier(27), identifier(26)]))
        for page in (26, 27):
            media = library.add("ICMedia", ZIDENTIFIER=identifier(page + 20), ZFILENAME=f"Page {page - 25}.png")
            library.add("ICAttachment", ZNOTE=plan, ZIDENTIFIER=identifier(page), ZTYPEUTI="public.png", ZMEDIA=media, ZPARENTATTACHMENT=pages)
            files[f"{ACCOUNT}/Media/{identifier(page + 20)}/Page {page - 25}.png"] = picture(f"Page {page - 25}")
        # Varied words, so that the text stays larger than a page once compressed.
        words = [f"{index}. {index * 7919 % 10007:x} {index * 104729 % 99991:x}" for index in range(600)]
        library.note("Seed list", [("Seed list\n", TITLE), ("\n".join(words),)], beds, identifier(12))
        library.connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")

        # What follows stays in the log.
        library.note("Diary", b"\x00" * 64, notes, identifier(13), ZISPASSWORDPROTECTED=1, ZCRYPTOTAG=b"\x01" * 16)
        library.note("Thrown away", [("Thrown away\n", TITLE), ("x",)], deleted, identifier(14))
        library.add("ICNote", ZIDENTIFIER=identifier(15))
        lost = library.add("ICMedia", ZIDENTIFIER=identifier(41), ZFILENAME="Plan of 2024.pdf")
        late = library.note("Added last", [("Added last\n", TITLE), ("Only in the log.\n",), attached(identifier(28), "com.adobe.pdf")], notes, identifier(16))
        library.add("ICAttachment", ZNOTE=late, ZIDENTIFIER=identifier(28), ZTYPEUTI="com.adobe.pdf", ZMEDIA=lost)
        library.connection.execute("UPDATE ZICCLOUDSYNCINGOBJECT SET ZTITLE2 = 'Kitchen garden' WHERE Z_PK = ?", (garden,))
        for name in ("NoteStore.sqlite", "NoteStore.sqlite-wal"):
            files[name] = (pathlib.Path(folder) / name).read_bytes()
        library.connection.close()

    shutil.rmtree(EXPORT, ignore_errors=True)
    for name, content in files.items():
        is_database = name.startswith("NoteStore")
        target = EXPORT / (name + ".base64" if is_database else name)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(base64.encodebytes(content) if is_database else content)


main()
