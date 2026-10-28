import SwiftUI

/// The privacy policy, terms and open source notices that ship inside the app, so they can be
/// read offline and always match the version in use.
enum LegalDocument: String, CaseIterable, Identifiable {
    case privacy, terms, notices

    var id: String { rawValue }

    /// Raise when the privacy policy or terms change in a way people should review again.
    static let currentVersion = 1

    var title: String {
        switch self {
        case .privacy: "Privacy Policy"
        case .terms: "Terms of Use"
        case .notices: "Open Source Notices"
        }
    }

    var text: String {
        func read(_ name: String, _ ext: String) -> String {
            Bundle.main.url(forResource: name, withExtension: ext).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        switch self {
        case .privacy: return read("PRIVACY", "md")
        case .terms: return read("TERMS", "md")
        case .notices:
            return read("NOTICE", "") + "\n\n---\n\n" + read("UTM-LICENSE", "txt")
        }
    }
}

/// Reads Markdown headings, lists and paragraphs; enough for the bundled documents.
private struct DocumentText: View {
    let markdown: String

    private enum Block: Identifiable {
        case heading(Int, String), bullet(String), paragraph(String), rule
        var id: String {
            switch self {
            case .heading(let l, let t): "h\(l)\(t)"
            case .bullet(let t): "b\(t)"
            case .paragraph(let t): "p\(t)"
            case .rule: "rule"
            }
        }
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush() }
            else if line == "---" { flush(); result.append(.rule) }
            else if line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                result.append(.heading(level, line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush(); result.append(.bullet(String(line.dropFirst(2))))
            } else if line.hasPrefix("|") {
                flush()
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.allSatisfy { $0 == "-" } }) {
                    result.append(.bullet(cells.joined(separator: " · ")))
                }
            } else { paragraph.append(line) }
        }
        flush()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(let level, let text):
                    Text(text).font(level == 1 ? .title2.bold() : .headline).padding(.top, level == 1 ? 0 : 8)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                        Text(inline(text))
                    }
                case .paragraph(let text):
                    Text(inline(text))
                case .rule:
                    Divider()
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// Settings and Help open this to read any of the documents.
struct LegalSheet: View {
    @State var selection: LegalDocument = .privacy
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Document", selection: $selection) {
                    ForEach(LegalDocument.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                DocumentText(markdown: selection.text).padding(24)
            }
        }
        .frame(width: 640, height: 600)
    }
}

/// Shown once, and again when the documents change: a plain summary and the full text one click away.
struct LegalAcknowledgement: View {
    let onAccept: () -> Void
    @State private var isReading = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Before you start").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Label("Orbit collects nothing. No accounts, analytics or tracking.", systemImage: "eye.slash")
                Label("Your machines stay on your Mac. Guests reach only what you share with them.", systemImage: "externaldrive")
                Label("Operating systems you install have their own licences, including Windows and macOS.", systemImage: "doc.text")
                Label("Orbit is provided as is, without warranty. Keep backups of what matters.", systemImage: "exclamationmark.shield")
            }
            .labelStyle(.titleAndIcon)
            .font(.callout)
            .frame(maxWidth: 420, alignment: .leading)
            Button("Read the Privacy Policy and Terms of Use…") { isReading = true }
                .buttonStyle(.link)
            HStack {
                Button("Quit Orbit") { NSApp.terminate(nil) }
                Button("Agree and Continue", action: onAccept)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(32)
        .frame(width: 500)
        .interactiveDismissDisabled()
        .sheet(isPresented: $isReading) { LegalSheet() }
    }
}
