import Accelerate
import Foundation

/// The block loop, as Logic's `ExtractStemsInternal` and `ProcessModelOutput`.
///
/// Writes stem `model.spec.stems[s]` to `files[s]`. `progress(blockNumber, blockCount)` is called
/// after each block is written. Block numbers start at 1.
func separate(_ audio: StereoBuffer, model: StemModel, files: [URL],
              progress: (_ blockNumber: Int, _ blockCount: Int) -> Void) throws
{
    let spec = model.spec
    let sampleCount = audio.count
    let blockSize = spec.blockSize

    assert(sampleCount > 0)
    assert(files.count == spec.stemCount)

    let writers = try files.map { try StemWriter(url: $0, spec: spec, totalSampleCount: sampleCount) }

    let blockCount = spec.blockCount(sampleCount: sampleCount)
    let istft = InverseSTFT(hopSize: spec.stftHopSize, frameCount: spec.stftFrameCount, blockSize: blockSize)
    // channels[0] is left, channels[1] is right.
    let channels: [UnsafeMutablePointer<Float>] = [.allocate(capacity: blockSize),
                                                   .allocate(capacity: blockSize)]
    defer {
        for channel in channels {
            channel.deallocate()
        }
    }

    for blockIndex in 0 ..< blockCount {
        let blockNumber = blockIndex + 1

        // CoreML makes Objective-C objects for each prediction.
        try autoreleasepool {
            // Fill the planar input. The last block is padded with zeros.
            let start = blockIndex * spec.stepSize
            let copyCount = min(blockSize, sampleCount - start)
            audio.left.withUnsafeBufferPointer {
                model.input.update(from: $0.baseAddress! + start, count: copyCount)
            }
            audio.right.withUnsafeBufferPointer {
                (model.input + blockSize).update(from: $0.baseAddress! + start, count: copyCount)
            }
            (model.input + copyCount).update(repeating: 0, count: blockSize - copyCount)
            (model.input + blockSize + copyCount).update(repeating: 0,
                                                         count: blockSize - copyCount)

            let outputs = try model.predict(blockNumber: blockNumber)

            for s in 0 ..< spec.stemCount {
                for c in 0 ..< 2 {
                    let dst = channels[c]
                    istft.run(outputs.spectrogram, channel: 2 * s + c, into: dst)

                    // Drum model: add the finished time-branch waveform.
                    if let time = outputs.time {
                        let src = time.base + s * time.stemStride + c * time.channelStride
                        vDSP_vadd(dst, 1, src, time.sampleStride, dst, 1, vDSP_Length(blockSize))
                    }
                }

                try writers[s].writeBlock(channels: channels)
            }
        }

        progress(blockNumber, blockCount)
    }

    for writer in writers {
        writer.finish()
    }
}
