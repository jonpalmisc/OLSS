import AVFoundation

/// Planar stereo audio. `left` and `right` have equal lengths.
struct StereoBuffer {
    var left: [Float]
    var right: [Float]

    var count: Int {
        self.left.count
    }
}

enum AudioFile {
    /// Decodes a file to 44.1 kHz stereo Float32.
    ///
    /// Mono is copied to both channels. More than 2 channels: the first 2 are used (Logic gives
    /// silence, which looks like a bug). At 44.1 kHz the samples are exact. Other
    /// rates are converted once for the full file, not per block as Logic does.
    static func decode(_ url: URL) throws -> StereoBuffer {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw OLSSError.audioRead(url, underlying: error)
        }
        guard file.length > 0 else { throw OLSSError.emptyInput(url) }
        guard file.length <= Int64(AVAudioFrameCount.max) else {
            throw OLSSError.audioRead(url, underlying: CocoaError(.fileReadTooLarge))
        }

        // processingFormat is Float32, non-interleaved, at the file rate.
        let format = file.processingFormat
        let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                      frameCapacity: AVAudioFrameCount(file.length))!
        do {
            try file.read(into: buffer)
        } catch {
            throw OLSSError.audioRead(url, underlying: error)
        }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { throw OLSSError.emptyInput(url) }

        let channels = buffer.floatChannelData!
        let left = channels[0]
        let right = format.channelCount >= 2 ? channels[1] : channels[0]

        if format.sampleRate == ModelSpec.sampleRate {
            return StereoBuffer(left: Array(UnsafeBufferPointer(start: left, count: frameCount)),
                                right: Array(UnsafeBufferPointer(start: right, count: frameCount)))
        }

        // Make a stereo buffer at the file rate, then convert only the rate.
        let stereoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: format.sampleRate, channels: 2,
                                         interleaved: false)!
        let stereo = AVAudioPCMBuffer(pcmFormat: stereoFormat,
                                      frameCapacity: AVAudioFrameCount(frameCount))!
        stereo.floatChannelData![0].update(from: left, count: frameCount)
        stereo.floatChannelData![1].update(from: right, count: frameCount)
        stereo.frameLength = AVAudioFrameCount(frameCount)
        return try self.resample(stereo, url: url)
    }

    /// Closest match to Logic's `CAudioToolboxSRC(..., 'norm', 64)` (inferred).
    private static func resample(_ source: AVAudioPCMBuffer, url: URL) throws -> StereoBuffer {
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: ModelSpec.sampleRate, channels: 2,
                                      interleaved: false)!
        let converter = AVAudioConverter(from: source.format, to: outFormat)!
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal

        let expected = Int((Double(source.frameLength) * ModelSpec.sampleRate
                / source.format.sampleRate).rounded(.up))
        var result = StereoBuffer(left: [], right: [])
        result.left.reserveCapacity(expected)
        result.right.reserveCapacity(expected)

        let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 65536)!
        var given = false
        while true {
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, inputStatus in
                if given {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                given = true
                inputStatus.pointee = .haveData
                return source
            }

            if status == .error {
                throw OLSSError.audioRead(url,
                                          underlying: error ?? CocoaError(.fileReadUnknown))
            }

            let sampleCount = Int(buffer.frameLength)
            let channels = buffer.floatChannelData!
            result.left.append(contentsOf: UnsafeBufferPointer(start: channels[0],
                                                               count: sampleCount))
            result.right.append(contentsOf: UnsafeBufferPointer(start: channels[1],
                                                                count: sampleCount))

            // The input block never reports `.noDataNow`, so the converter cannot run dry.
            assert(status != .inputRanDry)
            if status == .endOfStream {
                break
            }
        }

        guard result.count > 0 else { throw OLSSError.emptyInput(url) }
        return result
    }
}
