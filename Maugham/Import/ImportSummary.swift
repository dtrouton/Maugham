import SwiftUI
import MaughamCore

/// What became of an import, as finished words.
struct ImportSummary: Equatable {
    struct Entry: Equatable, Identifiable {
        let id: Int
        let title: String
        var notes: [String] = []
    }
    struct Part: Equatable, Identifiable {
        let id: String
        let symbol: String
        let entries: [Entry]
    }

    var headline = ""
    /// Why a second try wrote nothing.
    var refusal: String?
    var parts: [Part] = []
    var originals: String?
    /// The button that goes on with what is missing; nil where nothing is.
    var again: String?

    init(_ report: ImportLanding.Report, _ plan: ImportPlan, _ shown: ImportShown) {
        let rows = zip(plan.rows, report.rows)
        let made = rows.filter { $0.1.isMade }.map(\.0)
        let failed = report.rows.compactMap { row in if case .failed(let why) = row.outcome { (row.title, [why]) } else { nil } }
        let waiting = report.rows.filter { $0.outcome == .notMade }.map { ($0.title, [String]()) }

        headline = ImportWords.made(made, in: plan, isNew: report.newProject != nil)
        if !failed.isEmpty { headline += " \(ImportWords.counted(failed.count, "text", "texts")) could not be imported." }
        if !waiting.isEmpty { headline += " \(ImportWords.counted(waiting.count, "text is", "texts are")) still to come, because the import was stopped." }
        refusal = report.refusal

        func add(_ name: String, _ symbol: String, _ entries: [(String, [String])]) {
            guard !entries.isEmpty else { return }
            parts.append(Part(id: "\(name) (\(entries.count))", symbol: symbol,
                              entries: entries.enumerated().map { Entry(id: $0.offset, title: $0.element.0, notes: $0.element.1) }))
        }
        /// Titles are as they were made, which may have a number added.
        let told = rows.filter { $0.1.isMade }.map { row, said in
            (said.title, (shown.rows[row.id]?.alarms ?? []) + said.problems)
        }
        /// What a file cut into parts lost that is in none of them, by its name.
        let cut: [(String, [String])] = Set(made.map(\.file)).sorted().compactMap { file in
            let lost = plan.sharedLosses(of: file).all.filter { $0.weight == .words }.map { $0.sentence() }
            return lost.isEmpty ? nil : (plan.files[file].source.name, lost)
        }
        add("Could not be imported", "exclamationmark.triangle", failed)
        add("Not imported yet", "clock", waiting)
        add("Imported, with something to check", "eye", cut + told.filter { !$0.1.isEmpty })
        add("Could not be read", "doc.questionmark", plan.unread.map { ($0.name, [$0.reason]) })
        add("Left out", "minus.circle", plan.rows.filter { $0.destination == .leaveOut }.map { row in
            (row.title, [shown.rows[row.id]?.relation].compactMap { $0 })
        })
        add("Imported", "checkmark.circle", told.filter(\.1.isEmpty))

        let unkept = report.originals.values.flatMap(\.problems).sorted()
        if !unkept.isEmpty {
            originals = unkept.joined(separator: " ")
        } else if report.originals.values.contains(where: { !$0.filed.isEmpty }) {
            // Only a piece is linked to its file (`ImportLanding.keepOriginal`).
            let pieces = made.filter { $0.destination == .manuscript }.count
            originals = "The original files are in Research, under “Imported files”."
                + (pieces == 0 ? "" : pieces == made.count ? " Each is linked to what was made from it." : " Each piece is linked to its own.")
        }
        if report.leavesSomething {
            // One still in the project is not made again, so it is not tried.
            let isTried = report.rows.contains { if case .failed = $0.outcome { !$0.isStillThere } else { false } }
            again = waiting.isEmpty || isTried ? "Try Again" : "Import the Rest"
        }
    }
}

struct ImportSummaryView: View {
    let summary: ImportSummary
    let again: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(summary.headline)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let refusal = summary.refusal { ImportNotice(text: refusal, isAlarm: true) }
                if let originals = summary.originals {
                    Text(originals).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(summary.parts) { part in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: part.symbol).frame(width: 20)
                                Text(part.id)
                            }
                                .font(.headline)
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(part.entries) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                    ForEach(Array(entry.notes.enumerated()), id: \.offset) { _, note in
                                        Text(note).font(.callout).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.leading, 26)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                if let title = summary.again { Button(title, action: again) }
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }
}

/// While pieces are added.
struct ImportProgressView: View {
    let progress: ImportLanding.Progress?
    let doing: String
    let isStopping: Bool
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Importing").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ProgressView(value: Double(progress?.done ?? 0), total: Double(max(progress?.total ?? 1, 1))) {
                Text(doing).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } currentValueLabel: {
                if let progress { Text("\(progress.done) of \(progress.total) done").monospacedDigit() }
            }
            HStack {
                Text(isStopping ? "Stopping when this one is done." : "What is done stays if you stop.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Stop", action: stop).keyboardShortcut(.cancelAction).disabled(isStopping)
            }
        }
        .padding(24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One line the writer should see. Its mark, not only its colour, says how much.
struct ImportNotice: View {
    let text: String
    var isAlarm = false
    var symbol: String?

    var body: some View {
        // Not a Label, whose mark a list draws in its own colour.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol ?? (isAlarm ? "exclamationmark.triangle.fill" : "info.circle"))
                .foregroundStyle(isAlarm ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(minWidth: 16)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
