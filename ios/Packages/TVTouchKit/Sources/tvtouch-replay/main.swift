import Foundation
import ReplayCore

// tvtouch-replay — replays recorded Sensor sessions through TouchPipeline (spec §9.1).
//   tvtouch-replay synth --out <dir> [--taps N]
//   tvtouch-replay run <dir> [--baseline metrics.json]
let args = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func fail(_ msg: String) -> Never { FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(2) }

switch args.first {
case "synth":
    guard let out = value("--out") else { fail("usage: tvtouch-replay synth --out <dir> [--taps N]") }
    do {
        try ReplaySession.synthesize(to: URL(fileURLWithPath: out), taps: Int(value("--taps") ?? "") ?? 8)
        print("{\"synthesized\":\"\(out)\"}")
    } catch { fail("synth failed: \(error)") }
case "run":
    guard args.count >= 2 else { fail("usage: tvtouch-replay run <dir> [--baseline metrics.json]") }
    do {
        let m = try ReplaySession.run(directory: URL(fileURLWithPath: args[1]))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try enc.encode(m), as: UTF8.self))
        if let b = value("--baseline") {
            let base = try JSONDecoder().decode(ReplayMetrics.self, from: Data(contentsOf: URL(fileURLWithPath: b)))
            if m.isWorse(than: base) { FileHandle.standardError.write(Data("worse than baseline by > 2%\n".utf8)); exit(1) }
        }
    } catch { fail("run failed: \(error)") }
default:
    fail("usage: tvtouch-replay synth --out <dir> | run <dir> [--baseline metrics.json]")
}
