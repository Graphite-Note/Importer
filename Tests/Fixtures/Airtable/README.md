# Airtable

A made-up account of two bases, as Airtable's Web API gives one: `workspace.json` holds the bases, their tables with fields and views, the records by table, and the attached files as text by their address. The base "Garden: 2026" has a field of each type the API documents, links in a circle, two records of one title, a record without any, a link to a record that does not exist, a formula that failed, a table without records and one named by numbers. The token does not reach the base "Private".

It is written after the pages of airtable.com/developers/web/api, not copied from a real base. The forms of a failed result (`{"error": "#ERROR!"}`, `{"specialValue": "Infinity"}`), of a mention in a rich text and of a check box there are not on those pages.

`expected` is the vault it must import as, written by the tests with `IMPORTER_RECORD_EXPECTED=1`. Read a newly written one through by hand before committing it. `FakeAirtable` (`Tests/NoteAppImportTests/AirtableAPITestSupport.swift`) serves the account two records a page.
