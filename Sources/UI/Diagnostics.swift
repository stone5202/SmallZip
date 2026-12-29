import AppKit

/// 回報問題時附上的資訊。不含檔名、路徑和密碼。
@MainActor
enum Diagnostics {
    static let issues = URL(string: "https://github.com/stone5202/SmallZip/issues/new/choose")!

    static func text(for job: Job) -> String {
        var lines = ["SmallZip \(Updates.version)", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", "Job: \(job.kind)", "Type: \(job.format)", "Size: \(job.totalSize)", "Progress: \(Int(job.fraction * 100))%"]
        if case .problem(_, let details, _) = job.state {
            lines.append("Problems: \(details.count)")
            // 只留引擎的固定訊息；冒號後面可能是檔名。
            let known = ["CRC Failed", "Data Error", "Unexpected end", "Headers Error", "Unsupported Method", "Permission denied", "No space left", "Missing volume", "Is not archive", "Cannot open"]
            lines += known.filter { message in details.contains { $0.contains(message) } }.map { "- " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    static func copy(_ job: Job) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(for: job), forType: .string)
    }
}
