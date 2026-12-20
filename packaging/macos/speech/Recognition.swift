import AVFoundation
import Foundation
import whisper

enum RecognitionError: Error { case noTrack, decode, model, failed, empty }

func recognize(_ url: URL, weights: URL, progress: (Int) -> Void, receive: (Int, Int, String) throws -> Void) async throws {
    let source = AVURLAsset(url: url)
    guard let track = try await source.loadTracks(withMediaType: .audio).first else {
        throw RecognitionError.noTrack
    }
    let reader = try AVAssetReader(asset: source)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false
    ])
    guard reader.canAdd(output) else { throw RecognitionError.decode }
    reader.add(output)
    guard reader.startReading() else { throw RecognitionError.decode }
    defer { reader.cancelReading() }
    var config = whisper_context_default_params()
    config.use_gpu = false
    guard let ctx = whisper_init_from_file_with_params(weights.path, config) else {
        throw RecognitionError.model
    }
    defer { whisper_free(ctx) }
    var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
    params.n_threads = 4
    params.no_context = true
    params.print_realtime = false
    params.print_progress = false
    params.print_timestamps = false
    params.token_timestamps = true
    params.split_on_word = true
    params.max_len = 38
    var last = 0
    var samples = [Float]()
    let chunk = 30 * 16000
    var offset = 0
    func flush(_ count: Int) throws {
        defer {
            samples.removeFirst(count)
            offset += count
            progress(offset / 16)
        }
        guard samples.prefix(count).contains(where: { abs($0) > 0.0001 }) else { return }
        let status = "ru".withCString { language in
            var request = params
            request.language = language
            return whisper_full(ctx, request, samples, Int32(count))
        }
        guard status == 0 else { throw RecognitionError.failed }
        for i in 0..<whisper_full_n_segments(ctx) {
            let text = String(cString: whisper_full_get_segment_text(ctx, i))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let start = max(last, offset / 16 + Int(whisper_full_get_segment_t0(ctx, i)) * 10)
            let end = min((offset + count) / 16, offset / 16 + Int(whisper_full_get_segment_t1(ctx, i)) * 10)
            if !text.isEmpty && start < end {
                try receive(start, end, text)
                last = end
            }
        }
    }
    while let sample = output.copyNextSampleBuffer() {
        try autoreleasepool {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw RecognitionError.decode }
            let size = CMBlockBufferGetDataLength(block)
            guard size > 0 && size % 4 == 0 else { throw RecognitionError.decode }
            let old = samples.count
            samples.append(contentsOf: repeatElement(0, count: size / 4))
            let status = samples.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size,
                    destination: raw.baseAddress!.advanced(by: old * 4))
            }
            guard status == kCMBlockBufferNoErr else { throw RecognitionError.decode }
            let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if old == 0 && seconds.isFinite { offset = max(0, Int(seconds * 16000)) }
            if samples.count >= chunk { try flush(chunk) }
        }
    }
    guard reader.status == .completed else { throw RecognitionError.decode }
    if !samples.isEmpty { try flush(samples.count) }
    if last == 0 { throw RecognitionError.empty }
}
