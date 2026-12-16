import Foundation

/// Some of a frame's vertical bands, as merged column ranges.
struct BandMask {
    let bands: [Bool]
    let ranges: [Range<Int>]
    let columnCount: Int
    /// Bands with something in them were left out (they didn't line up).
    let leavesOutContent: Bool
    var isFull: Bool { !bands.contains(false) }

    init(_ bands: [Bool], columns: [Range<Int>], leavesOutContent: Bool = false) {
        self.bands = bands
        self.leavesOutContent = leavesOutContent
        var ranges: [Range<Int>] = []
        for (b, range) in columns.enumerated() where bands[b] {
            if let lastRange = ranges.last, lastRange.upperBound == range.lowerBound {
                ranges[ranges.count - 1] = lastRange.lowerBound ..< range.upperBound
            } else {
                ranges.append(range)
            }
        }
        self.ranges = ranges
        columnCount = ranges.reduce(0) { $0 + $1.count }
    }
}

/// What the matcher needs to know about a frame, worked out once per frame in one pass.
struct FrameFeatures {
    /// Per row: a hash of its bytes, whether it's one colour, and its ink (colour bytes more than
    /// `nearDifference` from the row's first pixel).
    let hashes: [UInt64]
    let uniform: [Bool]
    let ink: [Int]
    /// The same per band (row * bands + band), measured from the band's first pixel.
    let bandUniform: [Bool]
    let bandInk: [Int]
    /// Per band, per row: edge energy, the grey steps between neighbouring pixels above `edgeFloor`.
    let signal: [[Double]]
    /// Every pixel's grey level, row by row.
    let grey: [UInt8]

    init(_ frame: StitchFrame, bands columns: [Range<Int>]) {
        let w = frame.width, h = frame.height, bands = columns.count
        var hashes = [UInt64](repeating: 0, count: h)
        var uniform = [Bool](repeating: true, count: h)
        var ink = [Int](repeating: 0, count: h)
        var bandUniform = [Bool](repeating: true, count: h * bands)
        var bandInk = [Int](repeating: 0, count: h * bands)
        var energy = [Double](repeating: 0, count: h * bands)
        var grey = [UInt8](repeating: 0, count: w * h)
        // Rows are independent: spread them over the cores.
        frame.pixels.withUnsafeBytes { raw in
            hashes.withUnsafeMutableBufferPointer { hashes in
            uniform.withUnsafeMutableBufferPointer { uniform in
            ink.withUnsafeMutableBufferPointer { ink in
            bandUniform.withUnsafeMutableBufferPointer { bandUniform in
            bandInk.withUnsafeMutableBufferPointer { bandInk in
            energy.withUnsafeMutableBufferPointer { energy in
            grey.withUnsafeMutableBufferPointer { grey in
                inChunks(of: h) { rows in
                    for y in rows {
                        Self.measure(row: y, raw, width: w, columns: columns, hash: &hashes[y], uniform: &uniform[y],
                                     ink: &ink[y], bandUniform: bandUniform.baseAddress! + y * bands,
                                     bandInk: bandInk.baseAddress! + y * bands, energy: energy.baseAddress!,
                                     height: h, grey: grey.baseAddress! + y * w)
                    }
                }
            }
            }
            }
            }
            }
            }
            }
        }
        self.hashes = hashes
        self.uniform = uniform
        self.ink = ink
        self.bandUniform = bandUniform
        self.bandInk = bandInk
        signal = (0..<bands).map { Array(energy[($0 * h) ..< (($0 + 1) * h)]) }
        self.grey = grey
    }

    /// One row's measures (see the properties). `energy` is band-major: band * height + row.
    private static func measure(row y: Int, _ raw: UnsafeRawBufferPointer, width w: Int, columns: [Range<Int>],
                                hash: inout UInt64, uniform: inout Bool, ink: inout Int,
                                bandUniform: UnsafeMutablePointer<Bool>, bandInk: UnsafeMutablePointer<Int>,
                                energy: UnsafeMutablePointer<Double>, height h: Int, grey: UnsafeMutablePointer<UInt8>) {
        let flat = Stitcher.flatTolerance, near = Stitcher.nearDifference, floor = Stitcher.edgeFloor
        let px = raw.bindMemory(to: UInt8.self)
        let base = y * w * 4
        var rowHash: UInt64 = 0xCBF2_9CE4_8422_2325
        var k = 0
        while k + 8 <= w * 4 {
            rowHash = (rowHash ^ raw.loadUnaligned(fromByteOffset: base + k, as: UInt64.self)) &* 0x100_0000_01B3
            k += 8
        }
        while k < w * 4 {
            rowHash = (rowHash ^ UInt64(px[base + k])) &* 0x100_0000_01B3
            k += 1
        }
        hash = rowHash
        let r0 = Int(px[base]), g0 = Int(px[base + 1]), b0 = Int(px[base + 2])
        var rowUniform = true, rowInk = 0
        var previousGrey = 0
        for (b, range) in columns.enumerated() {
            let f = base + range.lowerBound * 4
            let rb = Int(px[f]), gb = Int(px[f + 1]), bb = Int(px[f + 2])
            var uni = true, bInk = 0
            var sum = 0
            for x in range {
                let p = base + x * 4
                let c0 = Int(px[p]), c1 = Int(px[p + 1]), c2 = Int(px[p + 2])
                if x > 0 {
                    let d0 = abs(c0 - r0), d1 = abs(c1 - g0), d2 = abs(c2 - b0)
                    if d0 > flat || d1 > flat || d2 > flat { rowUniform = false }
                    rowInk += (d0 > near ? 1 : 0) + (d1 > near ? 1 : 0) + (d2 > near ? 1 : 0)
                }
                if x > range.lowerBound {
                    let e0 = abs(c0 - rb), e1 = abs(c1 - gb), e2 = abs(c2 - bb)
                    if e0 > flat || e1 > flat || e2 > flat { uni = false }
                    bInk += (e0 > near ? 1 : 0) + (e1 > near ? 1 : 0) + (e2 > near ? 1 : 0)
                }
                let level = (29 * c0 + 150 * c1 + 77 * c2) >> 8
                grey[x] = UInt8(level)
                if x > 0 {
                    let step = abs(level - previousGrey) - floor
                    if step > 0 { sum += step }
                }
                previousGrey = level
            }
            bandUniform[b] = uni
            bandInk[b] = bInk
            energy[b * h + y] = Double(sum)
        }
        uniform = rowUniform
        ink = rowInk
    }
}

/// Runs `body` over `0..<count` in chunks of rows, on all the cores at once, and returns when all
/// are done. Sharing the closure across threads is safe only because each call writes just its
/// own rows' results, and everything else it reads (the stitcher's frames and features) isn't
/// written while it runs.
func inChunks(of count: Int, size: Int = 32, _ body: (Range<Int>) -> Void) {
    withoutActuallyEscaping(body) { body in
        let shared = UncheckedSendable(body)
        DispatchQueue.concurrentPerform(iterations: (count + size - 1) / size) { c in
            shared.value((c * size) ..< min(count, (c + 1) * size))
        }
    }
}

/// Lets `inChunks` hand one closure to every thread (see there for why that's safe).
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
