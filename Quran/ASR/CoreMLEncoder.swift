import CoreML
import CoreVideo
import CWhisper
import Foundation
import os

/// The streaming encoder on Core ML (Neural Engine), int8 weights: the iPhone's default (about 2x slower per block than
/// ggml on the GPU, but the phone stays cool and barely uses battery). Built by scripts/build_coreml_encoder.sh and
/// copied into iOS device builds as `coreml/`; `-coreMLEncoder NO` turns it off. The Mac uses it only in tests
/// (QURAN_COREML=<folder>). The decoder stays ggml, and so does a stream's first call (30 frames); every later
/// 15-frame block runs here. When it cannot load or a prediction fails, ggml encodes.
///
/// One instance per whisper state: it holds that stream's self-attention K/V (~245 MB).
nonisolated final class CoreMLEncoder {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Quran", category: "power")
    private static let block = 15
    private static let masked: Float = -1e4

    private static let folder: URL? = {
        if let path = ProcessInfo.processInfo.environment["QURAN_COREML"] { return URL(fileURLWithPath: path) }
        #if os(iOS)
        // shortcut: 8 GB phones only (models + two caches cost over 1 GB, and older Neural Engines are slower still),
        // lower the bar once measured on a smaller one
        guard UserDefaults.standard.object(forKey: "coreMLEncoder") == nil || UserDefaults.standard.bool(forKey: "coreMLEncoder"),
              ProcessInfo.processInfo.physicalMemory >= 7 << 30 else { return nil }
        return Bundle.main.url(forResource: "coreml", withExtension: nil)
        #else
        return nil
        #endif
    }()

    private typealias Models = (chunks: [MLModel], positions: [UInt16])
    private static let loadLock = NSLock()
    private static var loaded: Models?   // guarded by `loadLock`

    /// The chunk models and positional table, loaded if needed; the Neural Engine compiles them on first use (~11 s).
    private static func models() -> Models? {
        loadLock.lock()
        defer { loadLock.unlock() }
        if let loaded { return loaded }
        guard let folder else { return nil }
        let began = DispatchTime.now().uptimeNanoseconds
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        var chunks: [MLModel] = []
        do {
            while case let url = folder.appendingPathComponent("enc\(chunks.count).mlmodelc"), FileManager.default.fileExists(atPath: url.path) {
                chunks.append(try MLModel(contentsOf: url, configuration: configuration))
            }
            let positions = try Data(contentsOf: folder.appendingPathComponent("pos.f16")).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            guard !chunks.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            let line = "Core ML encoder: \(chunks.count) chunks loaded in \((DispatchTime.now().uptimeNanoseconds - began) / 1_000_000) ms"
            log.notice("\(line, privacy: .public)")
            PowerLog.keep(line)
            loaded = (chunks, positions)
        } catch {
            let line = "Core ML encoder not loaded, ggml encodes: \(error.localizedDescription)"
            log.error("\(line, privacy: .public)")
            PowerLog.keep(line)
        }
        return loaded
    }

    /// Lets go of the models; an encoder still alive keeps its own references.
    static func unload() {
        loadLock.lock()
        defer { loadLock.unlock() }
        loaded = nil
    }

    /// At app launch: load once in the background and let go, so the first compile is usually done before Start.
    static func warmUp() {
        guard folder != nil else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = models()
            if !RecitationResources.hasModels { unload() }
        }
    }

    /// A self-attention cache the model reads in place: [channel][frame] fp16 on an IOSurface.
    private struct Cache {
        let pixels: CVPixelBuffer
        let array: MLMultiArray

        init?(channels: Int, frames: Int) {
            var buffer: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
            guard CVPixelBufferCreate(nil, frames, channels, kCVPixelFormatType_OneComponent16Half, attributes, &buffer) == kCVReturnSuccess, let buffer
            else { return nil }
            pixels = buffer
            array = MLMultiArray(pixelBuffer: buffer, shape: [1, channels as NSNumber, 1, frames as NSNumber])
        }

        /// `body(base, rowStride)` in fp16 elements.
        func write(_ body: (UnsafeMutablePointer<UInt16>, Int) -> Void) {
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            body(CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt16.self), CVPixelBufferGetBytesPerRow(pixels) / 2)
        }
    }

    private let chunks: [MLModel]
    private let positions: [UInt16]
    private let nState: Int, nContext: Int, nMels: Int, nTextLayers: Int
    private let layers: [Range<Int>]          // encoder layers of each chunk
    private let keys: [Cache], values: [Cache]
    private let mel: MLMultiArray, position: MLMultiArray, mask: MLMultiArray

    /// nil unless the flag is on and the models load.
    init?() {
        guard let shared = Self.models() else { return nil }
        (chunks, positions) = shared
        var first = 0
        layers = chunks.map { model in
            let n = model.modelDescription.inputDescriptionsByName.keys.filter { $0.first == "k" }.count
            defer { first += n }
            return first..<first + n
        }
        let inputs = chunks[0].modelDescription.inputDescriptionsByName
        guard let kShape = inputs["k0"]?.multiArrayConstraint?.shape, let melShape = inputs["mel"]?.multiArrayConstraint?.shape else { return nil }
        nState = kShape[1].intValue
        nContext = kShape[3].intValue
        nMels = melShape[1].intValue
        nTextLayers = chunks[chunks.count - 1].modelDescription.outputDescriptionsByName.keys.filter { $0.hasPrefix("cross_k") }.count
        var k: [Cache] = [], v: [Cache] = []
        for _ in 0..<first {
            guard let a = Cache(channels: nState, frames: nContext), let b = Cache(channels: nState, frames: nContext) else { return nil }
            k.append(a)
            v.append(b)
        }
        (keys, values) = (k, v)
        guard let m = try? MLMultiArray(shape: melShape, dataType: .float16),
              let p = try? MLMultiArray(shape: [1, nState as NSNumber, 1, Self.block as NSNumber], dataType: .float16),
              let s = try? MLMultiArray(shape: [1, 1, 1, nContext as NSNumber], dataType: .float16)
        else { return nil }
        (mel, position, mask) = (m, p, s)
    }

    /// After ggml encoded a stream's first `frames`: take over its self-attention K/V.
    func seed(context: OpaquePointer, state: OpaquePointer, frames: Int) -> Bool {
        var k = [UInt16](repeating: 0, count: frames * nState), v = k
        for layer in keys.indices {
            guard whisper_stream_get_self_kv(context, state, Int32(layer), Int32(frames), &k, &v) == 0 else { return false }
            for (cache, source) in [(keys[layer], k), (values[layer], v)] {
                cache.write { base, row in
                    for c in 0..<nState {
                        for t in 0..<frames { base[c * row + t] = source[t * nState + c] }
                    }
                }
            }
        }
        return true
    }

    /// Encodes frames [f0, f0 + 15) from `melData` (nMels x melFrames, all the window's audio so far), f0 frames being cached,
    /// and hands the decoder their cross-attention K/V.
    func step(context: OpaquePointer, state: OpaquePointer, melData: [Float], melFrames: Int, f0: Int, f1: Int) -> Bool {
        // each prediction's output surfaces are autoreleased: without a pool per block they pile up until allocation fails
        autoreleasepool { encode(context: context, state: state, melData: melData, melFrames: melFrames, f0: f0, f1: f1) }
    }

    private func encode(context: OpaquePointer, state: OpaquePointer, melData: [Float], melFrames: Int, f0: Int, f1: Int) -> Bool {
        let block = Self.block
        guard f0 > 0, f1 - f0 == block, f1 <= nContext else { return false }
        // one encoder frame (2 mel frames) of left context for the convolutions; past the end is silence, as in ggml
        fill(mel) { out, strides in
            for m in 0..<nMels {
                for t in 0..<2 * block + 2 {
                    let i = 2 * f0 - 2 + t
                    out[m * strides[1] + t] = ggml_fp32_to_fp16(i < melFrames ? melData[m * melFrames + i] : 0)
                }
            }
        }
        fill(position) { out, strides in
            for c in 0..<nState {
                for t in 0..<block { out[c * strides[1] + t] = positions[(f0 + t) * nState + c] }
            }
        }
        let open = ggml_fp32_to_fp16(0), shut = ggml_fp32_to_fp16(Self.masked)
        fill(mask) { out, _ in
            for t in 0..<nContext { out[t] = t < f0 ? open : shut }
        }
        var x: MLFeatureValue?
        for (n, model) in chunks.enumerated() {
            var inputs: [String: MLFeatureValue] = ["mask": MLFeatureValue(multiArray: mask)]
            if let x {
                inputs["x"] = x
            } else {
                inputs["mel"] = MLFeatureValue(multiArray: mel)
                inputs["pos"] = MLFeatureValue(multiArray: position)
            }
            for layer in layers[n] {
                inputs["k\(layer)"] = MLFeatureValue(multiArray: keys[layer].array)
                inputs["v\(layer)"] = MLFeatureValue(multiArray: values[layer].array)
            }
            guard let provider = try? MLDictionaryFeatureProvider(dictionary: inputs), let out = try? model.prediction(from: provider) else { return false }
            for layer in layers[n] {
                for (cache, name) in [(keys[layer], "new_k\(layer)"), (values[layer], "new_v\(layer)")] {
                    guard let new = out.featureValue(for: name)?.multiArrayValue else { return false }
                    cache.write { base, row in
                        read(new) { source, strides in
                            for c in 0..<nState { (base + c * row + f0).update(from: source + c * strides[1], count: block) }
                        }
                    }
                }
            }
            if n < chunks.count - 1 {
                guard let next = out.featureValue(for: "x_out") else { return false }
                x = next
            } else {
                var k = [UInt16](repeating: 0, count: nTextLayers * nState * block), v = k
                for layer in 0..<nTextLayers {
                    guard let ck = out.featureValue(for: "cross_k\(layer)")?.multiArrayValue,
                          let cv = out.featureValue(for: "cross_v\(layer)")?.multiArrayValue
                    else { return false }
                    for c in 0..<nState {
                        let at = (layer * nState + c) * block
                        read(ck) { source, strides in for t in 0..<block { k[at + t] = source[c * strides[1] + t] } }
                        read(cv) { source, strides in for t in 0..<block { v[at + t] = source[c * strides[1] + t] } }
                    }
                }
                return whisper_stream_set_cross_kv(context, state, Int32(f0), Int32(block), k, v) == 0
            }
        }
        return false
    }

    private func fill(_ a: MLMultiArray, _ body: (UnsafeMutablePointer<UInt16>, [Int]) -> Void) {
        body(a.dataPointer.assumingMemoryBound(to: UInt16.self), a.strides.map(\.intValue))
    }

    private func read(_ a: MLMultiArray, _ body: (UnsafeMutablePointer<UInt16>, [Int]) -> Void) {
        precondition(a.dataType == .float16)
        fill(a, body)
    }
}
