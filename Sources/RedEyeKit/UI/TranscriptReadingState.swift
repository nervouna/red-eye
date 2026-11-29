import Foundation
import Observation

@Observable
@MainActor
final class TranscriptReadingState: Equatable {
    enum Target: Hashable {
        case row(TimelineRowIdentity)
        case tool(String)
        case historyNotice
        case shell
        case bottom
    }

    @ObservationIgnored var anchor: Target?
    var expandedThoughts: Set<String> = []
    var expandedSummaries: Set<TimelineRowIdentity> = []
    private var toolsExpandedByDefault = false
    private var toolOverrides: [String: Bool] = [:]

    nonisolated static func == (lhs: TranscriptReadingState, rhs: TranscriptReadingState) -> Bool {
        lhs === rhs
    }

    func isToolExpanded(_ id: String) -> Bool {
        toolOverrides[id] ?? toolsExpandedByDefault
    }

    func toggleTool(_ id: String) {
        let expanded = !isToolExpanded(id)
        toolOverrides[id] = expanded == toolsExpandedByDefault ? nil : expanded
    }

    func setToolsExpanded(_ expanded: Bool) {
        toolsExpandedByDefault = expanded
        toolOverrides.removeAll()
    }

    func toggleThought(_ id: String) {
        if expandedThoughts.remove(id) == nil { expandedThoughts.insert(id) }
    }

    func toggleSummary(_ id: TimelineRowIdentity) {
        if expandedSummaries.remove(id) == nil { expandedSummaries.insert(id) }
    }
}
