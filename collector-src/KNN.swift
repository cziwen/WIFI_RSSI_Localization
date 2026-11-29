import Foundation

struct KNNPrediction {
    let point: GridPoint
    let closest: [Match]
    let band: Band
    let scanCount: Int
    var usedDTW = false
    /// False when the 5 GHz answer and the all-band answer name different points.
    var bandsAgree = true

    enum Band: String {
        case fiveGHz = "5 GHz", all = "全部频段"
    }

    struct Match {
        let point: GridPoint
        let distance: Double
        let overlap: Int
    }

    /// r = RMS distance to the best label / RMS distance to the second-best label. Smaller is surer.
    /// A single matching label gives no runner-up, so it counts as unsure (1).
    var ratio: Double {
        guard closest.count >= 2, closest[1].distance > 0 else { return 1 }
        return (closest[0].distance / closest[1].distance).squareRoot()
    }

    /// With `requireAgreement`, a 5 GHz / all-band disagreement also counts as unsure.
    func isConfident(requireAgreement: Bool) -> Bool {
        ratio < WiFiKNN.confidenceThreshold && (!requireAgreement || bandsAgree)
    }
}

struct LocalizationFix {
    private static let maxAge: TimeInterval = 25
    let prediction: KNNPrediction
    let time: Date

    func isCurrent(at date: Date) -> Bool {
        date.timeIntervalSince(time) <= Self.maxAge
    }
}

struct WiFiKNN {
    static let neighborCount = 1
    static let featureFilter = FingerprintFilter.anyPoint
    /// τ: stop scanning once r < τ. Smaller τ = more rescans, higher accuracy, longer wait.
    static let confidenceThreshold = 0.9
    static let maxScans = 3
    static let sequenceLength = 3

    private struct ReferenceWindow {
        let point: GridPoint
        let all: [[String: Int]]
        let fiveGHz: [[String: Int]]
    }

    let references: Set<String>
    let sampleCount: Int
    let ignoredCount: Int
    let duplicateCount: Int

    private let fingerprints: [Fingerprint]
    private let knownBSSIDs: Set<String>
    private let fiveGHzFingerprints: [Fingerprint]
    private let fiveGHzBSSIDs: Set<String>
    private let referenceWindows: [ReferenceWindow]

    var featureCount: Int { knownBSSIDs.count }
    var fiveGHzCount: Int { fiveGHzBSSIDs.count }

    var canLocate: Bool { references.count >= 2 }

    init(directory: URL) {
        let loaded = FingerprintDataset.load(from: directory)
        self.init(scans: loaded.scans, unreadableCount: loaded.ignored)
    }

    init(scans: [FingerprintDataset.Scan], unreadableCount: Int = 0) {
        let data = FingerprintDataset(scans: scans, unreadableCount: unreadableCount)
        let selection = FingerprintSelection(dataset: data, filter: Self.featureFilter)
        fingerprints = selection.fingerprints
        sampleCount = fingerprints.count
        ignoredCount = data.ignoredCount + selection.emptyFingerprints
        duplicateCount = data.duplicateCount + selection.mergedFingerprints
        references = Set(fingerprints.map { $0.point.name })
        knownBSSIDs = selection.retainedBSSIDs
        // ponytail: channels 1/5/9 are shared by 2.4 and 6 GHz; CoreWLAN's channelBand would separate them.
        let fiveGHz = knownBSSIDs.filter { (data.channels[$0] ?? 0) > 14 }
        fiveGHzBSSIDs = fiveGHz
        fiveGHzFingerprints = fingerprints.compactMap { fingerprint in
            let signals = fingerprint.signals.filter { fiveGHz.contains($0.key) }
            return signals.isEmpty ? nil : Fingerprint(point: fingerprint.point, signals: signals)
        }
        let known = selection.retainedBSSIDs
        referenceWindows = ScanWindow.sessions(from: scans).flatMap { session in
            session.windows(length: Self.sequenceLength).map { window in
                let all = window.scans.map { Self.signals(from: $0.sample.accessPoints, using: known) }
                return ReferenceWindow(point: window.point, all: all,
                                       fiveGHz: all.map { $0.filter { fiveGHz.contains($0.key) } })
            }
        }
    }

    /// Averages each AP over the scans that heard it (combining repeated measurements).
    static func combine(_ scans: [[AccessPoint]]) -> [String: Double] {
        var readings: [String: [Int]] = [:]
        for scan in scans {
            for (bssid, rssi) in Fingerprint.signals(from: scan) where Fingerprint.isValidRSSI(rssi) {
                readings[bssid, default: []].append(rssi)
            }
        }
        return readings.mapValues { Double($0.reduce(0, +)) / Double($0.count) }
    }

    /// Matches on 5 GHz first; falls back to all bands when 5 GHz cannot rank at least two labels.
    func predict(scans: [[AccessPoint]]) -> KNNPrediction? {
        let observed = Self.combine(scans)
        return preferFiveGHz(
            all: match(observed, in: fingerprints, bssids: knownBSSIDs, band: .all, scanCount: scans.count),
            fiveGHz: match(observed, in: fiveGHzFingerprints, bssids: fiveGHzBSSIDs,
                           band: .fiveGHz, scanCount: scans.count))
    }

    func predict(scans: [[AccessPoint]], alignment: ScanAlignment) -> KNNPrediction? {
        guard canLocate, scans.count == Self.sequenceLength else { return nil }
        return preferFiveGHz(
            all: matchSequence(scans, alignment: alignment, band: .all, bssids: knownBSSIDs),
            fiveGHz: matchSequence(scans, alignment: alignment, band: .fiveGHz, bssids: fiveGHzBSSIDs))
    }

    private func preferFiveGHz(all: KNNPrediction?, fiveGHz: KNNPrediction?) -> KNNPrediction? {
        if var fiveGHz, fiveGHz.closest.count >= 2 {
            fiveGHz.bandsAgree = all.map { $0.closest.count >= 2 && $0.point == fiveGHz.point } ?? false
            return fiveGHz
        }
        return all
    }

    private static func signals(from scan: [AccessPoint], using bssids: Set<String>) -> [String: Int] {
        Fingerprint.signals(from: scan).filter { bssids.contains($0.key) && Fingerprint.isValidRSSI($0.value) }
    }

    private func matchSequence(_ scans: [[AccessPoint]], alignment: ScanAlignment,
                               band: KNNPrediction.Band, bssids: Set<String>) -> KNNPrediction? {
        let requiredMatches = min(3, bssids.count)
        guard requiredMatches > 0 else { return nil }
        let query = scans.map { Self.signals(from: $0, using: bssids) }
        guard query.allSatisfy({ $0.count >= requiredMatches }) else { return nil }
        var ranking = Ranking()
        for window in referenceWindows {
            let reference = band == .fiveGHz ? window.fiveGHz : window.all
            guard let score = alignment.score(query, against: reference, minimumOverlap: requiredMatches) else {
                continue
            }
            ranking.add(.init(point: window.point, distance: score.distance, overlap: score.overlap))
        }
        return ranking.prediction(band: band, scanCount: scans.count, usedDTW: alignment == .dtw)
    }

    /// A request is finished when the prediction is confident, or no more scans are allowed.
    static func isFinished(_ prediction: KNNPrediction?, scanCount: Int, requireAgreement: Bool) -> Bool {
        prediction?.isConfident(requireAgreement: requireAgreement) == true || scanCount >= maxScans
    }

    private func match(_ signals: [String: Double], in fingerprints: [Fingerprint], bssids: Set<String>,
                       band: KNNPrediction.Band, scanCount: Int) -> KNNPrediction? {
        let observed = signals.filter { bssids.contains($0.key) }
        let requiredMatches = min(3, bssids.count)
        guard canLocate, requiredMatches > 0, observed.count >= requiredMatches else { return nil }

        var ranking = Ranking()
        for fingerprint in fingerprints {
            let overlap = observed.keys.count { fingerprint.signals[$0] != nil }
            guard overlap >= requiredMatches else { continue }
            let distance = Fingerprint.meanSquaredDistance(observed, fingerprint.signals)
            ranking.add(.init(point: fingerprint.point, distance: distance, overlap: overlap))
        }
        return ranking.prediction(band: band, scanCount: scanCount)
    }

    private struct Ranking {
        private var bestByPoint: [GridPoint: KNNPrediction.Match] = [:]
        private var winningMatch: KNNPrediction.Match?

        mutating func add(_ match: KNNPrediction.Match) {
            guard match.distance < (bestByPoint[match.point]?.distance ?? .infinity) else { return }
            bestByPoint[match.point] = match
            if match.distance < (winningMatch?.distance ?? .infinity) { winningMatch = match }
        }

        func prediction(band: KNNPrediction.Band, scanCount: Int, usedDTW: Bool = false) -> KNNPrediction? {
            guard let winningMatch else { return nil }
            let closest = bestByPoint.values.sorted {
                if $0.point == $1.point { return false }
                if $0.point == winningMatch.point { return true }
                if $1.point == winningMatch.point { return false }
                if $0.distance != $1.distance { return $0.distance < $1.distance }
                return $0.point.index < $1.point.index
            }
            return KNNPrediction(point: winningMatch.point, closest: Array(closest.prefix(2)),
                                 band: band, scanCount: scanCount, usedDTW: usedDTW)
        }
    }
}
