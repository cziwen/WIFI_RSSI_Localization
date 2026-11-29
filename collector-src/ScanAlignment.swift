import Foundation

struct ScanWindow {
    let scans: [FingerprintDataset.Scan]

    var point: GridPoint { scans[0].point }

    struct Session {
        let scans: [FingerprintDataset.Scan]
        let startedAt: Int64

        var point: GridPoint { scans[0].point }

        func windows(length: Int) -> [ScanWindow] {
            guard length > 0, scans.count >= length else { return [] }
            return (0...(scans.count - length)).map { start in
                ScanWindow(scans: Array(scans[start..<(start + length)]))
            }
        }
    }

    private struct SessionKey: Hashable {
        let point: GridPoint
        let id: String
    }

    private struct TimedScan {
        let scan: FingerprintDataset.Scan
        let endedAt: Int64
    }

    static func sessions(from scans: [FingerprintDataset.Scan]) -> [Session] {
        var groups: [SessionKey: [TimedScan]] = [:]
        for scan in scans {
            guard let id = scan.sessionID, let end = scan.sample.scanEndedAtMs,
                  !Fingerprint.signals(from: scan.sample.accessPoints).isEmpty else { continue }
            if let start = scan.sample.scanStartedAtMs,
               Double(end) - Double(start) <= WiFiScan.rapidResponseThreshold * 1000 { continue }
            let key = SessionKey(point: scan.point, id: id)
            groups[key, default: []].append(TimedScan(scan: scan, endedAt: end))
        }
        return groups.sorted {
            if $0.key.point.index != $1.key.point.index { return $0.key.point.index < $1.key.point.index }
            return $0.key.id < $1.key.id
        }.compactMap {
            let ordered = $0.value.sorted { $0.endedAt < $1.endedAt }
            guard let first = ordered.first else { return nil }
            return Session(scans: ordered.map(\.scan), startedAt: first.endedAt)
        }
    }
}

enum ScanAlignment {
    case fixed
    case dtw

    struct Score {
        let distance: Double
        let overlap: Int
    }

    private struct Path {
        let cost: Double
        let length: Int
        let minimumOverlap: Int
    }

    func score(_ query: [[String: Int]], against reference: [[String: Int]],
               minimumOverlap: Int) -> Score? {
        guard !query.isEmpty, query.count == reference.count, minimumOverlap > 0 else { return nil }
        let radius = self == .dtw ? 1 : 0
        let size = query.count
        var paths = Array(repeating: Array<Path?>(repeating: nil, count: size + 1), count: size + 1)
        paths[0][0] = Path(cost: 0, length: 0, minimumOverlap: .max)
        for i in 1...size {
            for j in max(1, i - radius)...min(size, i + radius) {
                let left = query[i - 1]
                let right = reference[j - 1]
                let overlap = left.keys.count { right[$0] != nil }
                guard overlap >= minimumOverlap else { continue }
                let predecessors = [paths[i - 1][j - 1], paths[i - 1][j], paths[i][j - 1]]
                guard let previous = predecessors.compactMap({ $0 }).min(by: {
                    if $0.cost != $1.cost { return $0.cost < $1.cost }
                    return $0.length < $1.length
                }) else { continue }
                paths[i][j] = Path(cost: previous.cost + Fingerprint.meanSquaredDistance(left, right),
                                   length: previous.length + 1,
                                   minimumOverlap: min(previous.minimumOverlap, overlap))
            }
        }
        guard let path = paths[size][size] else { return nil }
        return Score(distance: path.cost / Double(path.length), overlap: path.minimumOverlap)
    }
}
