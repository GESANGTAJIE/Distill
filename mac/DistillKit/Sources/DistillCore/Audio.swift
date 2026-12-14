import Foundation

/// Peak absolute value.
public func peak(_ a: [Float]) -> Float {
    var m: Float = 0
    for x in a { m = max(m, abs(x)) }
    return m
}

/// Root mean square (accumulated in Double, like the numpy version).
public func rms(_ a: [Float]) -> Double {
    if a.isEmpty { return 0 }
    var s = 0.0
    for x in a { s += Double(x) * Double(x) }
    return (s / Double(a.count)).squareRoot()
}

/// Amplitude ratio in dB; floors at -120 dB to avoid -inf.
public func decibels(_ amplitude: Double) -> Double {
    20.0 * log10(max(amplitude, 1e-6))
}

/// Port of `audio.utils.resample`: windowed-sinc low-pass when downsampling, then linear interpolation.
public func resample(_ audio: [Float], from srcRate: Int, to dstRate: Int = 16000) -> [Float] {
    precondition(srcRate > 0 && dstRate > 0, "sample rates must be positive")
    if srcRate == dstRate || audio.isEmpty { return audio }
    var a = audio
    if dstRate < srcRate {
        let fc = 0.45 * Double(dstRate) / Double(srcRate)
        let ratio = Double(srcRate) / Double(dstRate)
        let half = max(8, Int((8 * ratio).rounded(.up)))
        var h = [Double](repeating: 0, count: 2 * half + 1)
        var sum = 0.0
        for i in 0..<h.count {
            let n = Double(i - half)
            let x = 2 * fc * n
            let sinc = x == 0 ? 1.0 : sin(Double.pi * x) / (Double.pi * x)
            let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(i) / Double(2 * half))
                + 0.08 * cos(4 * Double.pi * Double(i) / Double(2 * half))
            h[i] = 2 * fc * sinc * w
            sum += h[i]
        }
        for i in 0..<h.count { h[i] /= sum }
        let count = audio.count
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            var acc = 0.0
            for k in 0..<h.count {
                let idx = min(max(i + k - half, 0), count - 1)  // edge padding
                acc += Double(audio[idx]) * h[k]
            }
            out[i] = Float(acc)
        }
        a = out
    }
    let nOut = Int((Double(a.count) * Double(dstRate) / Double(srcRate)).rounded())
    if nOut <= 0 { return [] }
    let step = Double(srcRate) / Double(dstRate)
    var out = [Float](repeating: 0, count: nOut)
    for i in 0..<nOut {
        let pos = min(Double(i) * step, Double(a.count - 1))
        let i0 = Int(pos)
        let i1 = min(i0 + 1, a.count - 1)
        let f = Float(pos - Double(i0))
        out[i] = a[i0] * (1 - f) + a[i1] * f
    }
    return out
}
