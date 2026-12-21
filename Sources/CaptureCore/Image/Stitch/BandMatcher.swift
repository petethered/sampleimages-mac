import Foundation

/// Compares the frame being placed with the reference (the last accepted frame), row by row
/// and band by band: whether rows are the same or unchanged, where each band's content moved,
/// and which bands line up at an offset. Made for one frame by `Stitcher.place`; holds no
/// reference to the stitcher.
struct BandMatcher {
    let width: Int
    let rowBytes: Int
    /// Column ranges of the bands, and a mask for all of them and for each one.
    let bandColumns: [Range<Int>]
    let fullMask: BandMask
    let singleMasks: [BandMask]
    /// The reference, and the frame being placed, with what's known of each.
    let last: StitchFrame
    let lastF: FrameFeatures
    let current: StitchFrame
    let currentF: FrameFeatures
    /// Whether each row is unchanged from the reference, whole and per band. Filled in by
    /// `Stitcher.place` with `same(y, y, …)` before anything reads them.
    var rowUnchanged: [Bool] = []
    var bandUnchanged: [Bool] = []

    var bands: Int { bandColumns.count }

    /// Whether the frame's row i shows the same thing as the reference's row j, in the mask's
    /// columns: identical, or near enough (see `nearShare`).
    func same(_ i: Int, _ j: Int, _ mask: BandMask) -> Bool {
        let a = currentF, b = lastF
        let inkA: Int, inkB: Int, columns: Int
        if mask.isFull {
            if a.hashes[i] == b.hashes[j] { return true }
            inkA = a.ink[i]; inkB = b.ink[j]; columns = width
        } else {
            inkA = mask.bands.indices.reduce(0) { mask.bands[$1] ? $0 + a.bandInk[i * bands + $1] : $0 }
            inkB = mask.bands.indices.reduce(0) { mask.bands[$1] ? $0 + b.bandInk[j * bands + $1] : $0 }
            columns = mask.columnCount
        }
        let allowed = max(inkA, inkB) / Stitcher.nearShare
        let budget = Stitcher.nearMean * columns * 3
        let colours = current.pixels.withUnsafeBufferPointer { pa in
            last.pixels.withUnsafeBufferPointer { pb in
                let ai = i * rowBytes, bj = j * rowBytes
                var far = 0, total = 0
                for range in mask.ranges {
                    var k = range.lowerBound * 4
                    while k < range.upperBound * 4 {
                        for c in 0..<3 {
                            let diff = abs(Int(pa[ai + k + c]) - Int(pb[bj + k + c]))
                            total += diff
                            if diff > Stitcher.nearDifference {
                                far += 1
                                if far > allowed { return false }
                            }
                        }
                        if total > budget { return false }
                        k += 4
                    }
                }
                return true
            }
        }
        return colours || sameShape(i, j, mask)
    }

    /// Whether the rows have the same detail, judged by the grey steps between neighbouring pixels:
    /// content whose colour depends on where it is on screen (Messages shades its bubbles by
    /// position) keeps its shape as it scrolls. A row with no detail never matches this way.
    func sameShape(_ i: Int, _ j: Int, _ mask: BandMask) -> Bool {
        let ga = currentF.grey, gb = lastF.grey
        let ai = i * width, bj = j * width
        var total = 0, far = 0, detail = 0
        for range in mask.ranges {
            for x in max(range.lowerBound, 1) ..< range.upperBound {
                let sa = Int(ga[ai + x]) - Int(ga[ai + x - 1]), sb = Int(gb[bj + x]) - Int(gb[bj + x - 1])
                let diff = abs(sa - sb)
                total += diff
                if diff > Stitcher.stepDifference { far += 1 }
                if abs(sa) > Stitcher.stepDifference || abs(sb) > Stitcher.stepDifference { detail += 1 }
            }
        }
        return detail > 0 && total <= Stitcher.nearMean * mask.columnCount && far * Stitcher.stepShare <= detail
    }

    /// Whether the row didn't change from the reference, in the mask's columns.
    func isUnchanged(_ y: Int, _ mask: BandMask) -> Bool {
        if mask.isFull || rowUnchanged[y] { return rowUnchanged[y] }
        for b in 0..<bands where mask.bands[b] && !bandUnchanged[y * bands + b] { return false }
        return true
    }

    /// Whether the row is one colour in the mask's columns, in this frame or the reference.
    func isUniform(_ y: Int, _ mask: BandMask, inLast: Bool) -> Bool {
        let f = inLast ? lastF : currentF
        if mask.isFull { return f.uniform[y] }
        for b in 0..<bands where mask.bands[b] && !f.bandUniform[y * bands + b] { return false }
        return true
    }

    /// The offset most bands agree on, or nil. Each band correlates its edge profile with the
    /// reference's where rows changed; a good enough best offset is a vote, and a
    /// majority of the votes wins (0: the change was in place).
    func bandConsensus(_ content: Range<Int>) -> Int? {
        var votes: [Int: Int] = [:]
        var voters = 0
        for b in 0..<bands {
            guard let (d, score) = bandOffset(b, content), score >= Stitcher.minCorrelation else { continue }
            votes[d, default: 0] += 1
            voters += 1
        }
        // Votes a row or two apart count together: apps draw columns a frame apart, so some bands
        // can trail the rest by a little. The offset with the most exact votes in the winning
        // cluster is the one tried first (the placement also tries either side).
        func support(_ d: Int) -> Int { votes.reduce(0) { abs($1.key - d) <= Stitcher.voteTolerance ? $0 + $1.value : $0 } }
        guard let best = votes.max(by: { a, b in
            let sa = support(a.key), sb = support(b.key)
            if sa != sb { return sa < sb }
            if a.value != b.value { return a.value < b.value }
            return abs(a.key) > abs(b.key)
        }), support(best.key) * 2 > voters else { return nil }
        return best.key
    }

    /// The band's best offset and its correlation: coarse (4-row sums) over every offset, then
    /// row by row around the three best coarse peaks.
    func bandOffset(_ b: Int, _ content: Range<Int>) -> (Int, Double)? {
        let a = currentF.signal[b], r = lastF.signal[b]
        let n = content.count
        let changed = content.map { !bandUnchanged[$0 * bands + b] }
        let blank = content.map { bandUnchanged[$0 * bands + b] && currentF.bandUniform[$0 * bands + b] }
        let minPairs = max(16, n / 10)
        // An offset must leave a fifth of the rows overlapping: past that, a few chance pairs
        // correlate as well as the real thing.
        let minOverlap = n / Stitcher.minOverlapFraction
        guard changed.contains(true) else { return nil }
        let x = content.map { a[$0] }, y = content.map { r[$0] }
        let k = n >= 256 ? 4 : 1
        var candidates: [Int]
        if k == 1 {
            candidates = Array((1 - n) ..< n)
        } else {
            let m = n / k
            var cx = [Double](repeating: 0, count: m), cy = cx
            var cChanged = [Bool](repeating: false, count: m), cBlank = [Bool](repeating: true, count: m)
            for g in 0..<m {
                for t in 0..<k {
                    cx[g] += x[g * k + t]; cy[g] += y[g * k + t]
                    if changed[g * k + t] { cChanged[g] = true }
                    if !blank[g * k + t] { cBlank[g] = false }
                }
            }
            let minCoarse = max(4, minPairs / k)
            var scored: [(d: Int, s: Double)] = []
            for d in -(m - 1) ..< m {
                guard m - abs(d) >= minOverlap / k else { continue }
                if let s = Self.correlation(cx, cy, cChanged, cBlank, d, minPairs: minCoarse) { scored.append((d, s)) }
            }
            // Local maxima, best first.
            let byD = Dictionary(uniqueKeysWithValues: scored.map { ($0.d, $0.s) })
            let peaks = scored.filter { p in (byD[p.d - 1] ?? -2) <= p.s && (byD[p.d + 1] ?? -2) <= p.s }
                .sorted { $0.s > $1.s }.prefix(3).map { $0.d * k }
            candidates = peaks.flatMap { p in ((p - k) ... (p + k)).filter { abs($0) < n } }
        }
        var best: (Int, Double)?
        for d in candidates where n - abs(d) >= minOverlap {
            guard let s = Self.correlation(x, y, changed, blank, d, minPairs: minPairs) else { continue }
            if best == nil || s > best!.1 || (s == best!.1 && abs(d) < abs(best!.0)) { best = (d, s) }
        }
        return best
    }

    /// Zero-normalised correlation of x[i] with y[i + d] over the pairs that say something: where
    /// either row changed, and (once the content has moved) where both are blank and stayed so.
    /// Rows with detail that stayed put on both sides (chrome) say nothing, and at no movement
    /// nor do blank ones: a flat composer would match itself perfectly.
    static func correlation(_ x: [Double], _ y: [Double], _ changed: [Bool], _ blank: [Bool], _ d: Int,
                            minPairs: Int) -> Double? {
        let n = x.count
        let lo = max(0, -d), hi = min(n, n - d)
        guard hi - lo >= minPairs else { return nil }
        let blanks = d != 0
        var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0, count = 0
        x.withUnsafeBufferPointer { x in
            y.withUnsafeBufferPointer { y in
                changed.withUnsafeBufferPointer { c in
                    blank.withUnsafeBufferPointer { e in
                        for i in lo..<hi where c[i] || c[i + d] || (blanks && e[i] && e[i + d]) {
                            let p = x[i], q = y[i + d]
                            sa += p; sb += q; saa += p * p; sbb += q * q; sab += p * q
                            count += 1
                        }
                    }
                }
            }
        }
        guard count >= minPairs else { return nil }
        let c = Double(count)
        let va = saa - sa * sa / c, vb = sbb - sb * sb / c
        guard va > 1e-6 * c, vb > 1e-6 * c else { return nil }
        return (sab - sa * sb / c) / (va * vb).squareRoot()
    }

    /// The bands whose rows line up at offset `d`, or nil when they're under half the bands that
    /// have anything to say: a frame is placed by what most of it does. Rows that didn't change
    /// anywhere (chrome), rows one colour in the band on both sides, and band rows that didn't
    /// change on either side (something that stays put while the rest scrolls) say nothing. A band
    /// that says nothing is kept if it's blank; one with things that stay put is left out.
    func mask(for d: Int, _ content: Range<Int>) -> BandMask? {
        var keep = [Bool](repeating: true, count: bands)
        var speaking = 0, agreeing = 0
        for b in 0..<bands {
            var agree = 0, disagree = 0, still = 0
            for i in content where content.contains(i + d) && !rowUnchanged[i] && !rowUnchanged[i + d] {
                if currentF.bandUniform[i * bands + b] && lastF.bandUniform[(i + d) * bands + b] { continue }
                let matches = same(i, i + d, singleMasks[b])
                // Unchanged on both sides yet not matching at the offset: it stayed put. (After a
                // small move, text that moved can look unchanged too, but it matches.)
                if !matches, bandUnchanged[i * bands + b] && bandUnchanged[(i + d) * bands + b] { still += 1; continue }
                if matches { agree += 1 } else { disagree += 1 }
            }
            // Detail that stayed put while the rest moved can't be compared row by row: leave the
            // band out, without it counting against the offset (a fixed sidebar mustn't veto it).
            guard agree + disagree > 0, still * Stitcher.stillShare <= agree + disagree + still else {
                keep[b] = still == 0
                continue
            }
            speaking += 1
            if Double(agree) >= Stitcher.minOverlapAgreement * Double(agree + disagree) { agreeing += 1 } else { keep[b] = false }
        }
        guard agreeing * 2 >= speaking, agreeing > 0 || speaking == 0 else { return nil }
        return keep.allSatisfy { $0 } ? fullMask : BandMask(keep, columns: bandColumns, leavesOutContent: true)
    }
}
