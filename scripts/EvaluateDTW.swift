import Foundation

@main
struct EvaluateDTW {
    private struct Result {
        let name: String
        var predicted = 0
        var correct = 0

        mutating func record(_ prediction: KNNPrediction?, truth: GridPoint) {
            guard let prediction else { return }
            predicted += 1
            if prediction.point == truth { correct += 1 }
        }
    }

    static func main() {
        guard CommandLine.arguments.count == 2 else { fail("Usage: scripts/evaluate_dtw.sh [samples/]") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let loaded = FingerprintDataset.load(from: directory)
        let grouped = Dictionary(grouping: ScanWindow.sessions(from: loaded.scans), by: \.point)
        let pairs = grouped.keys.sorted { $0.index < $1.index }.compactMap { point -> (ScanWindow.Session, ScanWindow.Session)? in
            let sessions = grouped[point, default: []].sorted { $0.startedAt < $1.startedAt }
            guard sessions.count >= 2, let first = sessions.first, let last = sessions.last,
                  first.startedAt < last.startedAt,
                  first.scans.count >= WiFiKNN.sequenceLength, last.scans.count >= WiFiKNN.sequenceLength else {
                return nil
            }
            return (first, last)
        }
        guard pairs.count >= 2 else { fail("至少需要两个点位，各有两个包含三帧有效扫描的独立场次。") }
        let first = pairs.map { $0.0 }
        let last = pairs.map { $0.1 }
        let points = first.map { $0.point.name }.joined(separator: ", ")
        print("点位 \(points) · 窗口 \(WiFiKNN.sequenceLength) 帧 · 按独立场次留出")
        print("方法\t正确/全部\t分类准确率\t有结果/全部\t覆盖率")
        evaluate(training: first, heldOut: last, label: "早 → 晚")
        evaluate(training: last, heldOut: first, label: "晚 → 早")
    }

    private static func evaluate(training: [ScanWindow.Session], heldOut: [ScanWindow.Session], label: String) {
        let model = WiFiKNN(scans: training.flatMap(\.scans))
        let windows = heldOut.flatMap { $0.windows(length: WiFiKNN.sequenceLength) }
        var results = [
            Result(name: "单帧 1NN"), Result(name: "三帧平均"), Result(name: "固定对齐"),
            Result(name: "DTW + 1NN"), Result(name: "DTW + 1NN（含平均回退）")
        ]
        var paired = 0
        var dtwOnlyCorrect = 0
        var fixedOnlyCorrect = 0
        for window in windows {
            let scans = window.scans.map { $0.sample.accessPoints }
            let single = model.predict(scans: [scans[scans.count - 1]])
            let average = model.predict(scans: scans)
            let fixed = model.predict(scans: scans, alignment: .fixed)
            let dtw = model.predict(scans: scans, alignment: .dtw)
            for (index, prediction) in [single, average, fixed, dtw, dtw ?? average].enumerated() {
                results[index].record(prediction, truth: window.point)
            }
            if let fixed, let dtw {
                paired += 1
                if dtw.point == window.point && fixed.point != window.point { dtwOnlyCorrect += 1 }
                if fixed.point == window.point && dtw.point != window.point { fixedOnlyCorrect += 1 }
            }
        }
        let spans = windows.compactMap { window -> Double? in
            guard let start = window.scans.first?.sample.scanEndedAtMs,
                  let end = window.scans.last?.sample.scanEndedAtMs else { return nil }
            return (Double(end) - Double(start)) / 1000
        }.sorted()
        let middle = spans.count / 2
        let median = spans.count.isMultiple(of: 2) ? (spans[middle - 1] + spans[middle]) / 2 : spans[middle]
        let span = String(format: "%.1f", median)
        print("\n\(label) · 参考指纹 \(model.sampleCount) · 测试窗口 \(windows.count) · 窗口中位跨度 \(span) s")
        for result in results {
            print([result.name, "\(result.correct)/\(windows.count)", percent(result.correct, of: windows.count),
                   "\(result.predicted)/\(windows.count)", percent(result.predicted, of: windows.count)]
                .joined(separator: "\t"))
        }
        print("固定与 DTW 都输出的窗口 \(paired) · DTW 单独答对 \(dtwOnlyCorrect) · 固定对齐单独答对 \(fixedOnlyCorrect)")
    }

    private static func percent(_ count: Int, of total: Int) -> String {
        String(format: "%.1f%%", Double(count) * 100 / Double(total))
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}
