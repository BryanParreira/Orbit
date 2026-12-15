import SwiftUI

/// A packet capture, one line per packet, with a filter and the bytes of the selected packet.
struct CaptureViewerView: View {
    let file: PacketCapture.CaptureFile
    @Environment(\.dismiss) private var dismiss
    @State private var capture: PcapReader.Capture?
    @State private var loadError: String?
    @State private var filter = ""
    @State private var selection: CapturedPacket.ID?

    private var packets: [CapturedPacket] {
        guard let capture else { return [] }
        let text = filter.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return capture.packets }
        return capture.packets.filter {
            $0.source.localizedCaseInsensitiveContains(text) || $0.destination.localizedCaseInsensitiveContains(text)
                || $0.proto.localizedCaseInsensitiveContains(text) || $0.info.localizedCaseInsensitiveContains(text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.url.lastPathComponent).font(.headline).lineLimit(1)
                Spacer()
                TextField("Filter by address, protocol or text", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                Button("Reload", systemImage: "arrow.clockwise") { load() }
                    .labelStyle(.iconOnly)
                Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                    .labelStyle(.iconOnly)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if let loadError {
                ContentUnavailableView("Can't Read This Capture", systemImage: "waveform.slash", description: Text(loadError))
            } else if capture == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if packets.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "No Packets Yet" : "No Matches", systemImage: "waveform",
                                       description: Text(filter.isEmpty ? "Nothing was recorded. Reload after the machines have talked." : "Nothing matches “\(filter)”."))
            } else {
                Table(packets, selection: $selection) {
                    TableColumn("No.") { Text("\($0.id)").monospacedDigit() }.width(52)
                    TableColumn("Time") { packet in
                        Text(offset(of: packet), format: .number.precision(.fractionLength(4))).monospacedDigit()
                    }.width(80)
                    TableColumn("Source") { Text($0.source).textSelection(.enabled) }.width(min: 90, ideal: 130)
                    TableColumn("Destination") { Text($0.destination).textSelection(.enabled) }.width(min: 90, ideal: 130)
                    TableColumn("Protocol") { Text($0.proto) }.width(80)
                    TableColumn("Length") { Text("\($0.length)").monospacedDigit() }.width(56)
                    TableColumn("Info") { Text($0.info).lineLimit(1) }
                }
                if let packet = packets.first(where: { $0.id == selection }) {
                    Divider()
                    ScrollView {
                        Text(Self.hexDump(packet.bytes))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 150)
                }
                if let skipped = capture?.truncatedCount, skipped > 0 {
                    Text("Showing the first \(PcapReader.maxPackets) packets; \(skipped) more are in the file.")
                        .font(.caption).foregroundStyle(.secondary).padding(6)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 520)
        .task { load() }
    }

    private func offset(of packet: CapturedPacket) -> Double {
        packet.timestamp - (capture?.packets.first?.timestamp ?? packet.timestamp)
    }

    private func load() {
        do {
            capture = try PcapReader.read(contentsOf: file.url)
            loadError = nil
        } catch {
            capture = nil
            loadError = error.localizedDescription
        }
    }

    nonisolated static func hexDump(_ data: Data, limit: Int = 512) -> String {
        let bytes = Array(data.prefix(limit))
        var lines: [String] = []
        for start in stride(from: 0, to: bytes.count, by: 16) {
            let row = bytes[start..<min(start + 16, bytes.count)]
            let hex = row.map { String(format: "%02x", $0) }.joined(separator: " ")
            let text = String(row.map { $0 >= 0x20 && $0 < 0x7F ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%04x  ", start) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + text)
        }
        if data.count > limit { lines.append("… \(data.count - limit) more bytes") }
        return lines.joined(separator: "\n")
    }
}
