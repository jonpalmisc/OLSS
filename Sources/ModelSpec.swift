enum SpectrogramLayout {
    case frameMajor // [1, 12, frame, bin]
    case binMajor // [1, 12, bin, frame]
}

enum Stem {
    case vocals, drums, bass, guitar, piano, other
    case kick, snare, hiHat, toms, cymbals, drumsOther

    var fileName: String {
        switch self {
        case .vocals: "vocals.wav"
        case .drums: "drums.wav"
        case .bass: "bass.wav"
        case .guitar: "guitar.wav"
        case .piano: "piano.wav"
        case .other: "other.wav"
        case .kick: "drums_kick.wav"
        case .snare: "drums_snare.wav"
        case .hiHat: "drums_hihat.wav"
        case .toms: "drums_toms.wav"
        case .cymbals: "drums_cymbals.wav"
        case .drumsOther: "drums_other.wav"
        }
    }
}

struct ModelSpec {
    let modelName: String

    let blockSize: Int
    // NB: Should be `ceilf(0.9 * blockSize)` if trying to match Logic exactly.
    let stepSize: Int

    /// Inverse-STFT hop in samples.
    let stftHopSize: Int

    let realParamName: String
    let imaginaryParamName: String
    let timeParamName: String?

    let layout: SpectrogramLayout

    let outputStems: [Stem]

    static let nFFT = 2048
    static let binCount = nFFT / 2 + 1
    static let sampleRate = 44100.0
    static let inputName = "input"

    var stemCount: Int {
        self.outputStems.count
    }

    /// STFT frames per block, with center padding.
    var stftFrameCount: Int {
        self.blockSize / self.stftHopSize + 1
    }

    var inputShape: [Int] {
        [1, 2, self.blockSize]
    }

    var spectrogramShape: [Int] {
        switch self.layout {
        case .frameMajor: [1, 2 * self.stemCount, self.stftFrameCount, Self.binCount]
        case .binMajor: [1, 2 * self.stemCount, Self.binCount, self.stftFrameCount]
        }
    }

    var timeShape: [Int] {
        [1, self.stemCount, 2, self.blockSize]
    }

    func blockCount(sampleCount: Int) -> Int {
        return (sampleCount + self.stepSize - 1) / self.stepSize
    }

    static let sixStem = ModelSpec(
        modelName: "ke77nsfms3_8024.mlmodelc",
        blockSize: 588_800,
        stepSize: 529_920,
        stftHopSize: 512,
        realParamName: "var_11707",
        imaginaryParamName: "var_11751",
        timeParamName: nil,
        layout: .frameMajor,
        outputStems: [.bass, .drums, .other, .vocals, .guitar, .piano]
    )

    static let drums = ModelSpec(
        modelName: "checkpoint_277000_zeb99ngfer.mlmodelc",
        blockSize: 266_240,
        stepSize: 239_616,
        stftHopSize: 1024,
        realParamName: "stft_real",
        imaginaryParamName: "stft_imag",
        timeParamName: "time_output",
        layout: .binMajor,
        outputStems: [.kick, .snare, .hiHat, .toms, .cymbals, .drumsOther]
    )
}
