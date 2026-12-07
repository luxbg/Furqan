#if os(iOS)
import CoreML
import CWhisper
import UIKit
import os

/// Prototype measurement, not a feature: one encoder step (15 new frames) every 300 ms, as live audio would ask for it.
/// `-coremlBench ggml|int8|fp16|clean [-benchSeconds 60]`. The Core ML chunks (scripts/coreml/convert_encoder.py) are copied
/// by hand to Documents/coreml/<mode>/enc*.mlmodelc. One line per 30 s goes to Documents/coreml-bench.txt.
nonisolated enum CoreMLBench {
    static func startIfAsked() {
        guard let mode = UserDefaults.standard.string(forKey: "coremlBench") else { return }
        let seconds = UserDefaults.standard.integer(forKey: "benchSeconds")
        if mode == "clean" {  // removes the hand-copied models and the results
            try? FileManager.default.removeItem(at: .documentsDirectory.appending(path: "coreml"))
            try? FileManager.default.removeItem(at: .documentsDirectory.appending(path: "coreml-bench.txt"))
            return
        }
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true }
        // later than launch: iOS refuses GPU work until the app is in front, and ggml stays broken after one refusal
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5) { run(mode, seconds: seconds > 0 ? seconds : 60) }
    }

    private static func note(_ line: String) {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "Quran", category: "power").notice("\(line, privacy: .public)")
        let url = URL.documentsDirectory.appending(path: "coreml-bench.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    private static func run(_ mode: String, seconds: Int) {
        let began = now()
        guard let step = mode == "ggml" ? ggml() : coreML(URL.documentsDirectory.appending(path: "coreml/\(mode)")) else {
            return note("bench \(mode): could not load")
        }
        step()
        note("bench \(mode): ready in \(Int(now() - began)) ms")
        var ms: [Double] = []
        let start = now()
        for i in 1...(seconds * 1000 / 300) {
            let t = now()
            step()
            ms.append(now() - t)
            let wait = start + Double(i) * 300 - now()
            if wait > 0 { Thread.sleep(forTimeInterval: wait / 1000) }
            if i % 100 == 0 {
                let s = ms.sorted()
                note(String(format: "bench %@ t=%ds step ms median %.1f p90 %.1f thermal %d", mode, i * 3 / 10, s[s.count / 2], s[s.count * 9 / 10],
                            ProcessInfo.processInfo.thermalState.rawValue))
                ms = []
            }
        }
        note("bench \(mode): done")
    }

    /// Today's path at a typical window age (750 frames = 15 s).
    private static func ggml() -> (() -> Void)? {
        guard let model = CausalWhisperModel() else { return nil }
        let mel = [Float](repeating: 0, count: model.nMels * 1500)
        mel.withUnsafeBufferPointer { _ = whisper_set_mel_with_state(model.context, model.state, $0.baseAddress, 1500, Int32(model.nMels)) }
        guard whisper_encode_stream_with_state(model.context, model.state, 0, 750, 15, 1, 4) == 0 else { return nil }
        // Metal runs behind the call: a one-token decode waits for the encoder, and its own cost (timed alone) is reported too.
        let decode = {
            var token = model.prefix[0]
            let rc = whisper_decode_logits_packed_with_state(model.context, model.state, &token, 1, 0, 4, 0)
            if rc != 0 || whisper_get_logits_from_state(model.state) == nil { note("bench ggml: decode failed \(rc)") }
        }
        decode()
        var alone: [Double] = []
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.28)
            let t = now()
            decode()
            alone.append(now() - t)
        }
        note(String(format: "bench ggml: one-token decode alone median %.1f ms (included in the step below)", alone.sorted()[10]))
        return {
            let rc = whisper_encode_stream_with_state(model.context, model.state, 735, 750, 15, 1, 4)
            if rc != 0 { note("bench ggml: encode failed \(rc)") }
            decode()
        }
    }

    /// Where Core ML plans to run the chunk's ops.
    @available(iOS 17.4, *)
    private static func logDevices(_ url: URL, _ configuration: MLModelConfiguration, chunk: Int) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            guard let plan = try? await MLComputePlan.load(contentsOf: url, configuration: configuration),
                  case .program(let program) = plan.modelStructure, let main = program.functions["main"] else { return }
            var count: [String: Int] = [:]
            for op in main.block.operations where op.operatorName != "const" {
                switch plan.deviceUsage(for: op)?.preferred {
                case .neuralEngine: count["ANE", default: 0] += 1
                case .gpu: count["GPU", default: 0] += 1
                case .cpu: count["CPU", default: 0] += 1
                default: break
                }
            }
            note("bench chunk \(chunk) ops \(count)")
        }
        done.wait()
    }

    private static func coreML(_ folder: URL) -> (() -> Void)? {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        var chunks: [(model: MLModel, inputs: [String: MLFeatureValue])] = []
        while case let url = folder.appending(path: "enc\(chunks.count).mlmodelc"), FileManager.default.fileExists(atPath: url.path) {
            let t = now()
            guard let model = try? MLModel(contentsOf: url, configuration: configuration) else { return nil }
            note("bench chunk \(chunks.count) load \(Int(now() - t)) ms")
            if #available(iOS 17.4, *) { logDevices(url, configuration, chunk: chunks.count) }
            var inputs: [String: MLFeatureValue] = [:]
            for (name, description) in model.modelDescription.inputDescriptionsByName {
                guard let shape = description.multiArrayConstraint?.shape, let a = try? MLMultiArray(shape: shape, dataType: .float16) else { return nil }
                memset(a.dataPointer, 0, a.strides[0].intValue * MemoryLayout<UInt16>.size)
                inputs[name] = MLFeatureValue(multiArray: a)
            }
            chunks.append((model, inputs))
        }
        guard !chunks.isEmpty else { return nil }
        return {
            var x: MLFeatureValue?
            for chunk in chunks {
                var inputs = chunk.inputs
                if let x { inputs["x"] = x }
                x = (try? MLDictionaryFeatureProvider(dictionary: inputs)).flatMap { try? chunk.model.prediction(from: $0) }?.featureValue(for: "x_out")
            }
        }
    }
}
#endif
