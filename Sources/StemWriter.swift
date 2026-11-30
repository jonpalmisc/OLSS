import Accelerate
import AVFoundation

final class StemWriter {
    private let url: URL

    /// Number of samples between the start of one block and the next; this is a bit smaller than
    /// the actual block size, as the blocks need to have overlap and be crossfaded together.
    private let stepSize: Int
    private let crossfadeLength: Int

    private let totalSampleCount: Int
    private let totalBlockCount: Int
    private var blocksWritten = 0

    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private let tails: [UnsafeMutablePointer<Float>]

    init(url: URL, spec: ModelSpec, totalSampleCount: Int) throws {
        self.url = url
        self.stepSize = spec.stepSize
        self.crossfadeLength = spec.blockSize - spec.stepSize
        self.totalSampleCount = totalSampleCount
        self.totalBlockCount = spec.blockCount(sampleCount: totalSampleCount)

        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: ModelSpec.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            self.file = try AVAudioFile(forWriting: url, settings: settings,
                                        commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw OLSSError.audioWrite(url, underlying: error)
        }

        self.buffer = AVAudioPCMBuffer(pcmFormat: self.file.processingFormat,
                                       frameCapacity: AVAudioFrameCount(self.stepSize))!
        self.tails = [.allocate(capacity: self.crossfadeLength),
                      .allocate(capacity: self.crossfadeLength)]
    }

    deinit {
        for tail in self.tails {
            tail.deallocate()
        }
    }

    func writeBlock(channels: [UnsafeMutablePointer<Float>]) throws {
        assert(self.blocksWritten < self.totalBlockCount, "more than \(self.totalBlockCount) blocks")
        assert(channels.count == self.tails.count,
               "got \(channels.count) channels, expected \(self.tails.count)")

        let isLastBlock = self.blocksWritten == self.totalBlockCount - 1
        let sampleCount = isLastBlock
            ? self.totalSampleCount - self.blocksWritten * self.stepSize
            : self.stepSize

        let bufferChannels = self.buffer.floatChannelData!
        for i in 0 ..< self.tails.count {
            self.mix(channels[i], withTail: self.tails[i], into: bufferChannels[i],
                     count: sampleCount)
        }

        self.buffer.frameLength = AVAudioFrameCount(sampleCount)
        do {
            try self.file.write(from: self.buffer)
        } catch {
            throw OLSSError.audioWrite(self.url, underlying: error)
        }

        self.blocksWritten += 1
    }

    private func mix(_ sourceBuffer: UnsafePointer<Float>, withTail tailBuffer: UnsafeMutablePointer<Float>,
                     into destBuffer: UnsafeMutablePointer<Float>, count: Int)
    {
        destBuffer.update(from: sourceBuffer, count: count)

        if self.blocksWritten > 0 {
            let crossfadeLength = min(self.crossfadeLength, count)
            var start: Float = 0
            var step = 1 / Float(self.crossfadeLength)
            vDSP_vrampmul(sourceBuffer, 1, &start, &step, destBuffer, 1, vDSP_Length(crossfadeLength))
            vDSP_vadd(destBuffer, 1, tailBuffer, 1, destBuffer, 1, vDSP_Length(crossfadeLength))
        }

        var start: Float = 1
        var increment = -1 / Float(self.crossfadeLength)
        vDSP_vrampmul(sourceBuffer + self.stepSize, 1, &start, &increment, tailBuffer, 1,
                      vDSP_Length(self.crossfadeLength))
    }

    func finish() {
        assert(self.blocksWritten == self.totalBlockCount,
               "\(self.blocksWritten) of \(self.totalBlockCount) blocks written")
        self.file.close()
    }
}
