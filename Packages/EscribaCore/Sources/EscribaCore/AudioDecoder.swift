import AVFoundation
import Foundation

public enum AudioDecoderError: Error, Equatable {
    /// AVFoundation can't open or read the file: not a media file, or damaged.
    case unreadable(fileName: String, reason: String)
    /// A media file without sound, such as a silent screen recording.
    case noAudioTrack(fileName: String)
}

extension AudioDecoderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable(let fileName, let reason):
            "Escriba can't read \(fileName). It may be damaged or in a format macOS doesn't support. (\(reason))"
        case .noAudioTrack(let fileName):
            "\(fileName) has no audio to transcribe."
        }
    }
}

/// Decodes the first audio track of any audio or video file AVFoundation can open (wav, mp3, m4a, mp4, mov, …)
/// into 16 kHz mono samples.
public enum AudioDecoder {
    @concurrent
    public static func decode(_ url: URL) async throws -> AudioTrack {
        let fileName = url.lastPathComponent
        let asset = AVURLAsset(url: url)
        let audioTrack: AVAssetTrack
        do {
            guard try await asset.load(.isReadable) else {
                throw AudioDecoderError.unreadable(fileName: fileName, reason: "not a readable media file")
            }
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw AudioDecoderError.noAudioTrack(fileName: fileName)
            }
            audioTrack = track
        } catch let error as AudioDecoderError {
            throw error
        } catch {
            throw AudioDecoderError.unreadable(fileName: fileName, reason: error.localizedDescription)
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw AudioDecoderError.unreadable(fileName: fileName, reason: error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioTrack.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw AudioDecoderError.unreadable(fileName: fileName, reason: reader.error?.localizedDescription ?? "can't start reading")
        }

        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: byteCount / MemoryLayout<Float>.size))
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount,
                                           destination: bytes.baseAddress! + start * MemoryLayout<Float>.size)
            }
            guard status == kCMBlockBufferNoErr else {
                reader.cancelReading()
                throw AudioDecoderError.unreadable(fileName: fileName, reason: "can't copy decoded audio (\(status))")
            }
        }
        if reader.status == .failed {
            throw AudioDecoderError.unreadable(fileName: fileName, reason: reader.error?.localizedDescription ?? "decoding failed")
        }
        return AudioTrack(samples: samples)
    }
}
