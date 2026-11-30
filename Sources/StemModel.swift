import CoreML
import Foundation

/// One spectrogram tensor (real or imaginary part) addressed by channel, frame and bin.
struct StridedSpectrogram {
    let base: UnsafePointer<Float>
    let channelStride: Int
    let frameStride: Int
    let binStride: Int
}

/// The spectrogram outputs of one prediction. Channel = stem * 2 + stereo channel.
struct SpectrogramView {
    let real: StridedSpectrogram
    let imag: StridedSpectrogram
}

/// The waveform output `[1, stems, 2, blockSize]` of the drum model.
struct TimeView {
    let base: UnsafePointer<Float>
    let stemStride: Int
    let channelStride: Int
    let sampleStride: Int
}

/// Views into the outputs of one prediction. The pointers are valid while this value is alive
/// and until the next `predict()` call.
struct ModelOutputs {
    let spectrogram: SpectrogramView
    let time: TimeView?
    fileprivate let arrays: [MLMultiArray] // keeps the memory alive
}

/// A loaded model with one reused input array and preallocated output backings, as Logic's
/// `CreateModel`, `CreateModelInputArray` and `CreatePredictionOptions`.
final class StemModel {
    let spec: ModelSpec
    /// Planar model input: L at [0, blockSize), R at [blockSize, 2 * blockSize).
    let input: UnsafeMutablePointer<Float>

    private let model: MLModel
    private let inputArray: MLMultiArray
    private let features: MLFeatureProvider
    private let options = MLPredictionOptions()
    private let backings: [String: MLMultiArray]

    /// The caller checks that `url` exists.
    init(url: URL, spec: ModelSpec) throws {
        self.spec = spec

        let config = MLModelConfiguration()
        // Logic uses the same compute units for both models.
        config.computeUnits = .cpuAndGPU
        do {
            self.model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            throw OLSSError.modelLoad(url, underlying: error)
        }

        // Validate before any audio is processed. This finds a changed model in a new Logic.
        let description = self.model.modelDescription
        try Self.validate(name: ModelSpec.inputName, shape: spec.inputShape, kind: "input",
                          in: description.inputDescriptionsByName, spec: spec)

        var shapes = [spec.realParamName: spec.spectrogramShape, spec.imaginaryParamName: spec.spectrogramShape]
        if let timeName = spec.timeParamName {
            shapes[timeName] = spec.timeShape
        }

        for (name, shape) in shapes {
            try Self.validate(name: name, shape: shape, kind: "output",
                              in: description.outputDescriptionsByName, spec: spec)
        }

        self.inputArray = try MLMultiArray(shape: spec.inputShape.map { NSNumber(value: $0) },
                                           dataType: .float32)
        assert(self.inputArray.strides.map(\.intValue)
            == [2 * spec.blockSize, spec.blockSize, 1], "input array is not packed")
        self.input = self.inputArray.dataPointer.assumingMemoryBound(to: Float.self)
        self.features = try MLDictionaryFeatureProvider(
            dictionary: [ModelSpec.inputName: MLFeatureValue(multiArray: self.inputArray)]
        )

        var backings: [String: MLMultiArray] = [:]
        for (name, shape) in shapes {
            backings[name] = try MLMultiArray(shape: shape.map { NSNumber(value: $0) },
                                              dataType: .float32)
        }
        self.backings = backings
        self.options.outputBackings = backings
    }

    /// Throws `modelMismatch` unless `descriptions` has an fp32 multi-array `name` with `shape`.
    private static func validate(name: String, shape: [Int], kind: String,
                                 in descriptions: [String: MLFeatureDescription],
                                 spec: ModelSpec) throws
    {
        guard let constraint = descriptions[name]?.multiArrayConstraint else {
            throw OLSSError.modelMismatch(
                model: spec.modelName, item: "\(kind) \(name)", expected: "fp32 \(shape)",
                found: "no multi-array \(kind) with this name (have \(descriptions.keys.sorted()))"
            )
        }

        try self.checkArray(dataType: constraint.dataType, shape: constraint.shape,
                            expected: shape, item: "\(kind) \(name)", spec: spec)
    }

    /// Throws `modelMismatch` unless the array is fp32 with shape `expected`.
    private static func checkArray(dataType: MLMultiArrayDataType, shape: [NSNumber],
                                   expected: [Int], item: String, spec: ModelSpec) throws
    {
        let found = shape.map(\.intValue)
        guard dataType == .float32, found == expected else {
            throw OLSSError.modelMismatch(
                model: spec.modelName, item: item, expected: "fp32 \(expected)",
                found: "type \(dataType.rawValue) \(found)"
            )
        }
    }

    /// Runs the model on `input`. The outputs normally go into the preallocated backings.
    /// `blockNumber` is only for error messages.
    func predict(blockNumber: Int) throws -> ModelOutputs {
        let result: MLFeatureProvider
        do {
            result = try self.model.prediction(from: self.features, options: self.options)
        } catch {
            throw OLSSError.prediction(model: self.spec.modelName, blockNumber: blockNumber,
                                       underlying: error)
        }

        let real = try self.output(named: self.spec.realParamName,
                                   shape: self.spec.spectrogramShape, in: result)
        let imaginary = try self.output(named: self.spec.imaginaryParamName,
                                   shape: self.spec.spectrogramShape, in: result)
        var arrays = [real, imaginary]

        var time: TimeView?
        if let timeName = self.spec.timeParamName {
            let array = try self.output(named: timeName, shape: self.spec.timeShape, in: result)
            let s = array.strides.map(\.intValue)
            time = TimeView(base: Self.floats(array), stemStride: s[1], channelStride: s[2],
                            sampleStride: s[3])
            arrays.append(array)
        }

        let spectrogram = SpectrogramView(real: self.strided(real), imag: self.strided(imaginary))
        return ModelOutputs(spectrogram: spectrogram, time: time, arrays: arrays)
    }

    /// Returns the backing if CoreML used it. Otherwise returns CoreML's own array, which is read
    /// with its own strides.
    private func output(named name: String, shape: [Int],
                        in result: MLFeatureProvider) throws -> MLMultiArray
    {
        let backing = self.backings[name]!

        guard let array = result.featureValue(for: name)?.multiArrayValue else {
            throw OLSSError.modelMismatch(model: self.spec.modelName, item: "output \(name)",
                                          expected: "multi-array", found: "none")
        }
        if array.dataPointer == backing.dataPointer {
            return backing
        }

        try Self.checkArray(dataType: array.dataType, shape: array.shape, expected: shape,
                            item: "output \(name)", spec: self.spec)
        return array
    }

    private func strided(_ array: MLMultiArray) -> StridedSpectrogram {
        let s = array.strides.map(\.intValue)
        let (frameAxis, binAxis) = self.spec.layout == .frameMajor ? (2, 3) : (3, 2)
        return StridedSpectrogram(base: Self.floats(array), channelStride: s[1],
                                  frameStride: s[frameAxis], binStride: s[binAxis])
    }

    private static func floats(_ array: MLMultiArray) -> UnsafePointer<Float> {
        UnsafePointer(array.dataPointer.assumingMemoryBound(to: Float.self))
    }
}
