import Accelerate

/// Inverse STFT of one stem channel, as the DSP part of Logic's `ProcessModelOutput`.
///
/// Logic synthesizes with a symmetric Hann window, but the model graph analyzes with a periodic
/// Hann. We keep this mismatch to match Logic.
final class InverseSTFT {
    private let hop: Int
    private let frameCount: Int
    private let blockSize: Int

    private static let nFFT = ModelSpec.nFFT
    private static let halfN = ModelSpec.nFFT / 2
    private static let log2n = vDSP_Length(nFFT.trailingZeroBitCount)

    private let olaLength: Int
    private let window: UnsafeMutablePointer<Float> // nFFT
    private let envelope: UnsafeMutablePointer<Float> // olaLength, sum of window^2
    private let ola: UnsafeMutablePointer<Float> // olaLength
    private let frame: UnsafeMutablePointer<Float> // nFFT
    private let realp: UnsafeMutablePointer<Float> // halfN
    private let imagp: UnsafeMutablePointer<Float> // halfN
    private let fftSetup: FFTSetup

    init(hopSize: Int, frameCount: Int, blockSize: Int) {
        self.hop = hopSize
        self.frameCount = frameCount
        self.blockSize = blockSize
        self.olaLength = Self.nFFT + hopSize * (frameCount - 1)
        assert(self.olaLength >= Self.halfN + blockSize,
               "overlap-add buffer is shorter than the block")

        self.window = .allocate(capacity: Self.nFFT)
        for i in 0 ..< Self.nFFT {
            self.window[i] = 0.5 * (1 - cosf(2 * Float.pi * Float(i) / Float(Self.nFFT - 1)))
        }

        // Logic builds the same envelope during block 0. It does not depend on the data.
        self.envelope = .allocate(capacity: self.olaLength)
        self.envelope.initialize(repeating: 0, count: self.olaLength)
        for t in 0 ..< frameCount {
            let dst = self.envelope + t * hopSize
            for i in 0 ..< Self.nFFT {
                dst[i] += self.window[i] * self.window[i]
            }
        }
        // Logic divides with no epsilon. This is safe only if the envelope is positive here.
        for i in 0 ..< blockSize {
            assert(self.envelope[Self.halfN + i] > 0,
                   "window envelope is zero at \(Self.halfN + i)")
        }

        self.ola = .allocate(capacity: self.olaLength)
        self.frame = .allocate(capacity: Self.nFFT)
        self.realp = .allocate(capacity: Self.halfN)
        self.imagp = .allocate(capacity: Self.halfN)
        self.fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))!
    }

    deinit {
        vDSP_destroy_fftsetup(self.fftSetup)
        self.window.deallocate()
        self.envelope.deallocate()
        self.ola.deallocate()
        self.frame.deallocate()
        self.realp.deallocate()
        self.imagp.deallocate()
    }

    /// Writes `blockSize` samples of spectrogram channel `channel` into `dst`.
    func run(_ spectrogram: SpectrogramView, channel: Int, into dst: UnsafeMutablePointer<Float>) {
        let real = spectrogram.real
        let imag = spectrogram.imag
        var split = DSPSplitComplex(realp: self.realp, imagp: self.imagp)
        var scale = 1 / Float(Self.nFFT)

        vDSP_vclr(self.ola, 1, vDSP_Length(self.olaLength))

        for t in 0 ..< self.frameCount {
            let realBins = real.base + channel * real.channelStride + t * real.frameStride
            let imagBins = imag.base + channel * imag.channelStride + t * imag.frameStride
            for k in 0 ..< Self.halfN {
                self.realp[k] = realBins[k * real.binStride]
                self.imagp[k] = imagBins[k * imag.binStride]
            }

            // vDSP packed format: the Nyquist real part goes in imagp[0]. The DC and Nyquist
            // imaginary parts are dropped, which is correct for a real signal.
            self.imagp[0] = realBins[Self.halfN * real.binStride]

            // A zrip inverse of a one-sided spectrum gives nFFT times the signal.
            vDSP_fft_zrip(self.fftSetup, &split, 1, Self.log2n,
                          FFTDirection(kFFTDirection_Inverse))
            self.frame.withMemoryRebound(to: DSPComplex.self, capacity: Self.halfN) {
                vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(Self.halfN))
            }
            vDSP_vsmul(self.frame, 1, &scale, self.frame, 1, vDSP_Length(Self.nFFT))
            vDSP_vmul(self.frame, 1, self.window, 1, self.frame, 1, vDSP_Length(Self.nFFT))

            let olaFrame = self.ola + t * self.hop
            vDSP_vadd(olaFrame, 1, self.frame, 1, olaFrame, 1, vDSP_Length(Self.nFFT))
        }

        // Skip the center padding of nFFT / 2, then normalize: dst = ola / envelope.
        vDSP_vdiv(self.envelope + Self.halfN, 1, self.ola + Self.halfN, 1, dst, 1,
                  vDSP_Length(self.blockSize))
    }
}
