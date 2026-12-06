import Foundation

/// Trims leading and trailing near-silence from synthesized speech.
///
/// Kokoro (and Apple voices) pad each clip with silence. Played back to back, the padding of one clip
/// plus the start of the next adds up to about a second between sentences. The player trims it and
/// inserts its own planned pause instead.
public enum AudioTrim {
    /// - Parameters:
    ///   - threshold: absolute amplitude below which a sample counts as silence.
    ///   - keep: seconds of the quiet edge to keep on each side so consonants are not clipped.
    public static func trimSilence(_ samples: [Float], sampleRate: Double,
                                   threshold: Float = 0.008, keep: Double = 0.04) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return samples }
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              let last = samples.lastIndex(where: { abs($0) > threshold }) else {
            return []
        }
        let pad = Int(keep * sampleRate)
        let lo = max(0, first - pad)
        let hi = min(samples.count - 1, last + pad)
        return Array(samples[lo...hi])
    }
}
