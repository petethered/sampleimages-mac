import Foundation

/// The body shrunk by a whole factor, kept in step as rows are added above or below. Rows wait
/// at each end until there are enough to make a whole shrunk row.
struct PreviewStrip {
    private var factor = 1
    private var width = 0
    private var aboveBlocks: [[UInt8]] = []
    private var belowPixels: [UInt8] = []
    private var pendingAbove: [UInt8] = []
    private var pendingBelow: [UInt8] = []

    static func factor(width: Int, maxWidth: Int) -> Int {
        max(1, (width + maxWidth - 1) / max(maxWidth, 1))
    }

    var pixels: [UInt8] { aboveBlocks.reversed().flatMap { $0 } + belowPixels }

    mutating func reset(width: Int, maxWidth: Int) {
        self = PreviewStrip()
        self.width = width
        factor = Self.factor(width: width, maxWidth: maxWidth)
    }

    mutating func addBelow(_ rows: [UInt8], rowBytes: Int) {
        pendingBelow += rows
        let whole = (pendingBelow.count / rowBytes) / factor * factor
        guard whole > 0 else { return }
        belowPixels += Self.shrink(Array(pendingBelow.prefix(whole * rowBytes)), width: width, rows: whole, by: factor)
        pendingBelow.removeFirst(whole * rowBytes)
    }

    mutating func addAbove(_ rows: [UInt8], rowBytes: Int) {
        pendingAbove = rows + pendingAbove
        let count = pendingAbove.count / rowBytes
        let whole = count / factor * factor
        guard whole > 0 else { return }
        // The rows nearest what's already shrunk are the bottom ones.
        aboveBlocks.append(Self.shrink(Array(pendingAbove.suffix(whole * rowBytes)), width: width, rows: whole, by: factor))
        pendingAbove.removeLast(whole * rowBytes)
    }

    /// Averages each `by` × `by` block of BGRA pixels; leftover rows and columns are dropped.
    static func shrink(_ pixels: [UInt8], width: Int, rows: Int, by k: Int) -> [UInt8] {
        let outW = width / k, outH = rows / k
        guard outW > 0, outH > 0 else { return [] }
        if k == 1 { return Array(pixels.prefix(outH * width * 4)) }
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        let area = k * k
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<outH {
                    for x in 0..<outW {
                        var b = 0, g = 0, r = 0
                        for dy in 0..<k {
                            var p = ((y * k + dy) * width + x * k) * 4
                            for _ in 0..<k {
                                b += Int(src[p]); g += Int(src[p + 1]); r += Int(src[p + 2])
                                p += 4
                            }
                        }
                        let o = (y * outW + x) * 4
                        dst[o] = UInt8(b / area); dst[o + 1] = UInt8(g / area); dst[o + 2] = UInt8(r / area); dst[o + 3] = 255
                    }
                }
            }
        }
        return out
    }
}
