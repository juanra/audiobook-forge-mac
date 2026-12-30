import Foundation

/// What happened to some books, to keep or to send with a bug report. In English, like a log.
@MainActor
public enum Report {
    public static func text(for items: [BookItem], version: String, now: Date = .now) -> String {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let head = "Audiobook Forge \(version), macOS \(system)\n\(now.formatted(.iso8601))"
        return ([head] + items.map(describe)).joined(separator: "\n\n") + "\n"
    }

    private static func describe(_ item: BookItem) -> String {
        var lines = [item.title]
        func add(_ name: String, _ value: String?) {
            if let value, !value.isEmpty { lines.append("  \(name): \(value)") }
        }
        for part in item.parts { add("From", part.path(percentEncoded: false)) }
        if let plan = item.plan {
            let clock = Duration.safeSeconds(plan.duration.rounded())
                .formatted(.time(pattern: .hourMinuteSecond))
            add("Book", "\(plan.includedChapters.count) chapters, \(clock)")
        }
        add("Quality", item.quality.rawValue)
        if item.evensVolume { add("Volume", "even") }
        add("Ended", item.ended?.formatted(.iso8601))
        switch item.phase {
        case .done(let outcome):
            add("Result", "finished")
            add("Saved", outcome.output.path(percentEncoded: false))
            add(
                "File",
                "\(outcome.byteCount) bytes, \(outcome.chapters) chapters, "
                    + (outcome.keptOriginalAudio ? "original audio" : "encoded as AAC"))
            add("Quieter than the rest", outcome.quieter?.joined(separator: ", "))
            add("Left out, cannot be read", outcome.missing.joined(separator: ", "))
        case .failed(let failure): add("Result", "failed\n\(indented(failure))")
        case .converting: add("Result", "converting")
        case .waiting: add("Result", "waiting")
        case .analysing: add("Result", "being read")
        case .editing:
            add("Result", "not converted")
            for problem in item.problems {
                if case .analysis(let failure) = problem {
                    add("Problem", "cannot be read\n\(indented(failure))")
                } else {
                    add("Problem", "\(problem)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func indented(_ failure: Failure) -> String {
        "\(failure.kind)\n\(failure.detail)".split(separator: "\n").map { "    \($0)" }
            .joined(separator: "\n")
    }
}
