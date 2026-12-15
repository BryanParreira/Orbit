import SwiftUI

/// What changed in each version, newest first. Opens from Help, Settings → About, and once
/// after an update.
struct ReleaseNotesView: View {
    @State var highlighting: String?
    @Environment(\.dismiss) private var dismiss
    @State private var entries = ReleaseNotes.all()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(highlighting.map { "What’s New in Orbit \($0)" } ?? "Release Notes").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView("No Release Notes", systemImage: "doc.text", description: Text("This build doesn't include them."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(highlighting.map { version in entries.filter { $0.version == version } } ?? entries) { entry in
                            DocumentText(markdown: entry.markdown)
                        }
                        if highlighting != nil {
                            Button("Show All Release Notes") { highlighting = nil }
                                .buttonStyle(.link)
                        }
                    }
                    .padding(24)
                }
            }
        }
        .frame(width: 640, height: 600)
    }
}
