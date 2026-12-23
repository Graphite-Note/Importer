# Airtable import

Imported from Airtable's API on 2026-12-23.

Written: 9 notes, 4 bases, 5 attachments.

## Left out (10)

- the base “Private” was not imported: Airtable did not give this base or table (Invalid permissions, or the requested model was not found.): the token must have access to the base, and the scopes data.records:read and schema.bases:read.
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the form “Report a plant” was left out: a base shows records and has no form to fill in
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the descriptions of the table and its fields (2) were left out, as a base has no place for them
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: a result of “Yield per bed” that is no value (Infinity) was left out
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: a link of “Beds” to a record the import does not hold was left out
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: a button of “Shop” that opens no address was left out
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: “Summary” holds no text where Airtable failed to generate it
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: a result of “Yield per bed” that is no value (\#ERROR!) was left out
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the comments on 1 record were left out
- Airtable's API gives no interfaces, automations, extensions or history of changes

## Simplified (28)

- [[Airtable/Garden 2026/Plants.base|Plants.base]]: Airtable's API does not say which field a kanban's columns are: “By kind” has those of “Kind”, the first field of single choices
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: Airtable's API does not say which field a gallery takes its pictures from: “Pictures” shows “Photos”, the first with attachments
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the calendar “Sowing” became a table, as Bases have no such view
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the timeline “Seasons” became a table, as Bases have no such view
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the Gantt view “Plan” became a table, as Bases have no such view
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the amounts of “Price” are numbers without their currency, €
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the percentages of “Germination” are fractions, 0.5 for 50%
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the durations of “Watering” are numbers of seconds
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the ratings of “Stars” are numbers, at most 5
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: Airtable shows the times of “Last watered” in the time zone Europe/Zurich, which a property does not hold
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the lookup “Bed areas” was written as its values when imported, which do not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the barcodes of “Label” are text, without the kind of code they are
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the button “Shop” was written as the address it opens
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the generated text of “Summary” was written as it was when imported
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the formula “Next watering” was written as its value when imported, which does not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the rollup “Total area” was written as its value when imported, which does not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the count “Bed count” was written as its value when imported, which does not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the formula “Yield per bed” was written as its value when imported, which does not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the lookup “Bed photos” was written as its values when imported, which do not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: the lookup “Bed neighbours” was written as its values when imported, which do not follow later changes
- [[Airtable/Garden 2026/Plants.base|Plants.base]]: “Notes” is the notes' text, not a column of the base
- [[Airtable/Garden 2026/Beds.base|Beds.base]]: the kanban “Board” became a table: Airtable's API does not say which field its columns are, and the table has no field of single choices
- [[Airtable/Garden 2026/Beds.base|Beds.base]]: “About” is the notes' text, not a column of the base
- [[Airtable/Garden 2026/Diary.base|Diary.base]]: “Morning” is one of several rich texts, so it is a property, which shows its Markdown as written
- [[Airtable/Garden 2026/Diary.base|Diary.base]]: “Evening” is one of several rich texts, so it is a property, which shows its Markdown as written
- Airtable's API gives the names and types of the views and the fields a grid shows, but no view's filters, sorts, groups, colors or column widths: every view shows every record of its table
- links between records, computed values and choices are written as they were when imported: a link changed in one note does not change the note it leads to, and the colors of choices are not kept
- tags hold letters, digits, “-”, “\_” and “/”, so some were written another way: “full sun” as \#full-sun

## Notes and bases (13)

- [[Airtable/Garden 2026/Plants.base|Plants.base]]
- [[Airtable/Garden 2026/Plants/Sage|Sage]]
- [[Airtable/Garden 2026/Plants/Apple “Boskoop”|Apple “Boskoop”]]
- [[Airtable/Garden 2026/Plants/Untitled|Untitled]]
- [[Airtable/Garden 2026/Plants/Sage 2|Sage 2]]
- [[Airtable/Garden 2026/Beds.base|Beds.base]]
- [[Airtable/Garden 2026/Beds/North bed|North bed]]
- [[Airtable/Garden 2026/Beds/North bed 2|North bed 2]]
- [[Airtable/Garden 2026/Beds/A B shade|A B shade]]
- [[Airtable/Garden 2026/Harvests empty.base|Harvests empty.base]]
- [[Airtable/Garden 2026/Diary.base|Diary.base]]
- [[Airtable/Garden 2026/Diary/1|1]]
- [[Airtable/Garden 2026/Diary/10|10]]
