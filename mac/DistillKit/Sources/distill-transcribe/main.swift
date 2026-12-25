import DistillCore
import DistillSpeech
import Foundation

// Usage: distill-transcribe [--models DIR] [--repeat N] file.wav [more.wav ...]
// Prints one JSON object. Loads the model once, then recognises every file N times.

struct SegmentOut: Encodable {
    var lang: String
    var event: String
    var seconds: Double
}

struct FileOut: Encodable {
    var text: String
    var audioSeconds: Double
    var segments: [SegmentOut]
    var keptSegments: Int
    var rescuedSegments: Int
    var recognizeSeconds: [Double]
    var stableAcrossRuns: Bool
    var error: String?
}

struct Output: Encodable {
    var loadSeconds: Double
    var results: [FileOut]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

func run() async {
    var modelsDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Distill/models")
    var repeats = 1
    var files: [String] = []
    var args = CommandLine.arguments.dropFirst()
    while let a = args.popFirst() {
        switch a {
        case "--models": modelsDir = URL(fileURLWithPath: args.popFirst() ?? { fail("--models 缺少路径") }())
        case "--repeat": repeats = Int(args.popFirst() ?? "") ?? { fail("--repeat 需要整数") }()
        default: files.append(a)
        }
    }
    if files.isEmpty { fail("用法: distill-transcribe [--models DIR] [--repeat N] file.wav ...") }

    let config = SpeechConfig(
        modelDir: modelsDir.appendingPathComponent("sensevoice"),
        vadModel: modelsDir.appendingPathComponent("silero_vad.onnx"))
    let transcriber = SenseVoiceTranscriber(config: config)


    let t0 = now()
    do { try await transcriber.load() } catch { fail("加载模型失败：\(error)") }
    let load = now() - t0

    var results: [FileOut] = []
    for path in files {
        do {
            let (samples, rate) = try parseWAV(try Data(contentsOf: URL(fileURLWithPath: path)))
            var times: [Double] = []
            var texts: [String] = []
            var last: TranscriptionResult?
            for _ in 0..<max(1, repeats) {
                let s = now()
                last = try await transcriber.transcribe(samples, sampleRate: rate)
                times.append(now() - s)
                texts.append(last?.text ?? "")
            }
            let r = last!
            results.append(
                FileOut(
                    text: r.text, audioSeconds: Double(samples.count) / Double(rate),
                    segments: r.segments.map { SegmentOut(lang: $0.lang, event: $0.event, seconds: $0.seconds) },
                    keptSegments: r.keptCount, rescuedSegments: r.counts.rescued, recognizeSeconds: times,
                    stableAcrossRuns: Set(texts).count == 1, error: nil))
        } catch {
            results.append(
                FileOut(
                    text: "", audioSeconds: 0, segments: [], keptSegments: 0, rescuedSegments: 0, recognizeSeconds: [],
                    stableAcrossRuns: true, error: "\(error)"))
        }
    }
    let enc = JSONEncoder()
    enc.outputFormatting = [.withoutEscapingSlashes]
    let data = try! enc.encode(Output(loadSeconds: load, results: results))
    print(String(decoding: data, as: UTF8.self))
}

await run()
