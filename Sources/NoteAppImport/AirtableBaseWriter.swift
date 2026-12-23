/**
 * File: AirtableBaseWriter.swift
 * ------------------------------
 * Layer: Note apps
 * Description: An Airtable table written as an Obsidian base over its records' notes: its grids, galleries and kanbans as
 *              table, cards and Kanban views, and its other views as tables, with what Airtable's API does not say of a
 *              view reported.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

enum AirtableBaseWriter {
    /// The base of `table` over the notes of `folder`. With `showsTitles` (some record's note is not named by its whole
    /// title) the records' names are their titles, each a link to its note.
    static func base(of table: AirtableTable, folder: VaultPath, showsTitles: Bool, findings: inout ReaderFindings) -> BaseFile {
        let titleKey = showsTitles ? "formula.title" : "file.name"
        let body = table.bodyField?.identifier
        let shown = table.otherFields.filter { $0.identifier != body }
        let allColumns = [titleKey] + shown.map { column(of: $0) }

        var views: [BaseFile.View] = []
        var viewNames = VaultFolderNames()
        for view in table.views {
            let name = view.name.isEmpty ? "View" : view.name
            guard view.type != "form" else {
                findings.add(.leftOut, "the form “\(name)” was left out: a base shows records and has no form to fill in")
                continue
            }
            var written = BaseFile.View(type: "table", name: viewNames.claim(stem: name), order: allColumns)
            switch view.type {
            case "grid":
                // The order of the columns is the grid's, the primary field first.
                if let identifiers = view.visibleFieldIdentifiers {
                    written.order = [titleKey]
                    for identifier in identifiers {
                        guard let field = shown.first(where: { $0.identifier == identifier }) else { continue }
                        let column = column(of: field)
                        if !written.order.contains(column) { written.order.append(column) }
                    }
                }
            case "gallery":
                written.type = "cards"
                if let cover = shown.first(where: { $0.kind == .attachments }) {
                    written.image = "note." + cover.propertyName
                    findings.add(.simplified, "Airtable's API does not say which field a gallery takes its pictures from: “\(name)” shows "
                        + "“\(cover.name)”, the first with attachments")
                }
            case "kanban":
                guard let group = shown.first(where: { $0.type == "singleSelect" }) ?? shown.first(where: { $0.type == "singleCollaborator" }) else {
                    findings.add(.simplified, "the kanban “\(name)” became a table: Airtable's API does not say which field its columns are, "
                        + "and the table has no field of single choices")
                    break
                }
                written.type = "kanban"
                written.groupBy = ("note." + group.propertyName, "ASC")
                if group.type == "singleSelect" {
                    // Airtable's order of the options, the records without one first.
                    written.groupOrder = [""] + (group.options["choices"]?.elements ?? []).compactMap { $0["name"]?.string }
                }
                findings.add(.simplified, "Airtable's API does not say which field a kanban's columns are: “\(name)” has those of “\(group.name)”, "
                    + "the first field of single choices")
            case "calendar", "timeline":
                findings.add(.simplified, "the \(view.type) “\(name)” became a table, as Bases have no such view")
            case "block":
                findings.add(.simplified, "the Gantt view “\(name)” became a table, as Bases have no such view")
            default:
                findings.add(.simplified, "the view “\(name)” is of a type the importer does not know (\(view.type)) and became a table")
            }
            views.append(written)
        }
        if views.isEmpty { views.append(BaseFile.View(type: "table", name: table.name.isEmpty ? "Table" : table.name, order: allColumns)) }

        var displayNames = [(property: titleKey, displayName: table.primaryField.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "Name")]
        for field in shown where field.propertyName != field.name && !field.name.isEmpty {
            displayNames.append((property: "note." + field.propertyName, displayName: field.name))
        }
        return BaseFile(folder: folder, displayNames: displayNames, views: views,
                        formulas: showsTitles ? [("title", "file.asLink(if(note.title, note.title, file.basename))")] : [])
    }

    /// The column of a field's property. What stands before a dot says what a column is (`file.name`), so a name with a dot
    /// is written as a note's property in full.
    static func column(of field: AirtableField) -> String {
        field.propertyName.contains(".") ? "note." + field.propertyName : field.propertyName
    }
}
