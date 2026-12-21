import Foundation

/// Where a frame goes: its offset from the reference and its chrome (the rows at each end not
/// shown to move with the content), checked across the whole overlap; and whether it looks half
/// drawn. Made for one frame by `Stitcher.place`, over that frame's `BandMatcher`.
struct ChromeMeasure {
    let matcher: BandMatcher
    let frameHeight: Int
    /// The last move's chrome, which limits which rows vote on the next one.
    let lastChrome: (header: Int, footer: Int)?

    /// How far the content moved up (negative: down) and the chrome, or nil when the frame can't be
    /// placed. The bands' offset is tried first, then the offsets identical rows vote for; each must
    /// agree with the reference across the whole overlap, so one repeated element can't place it.
    func placement(_ consensus: Int?, _ content: Range<Int>) -> (Int, (header: Int, footer: Int), BandMask)? {
        let h = frameHeight
        let features = matcher.currentF, ref = matcher.lastF
        func check(_ d: Int) -> (Int, (header: Int, footer: Int), BandMask)? {
            guard let mask = matcher.mask(for: d, content) else { return nil }
            let found = measureChrome(d, mask)
            guard found.header + found.footer + abs(d) < h else { return nil }
            // Checked over everything shown to be out of step, not the generous chrome, so a
            // repeated element can't slip through on a few rows.
            let strict = strictChrome(d, mask)
            return overlapAgrees(d, strict, mask) ? (d, found, mask) : nil
        }
        // The bands can be a row or two out (correlation peaks are broad): try either side too.
        if let consensus {
            let near = (1 ... Stitcher.voteTolerance).flatMap { [consensus + $0, consensus - $0] }
            for d in [consensus] + near where d != 0 {
                if let placed = check(d) { return placed }
            }
        }

        var positions: [UInt64: [Int]] = [:]
        for (j, hash) in ref.hashes.enumerated() { positions[hash, default: []].append(j) }
        // Once the chrome is known, only content counts: a row that lands in the header or the
        // footer can never match, and counting it would drown a long move's real votes.
        var eligible: [Int] = []
        var votes: [Int: Int] = [:]
        for i in content where !matcher.rowUnchanged[i] && !features.uniform[i] {
            guard let found = positions[features.hashes[i]] else {
                eligible.append(i)
                continue
            }
            guard found.count <= Stitcher.maxRepeats else { continue }
            eligible.append(i)
            for j in found where j != i && content.contains(j) { votes[j - i, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }
        for (d, count) in ranked where count >= Stitcher.minVotes && abs(d - (consensus ?? .max / 2)) > Stitcher.voteTolerance {
            // A row that lands on one that didn't change in place (chrome, before the first move has
            // measured it) could never match: it's no evidence against this offset.
            let candidates = eligible.lazy.filter { content.contains($0 + d) && !matcher.rowUnchanged[$0 + d] }.count
            guard Double(count) >= Stitcher.minAgreement * Double(max(candidates, 1)) else { continue }
            if let placed = check(d) { return placed }
        }
        return nil
    }

    /// Whether the frame looks half drawn: apps redraw a scrolling view in pieces, so part of it
    /// can still show the reference while the rest has moved by `d`. Of the rows that were content
    /// last time and have detail, too many haven't changed and don't match at the offset. Rows
    /// exactly like the next one (blank lines in a box) are left out: they'd stay put anyway.
    /// Needs the last move's chrome, so it can tell those rows from the chrome.
    func halfDrawn(_ d: Int, _ mask: BandMask, _ content: Range<Int>) -> Bool {
        guard d != 0, lastChrome != nil else { return false }
        let hashes = matcher.currentF.hashes
        var stale = 0, detailed = 0
        for y in content where y + 1 < frameHeight && hashes[y] != hashes[y + 1] && !matcher.isUniform(y, mask, inLast: false) {
            detailed += 1
            if matcher.isUnchanged(y, mask), !(content.contains(y + d) && matcher.same(y, y + d, mask)) { stale += 1 }
        }
        return Double(stale) > Stitcher.staleShare * Double(max(detailed, 1))
    }

    /// The rows at the top and bottom not shown to move with the content. Screen row y is content
    /// only on evidence: it has detail, it changed, and it matches the other frame at offset `d`.
    /// Solid rows and rows that didn't change are no evidence, so padding the colour of the page
    /// counts as chrome: erring tall is safe (see the type's notes), erring short is not.
    func measureChrome(_ d: Int, _ mask: BandMask) -> (header: Int, footer: Int) {
        let h = frameHeight
        func isContent(_ y: Int) -> Bool {
            guard !matcher.isUnchanged(y, mask) else { return false }
            // This frame's row y shows up at y + d in the last one, or the last one's row y at y - d here.
            if (0..<h).contains(y + d), !matcher.isUniform(y, mask, inLast: false), matcher.same(y, y + d, mask) { return true }
            if (0..<h).contains(y - d), !matcher.isUniform(y, mask, inLast: true), matcher.same(y - d, y, mask) { return true }
            return false
        }
        var header = 0
        while header < h, !isContent(header) { header += 1 }
        var footer = 0
        while footer < h - header, !isContent(h - 1 - footer) { footer += 1 }
        return (header, footer)
    }

    /// Only the rows at each end shown to be out of step with the content: pairs that should match at
    /// offset `d` but don't, counted in from each end. A tight bound, for checking a placement.
    func strictChrome(_ d: Int, _ mask: BandMask) -> (header: Int, footer: Int) {
        let h = frameHeight
        var header = 0
        var i = max(0, -d)
        while i < h, i + d < h, !matcher.same(i, i + d, mask) { header += 1; i += 1 }
        var footer = 0
        i = min(h, h - d) - 1
        while i >= 0, i + d >= 0, !matcher.same(i, i + d, mask) { footer += 1; i -= 1 }
        return (header, footer)
    }

    /// Whether the frame, shifted by `d`, matches the reference wherever either has something in
    /// it, inside the content (between the chrome) and leaving out rows that didn't change.
    func overlapAgrees(_ d: Int, _ chrome: (header: Int, footer: Int), _ mask: BandMask) -> Bool {
        let h = frameHeight
        let content = chrome.header ..< (h - chrome.footer)
        var agree = 0, disagree = 0
        // A row that didn't change in place (on either side) is chrome or still content: it can't
        // vouch for an offset or against it. A solid composer is the usual case.
        for i in content where content.contains(i + d) && !matcher.isUnchanged(i, mask) && !matcher.isUnchanged(i + d, mask)
            && (!matcher.isUniform(i, mask, inLast: false) || !matcher.isUniform(i + d, mask, inLast: true)) {
            if matcher.same(i, i + d, mask) { agree += 1 } else { disagree += 1 }
        }
        return agree >= Stitcher.minVotes && Double(agree) >= Stitcher.minOverlapAgreement * Double(agree + disagree)
    }
}
