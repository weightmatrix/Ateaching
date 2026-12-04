import Foundation

nonisolated enum TeachingScheduleNameMatching {
    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { !$0.isWhitespace && !"·・•-".contains($0) }
    }

    static func similar(_ left: String, _ right: String) -> Bool {
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        let a = Array(left), b = Array(right)
        guard max(a.count, b.count) >= 3 else { return false }
        if a.count == b.count {
            return zip(a, b).filter { $0 != $1 }.count == 1
        }
        let (shorter, longer) = a.count < b.count ? (a, b) : (b, a)
        guard longer.count == shorter.count + 1 else { return false }
        var index = 0
        for character in longer where index < shorter.count && character == shorter[index] {
            index += 1
        }
        return index == shorter.count
    }

    static func suggestions(local: [(UUID, String)], remote: [(UUID, String)]) -> [UUID: UUID] {
        let localNames = local.map { ($0.0, normalized($0.1)) }
        let remoteNames = remote.map { ($0.0, normalized($0.1)) }
        let localByName = Dictionary(grouping: localNames, by: { $0.1 })
        let remoteByName = Dictionary(grouping: remoteNames, by: { $0.1 })
        var result: [UUID: UUID] = [:]
        for (name, matches) in localByName where !name.isEmpty && matches.count == 1 {
            if let candidates = remoteByName[name], candidates.count == 1 {
                result[matches[0].0] = candidates[0].0
            }
        }

        let claimed = Set(result.values)
        let available = remoteNames.filter { !claimed.contains($0.0) }
        var uniqueCandidates: [UUID: UUID] = [:]
        var candidateCounts: [UUID: Int] = [:]
        for (localID, name) in localNames where result[localID] == nil {
            let candidates = available.filter { similar(name, $0.1) }
            for (candidateID, _) in candidates { candidateCounts[candidateID, default: 0] += 1 }
            if candidates.count == 1 { uniqueCandidates[localID] = candidates[0].0 }
        }
        for (localID, remoteID) in uniqueCandidates where candidateCounts[remoteID] == 1 {
            result[localID] = remoteID
        }
        return result
    }
}
