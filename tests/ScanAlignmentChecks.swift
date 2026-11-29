import Foundation

@main
struct ScanAlignmentChecks {
    static func main() throws {
        let early = signals(-45)
        let late = signals(-80)
        let query = [early, early, late]
        let reference = [early, late, late]
        let fixed = ScanAlignment.fixed.score(query, against: reference, minimumOverlap: 3)
        let warped = ScanAlignment.dtw.score(query, against: reference, minimumOverlap: 3)
        precondition(fixed?.distance == 1225.0 / 3)
        precondition(warped?.distance == 0 && warped?.overlap == 3)
        let offset = [signals(-44), signals(-79), signals(-79)]
        precondition(ScanAlignment.dtw.score(query, against: offset, minimumOverlap: 3)?.distance == 1)
        let incompatible = ["x": -45, "y": -45, "z": -45]
        precondition(ScanAlignment.dtw.score(query, against: [early, incompatible, late],
                                             minimumOverlap: 3) == nil)
        let sustained = [early, early, early, late]
        let abrupt = [early, late, late, late]
        precondition((ScanAlignment.dtw.score(sustained, against: abrupt, minimumOverlap: 3)?.distance ?? 0) > 0)

        let p1 = try samples(point: 0, session: "A", readings: [-45, -80, -80])
        let p2 = try samples(point: 1, session: "B", readings: [-45, -52, -80])
        let independent = try samples(point: 0, session: "C", readings: [-60, -61])
        let missingSession = try samples(point: 2, session: nil, readings: [-45, -45, -80])
        let rapid = try samples(point: 0, session: "C", readings: [-62], duration: 400)
        let input = Array(p1.reversed()) + p2 + independent + missingSession + rapid
        let sessions = ScanWindow.sessions(from: input)
        precondition(sessions.map { $0.scans.count } == [3, 2, 3])
        precondition(sessions.flatMap { $0.windows(length: 3) }.count == 2)
        precondition(sessions[0].scans.map { $0.sample.scanEndedAtMs } == [1000, 2000, 3000])

        let model = WiFiKNN(scans: input)
        let observed = try samples(point: 0, session: "Q", readings: [-45, -45, -80]).map(\.sample.accessPoints)
        let fixedPrediction = model.predict(scans: observed, alignment: .fixed)
        let dtwPrediction = model.predict(scans: observed, alignment: .dtw)
        precondition(fixedPrediction?.point.name == "P2")
        precondition(dtwPrediction?.point.name == "P1" && dtwPrediction?.usedDTW == true)
        precondition(dtwPrediction?.band == .fiveGHz)
        precondition(dtwPrediction?.closest.map(\.point.name) == ["P1", "P2"])
        precondition(model.predict(scans: Array(observed.prefix(2)), alignment: .dtw) == nil)
        let legacy = WiFiKNN(scans: try samples(point: 0, session: nil, readings: [-45])
                             + samples(point: 1, session: nil, readings: [-80]))
        precondition(legacy.predict(scans: [observed[0]])?.point.name == "P1")
        precondition(legacy.predict(scans: observed, alignment: .dtw) == nil)
        print("Verified warping, path normalization, overlap, session isolation, and 1NN classification.")
    }

    private static func signals(_ rssi: Int) -> [String: Int] {
        ["a": rssi, "b": rssi, "c": rssi]
    }

    private static func samples(point: Int, session: String?, readings: [Int],
                                duration: Int = 900) throws -> [FingerprintDataset.Scan] {
        let label = GridPoint(index: point)
        return try readings.enumerated().map { index, rssi in
            let end = (index + 1) * 1000
            var json: [String: Any] = [
                "point_id": label.name, "scan_ended_at_ms": end, "scan_started_at_ms": end - duration,
                "access_points": ["a", "b", "c"].map { ["bssid": $0, "rssi": rssi, "channel": 36] }
            ]
            json["session_id"] = session
            let data = try JSONSerialization.data(withJSONObject: json)
            let scan = try JSONDecoder().decode(SampleStore.StoredScan.self, from: data)
            return FingerprintDataset.Scan(point: label, sample: scan)
        }
    }
}
