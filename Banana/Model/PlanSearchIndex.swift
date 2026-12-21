import Foundation

struct PlanSearchIndex: Sendable {
    private let starts: [Date]
    private let isSortedByStart: Bool
    private let tokens: [String]
    private let titlePostingOffsets: [Int]
    private let titlePostingData: [Int32]
    private let detailPostingOffsets: [Int]
    private let detailPostingData: [Int32]

    var count: Int { starts.count }
    var uniqueTokenCount: Int { tokens.count }

    var indexPayloadBytes: Int {
        starts.capacity * MemoryLayout<Date>.stride
            + tokens.capacity * MemoryLayout<String>.stride
            + tokens.reduce(0) { $0 + $1.utf8.count }
            + (titlePostingOffsets.capacity + detailPostingOffsets.capacity) * MemoryLayout<Int>.stride
            + (titlePostingData.capacity + detailPostingData.capacity) * MemoryLayout<Int32>.stride
    }

    init() {
        starts = []
        isSortedByStart = true
        tokens = []
        titlePostingOffsets = [0]
        titlePostingData = []
        detailPostingOffsets = [0]
        detailPostingData = []
    }

    init<Rows: Collection>(
        _ rows: Rows,
        start: (Rows.Element) -> Date,
        title: (Rows.Element) -> String,
        address: (Rows.Element) -> String?,
        searchDetails: (Rows.Element) -> String?,
        isAvailabilityOnly: (Rows.Element) -> Bool
    ) {
        let total = rows.count
        precondition(total <= Int(Int32.max))
        var rowStarts: [Date] = []
        rowStarts.reserveCapacity(total)
        var sortedByStart = true
        var previousStart: Date?

        var titleBuckets: [String: [Int32]] = [:]
        var detailBuckets: [String: [Int32]] = [:]
        var seenTitle = Set<String>()
        var seenDetail = Set<String>()

        var offset: Int32 = 0
        for row in rows {
            let rowStart = start(row)
            if let previousStart, rowStart < previousStart {
                sortedByStart = false
            }
            previousStart = rowStart
            rowStarts.append(rowStart)

            seenTitle.removeAll(keepingCapacity: true)
            Self.forEachFoldedWord(in: title(row)) { token in
                if seenTitle.insert(token).inserted {
                    titleBuckets[token, default: []].append(offset)
                }
            }

            if !isAvailabilityOnly(row) {
                seenDetail.removeAll(keepingCapacity: true)
                if let addressText = address(row), !addressText.isEmpty {
                    Self.forEachFoldedWord(in: addressText) { token in
                        if !seenTitle.contains(token), seenDetail.insert(token).inserted {
                            detailBuckets[token, default: []].append(offset)
                        }
                    }
                }
                if let detailsText = searchDetails(row), !detailsText.isEmpty {
                    Self.forEachFoldedWord(in: detailsText) { token in
                        if !seenTitle.contains(token), seenDetail.insert(token).inserted {
                            detailBuckets[token, default: []].append(offset)
                        }
                    }
                }
            }
            offset &+= 1
        }

        var allTokens = Set<String>(minimumCapacity: titleBuckets.count + detailBuckets.count)
        for key in titleBuckets.keys { allTokens.insert(key) }
        for key in detailBuckets.keys { allTokens.insert(key) }
        let sortedTokens = allTokens.sorted()

        var titleOffsets: [Int] = []
        titleOffsets.reserveCapacity(sortedTokens.count + 1)
        titleOffsets.append(0)
        var titleData: [Int32] = []
        titleData.reserveCapacity(titleBuckets.values.reduce(0) { $0 + $1.count })

        var detailOffsets: [Int] = []
        detailOffsets.reserveCapacity(sortedTokens.count + 1)
        detailOffsets.append(0)
        var detailData: [Int32] = []
        detailData.reserveCapacity(detailBuckets.values.reduce(0) { $0 + $1.count })

        for token in sortedTokens {
            if let list = titleBuckets[token] {
                titleData.append(contentsOf: list)
            }
            titleOffsets.append(titleData.count)
            if let list = detailBuckets[token] {
                detailData.append(contentsOf: list)
            }
            detailOffsets.append(detailData.count)
        }

        starts = rowStarts
        isSortedByStart = sortedByStart
        tokens = sortedTokens
        titlePostingOffsets = titleOffsets
        titlePostingData = titleData
        detailPostingOffsets = detailOffsets
        detailPostingData = detailData
    }

    func select<Row>(_ query: String, in rows: [Row], limit: Int, now: Date, calendar: Calendar = .current) -> [Row] {
        matchingOffsets(for: query, limit: limit, now: now, calendar: calendar).map { rows[$0] }
    }

    func matchingOffsets(for query: String, limit: Int, now: Date, calendar: Calendar = .current) -> [Int] {
        guard limit > 0, !starts.isEmpty else { return [] }
        let wanted = Self.uniqueQueryWords(query)
        guard !wanted.isEmpty else { return [] }
        if Task.isCancelled { return [] }

        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(wanted.count)
        for word in wanted {
            let range = prefixRange(for: word)
            if range.isEmpty { return [] }
            ranges.append(range)
        }

        let today = calendar.startOfDay(for: now)
        let titleHits = selectTier(
            ranges: ranges,
            includeDetails: false,
            excluding: [],
            limit: limit,
            today: today
        )
        if Task.isCancelled { return [] }
        if titleHits.count == limit {
            return titleHits.map(Int.init)
        }

        let remainingLimit = limit - titleHits.count
        let excluded = titleHits.isEmpty ? Set<Int32>() : Set(titleHits)
        let detailHits = selectTier(
            ranges: ranges,
            includeDetails: true,
            excluding: excluded,
            limit: remainingLimit,
            today: today
        )
        if Task.isCancelled { return [] }

        var combined: [Int] = []
        combined.reserveCapacity(titleHits.count + detailHits.count)
        for offset in titleHits { combined.append(Int(offset)) }
        for offset in detailHits { combined.append(Int(offset)) }
        return combined
    }

    private func selectTier(
        ranges: [Range<Int>],
        includeDetails: Bool,
        excluding: Set<Int32>,
        limit: Int,
        today: Date
    ) -> [Int32] {
        if Task.isCancelled { return [] }
        var counts: [(index: Int, count: Int)] = []
        counts.reserveCapacity(ranges.count)
        for i in ranges.indices {
            let range = ranges[i]
            let count = postingCount(in: range, includeDetails: includeDetails)
            if count == 0 { return [] }
            counts.append((i, count))
        }

        if counts.count == 1 {
            let range = ranges[0]
            if let slice = singleSortedSlice(in: range, includeDetails: includeDetails) {
                return selectTopK(from: slice, excluding: excluding, limit: limit, today: today)
            }
            guard let candidates = sortedUniquePostings(in: range, includeDetails: includeDetails) else {
                return []
            }
            return selectTopK(from: candidates[...], excluding: excluding, limit: limit, today: today)
        }

        counts.sort { $0.count < $1.count }
        let firstRange = ranges[counts[0].index]
        var candidates: [Int32]
        if let slice = singleSortedSlice(in: firstRange, includeDetails: includeDetails) {
            candidates = Array(slice)
        } else if let built = sortedUniquePostings(in: firstRange, includeDetails: includeDetails) {
            candidates = built
        } else {
            return []
        }

        for step in 1..<counts.count {
            if Task.isCancelled { return [] }
            if candidates.isEmpty { return [] }
            let range = ranges[counts[step].index]
            if let slice = singleSortedSlice(in: range, includeDetails: includeDetails) {
                candidates = intersectSorted(candidates, slice)
            } else if let other = sortedUniquePostings(in: range, includeDetails: includeDetails) {
                candidates = intersectSorted(candidates, other[...])
            } else {
                return []
            }
        }

        if candidates.isEmpty || Task.isCancelled { return [] }
        return selectTopK(from: candidates[...], excluding: excluding, limit: limit, today: today)
    }

    private func postingCount(in range: Range<Int>, includeDetails: Bool) -> Int {
        let titleCount = titlePostingOffsets[range.upperBound] - titlePostingOffsets[range.lowerBound]
        if !includeDetails { return titleCount }
        return titleCount + (detailPostingOffsets[range.upperBound] - detailPostingOffsets[range.lowerBound])
    }

    private func singleSortedSlice(in range: Range<Int>, includeDetails: Bool) -> ArraySlice<Int32>? {
        let titleStart = titlePostingOffsets[range.lowerBound]
        let titleEnd = titlePostingOffsets[range.upperBound]
        if !includeDetails {
            guard range.count == 1 else {
                var nonEmptyToken: Int?
                for token in range {
                    if titlePostingOffsets[token + 1] > titlePostingOffsets[token] {
                        if nonEmptyToken != nil { return nil }
                        nonEmptyToken = token
                    }
                }
                guard let token = nonEmptyToken else { return titlePostingData[0..<0] }
                return titlePostingData[titlePostingOffsets[token]..<titlePostingOffsets[token + 1]]
            }
            return titlePostingData[titleStart..<titleEnd]
        }

        let detailStart = detailPostingOffsets[range.lowerBound]
        let detailEnd = detailPostingOffsets[range.upperBound]
        if detailStart == detailEnd {
            return singleSortedSlice(in: range, includeDetails: false)
        }
        if titleStart == titleEnd {
            if range.count == 1 {
                return detailPostingData[detailStart..<detailEnd]
            }
            var nonEmptyToken: Int?
            for token in range {
                if detailPostingOffsets[token + 1] > detailPostingOffsets[token] {
                    if nonEmptyToken != nil { return nil }
                    nonEmptyToken = token
                }
            }
            guard let token = nonEmptyToken else { return detailPostingData[0..<0] }
            return detailPostingData[detailPostingOffsets[token]..<detailPostingOffsets[token + 1]]
        }
        return nil
    }

    private func sortedUniquePostings(in range: Range<Int>, includeDetails: Bool) -> [Int32]? {
        if Task.isCancelled { return nil }
        let titleSlice = titlePostingData[titlePostingOffsets[range.lowerBound]..<titlePostingOffsets[range.upperBound]]
        var merged: [Int32] = []
        if includeDetails {
            let detailSlice = detailPostingData[detailPostingOffsets[range.lowerBound]..<detailPostingOffsets[range.upperBound]]
            merged.reserveCapacity(titleSlice.count + detailSlice.count)
            merged.append(contentsOf: titleSlice)
            merged.append(contentsOf: detailSlice)
        } else {
            merged.reserveCapacity(titleSlice.count)
            merged.append(contentsOf: titleSlice)
        }
        if Task.isCancelled { return nil }
        guard merged.count > 1 else { return merged }
        merged.sort()
        var write = 1
        for read in 1..<merged.count {
            if merged[read] != merged[write - 1] {
                merged[write] = merged[read]
                write += 1
            }
        }
        merged.removeSubrange(write..<merged.count)
        return merged
    }

    private func intersectSorted(_ lhs: [Int32], _ rhs: ArraySlice<Int32>) -> [Int32] {
        guard !lhs.isEmpty, !rhs.isEmpty else { return [] }
        if lhs.count * 8 < rhs.count {
            var result: [Int32] = []
            result.reserveCapacity(lhs.count)
            var searchStart = rhs.startIndex
            for target in lhs {
                if Task.isCancelled { return [] }
                var low = searchStart
                var high = rhs.endIndex
                while low < high {
                    let mid = low + (high - low) / 2
                    if rhs[mid] < target {
                        low = mid + 1
                    } else {
                        high = mid
                    }
                }
                if low < rhs.endIndex && rhs[low] == target {
                    result.append(target)
                    searchStart = low + 1
                } else {
                    searchStart = low
                }
                if searchStart == rhs.endIndex { break }
            }
            return result
        }

        var result: [Int32] = []
        result.reserveCapacity(min(lhs.count, rhs.count))
        var i = lhs.startIndex
        var j = rhs.startIndex
        while i < lhs.endIndex && j < rhs.endIndex {
            let a = lhs[i]
            let b = rhs[j]
            if a == b {
                result.append(a)
                i += 1
                j += 1
            } else if a < b {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }

    private func selectTopK(
        from candidates: ArraySlice<Int32>,
        excluding: Set<Int32>,
        limit: Int,
        today: Date
    ) -> [Int32] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        if isSortedByStart {
            return selectTopKFromSorted(candidates, excluding: excluding, limit: limit, today: today)
        }
        return selectTopKHeap(candidates, excluding: excluding, limit: limit, today: today)
    }

    private func selectTopKFromSorted(
        _ candidates: ArraySlice<Int32>,
        excluding: Set<Int32>,
        limit: Int,
        today: Date
    ) -> [Int32] {
        var low = candidates.startIndex
        var high = candidates.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if starts[Int(candidates[mid])] < today {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let split = low

        var result: [Int32] = []
        result.reserveCapacity(min(limit, candidates.count))

        var index = split
        while index < candidates.endIndex && result.count < limit {
            let offset = candidates[index]
            if excluding.isEmpty || !excluding.contains(offset) {
                result.append(offset)
            }
            index += 1
        }

        var cursor = split
        while cursor > candidates.startIndex && result.count < limit {
            let targetStart = starts[Int(candidates[cursor - 1])]
            var runStart = cursor - 1
            while runStart > candidates.startIndex && starts[Int(candidates[runStart - 1])] == targetStart {
                runStart -= 1
            }
            var item = runStart
            while item < cursor && result.count < limit {
                let offset = candidates[item]
                if excluding.isEmpty || !excluding.contains(offset) {
                    result.append(offset)
                }
                item += 1
            }
            cursor = runStart
        }

        return result
    }

    private func selectTopKHeap(
        _ candidates: ArraySlice<Int32>,
        excluding: Set<Int32>,
        limit: Int,
        today: Date
    ) -> [Int32] {
        var heap: [Int32] = []
        heap.reserveCapacity(min(limit, candidates.count))

        func isWorse(_ a: Int32, than b: Int32) -> Bool {
            comesBefore(b, a, today: today)
        }

        func siftUp(_ index: Int) {
            var child = index
            while child > 0 {
                let parent = (child - 1) / 2
                if isWorse(heap[child], than: heap[parent]) {
                    heap.swapAt(child, parent)
                    child = parent
                } else {
                    break
                }
            }
        }

        func siftDown(_ index: Int) {
            var parent = index
            let count = heap.count
            while true {
                let left = parent * 2 + 1
                guard left < count else { break }
                let right = left + 1
                var worst = left
                if right < count && isWorse(heap[right], than: heap[left]) {
                    worst = right
                }
                if isWorse(heap[worst], than: heap[parent]) {
                    heap.swapAt(parent, worst)
                    parent = worst
                } else {
                    break
                }
            }
        }

        for offset in candidates {
            if Task.isCancelled { return [] }
            if !excluding.isEmpty && excluding.contains(offset) { continue }
            if heap.count < limit {
                heap.append(offset)
                siftUp(heap.count - 1)
            } else if comesBefore(offset, heap[0], today: today) {
                heap[0] = offset
                siftDown(0)
            }
        }

        heap.sort { comesBefore($0, $1, today: today) }
        return heap
    }

    private func comesBefore(_ lhs: Int32, _ rhs: Int32, today: Date) -> Bool {
        let lhsStart = starts[Int(lhs)]
        let rhsStart = starts[Int(rhs)]
        let lhsUpcoming = lhsStart >= today
        let rhsUpcoming = rhsStart >= today
        if lhsUpcoming != rhsUpcoming { return lhsUpcoming }
        if lhsStart != rhsStart {
            return lhsUpcoming ? lhsStart < rhsStart : lhsStart > rhsStart
        }
        return lhs < rhs
    }

    private func prefixRange(for word: String) -> Range<Int> {
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = low + (high - low) / 2
            if tokens[mid] < word {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < tokens.count, tokens[low].hasPrefix(word) else { return low..<low }
        var upperLow = low + 1
        var upperHigh = tokens.count
        while upperLow < upperHigh {
            let mid = upperLow + (upperHigh - upperLow) / 2
            if tokens[mid].hasPrefix(word) {
                upperLow = mid + 1
            } else {
                upperHigh = mid
            }
        }
        return low..<upperLow
    }

    private static func uniqueQueryWords(_ query: String) -> [String] {
        let words = ShellSearchRules.words(query)
        guard words.count > 1 else { return words }
        var seen = Set<String>(minimumCapacity: words.count)
        var unique: [String] = []
        unique.reserveCapacity(words.count)
        for word in words where seen.insert(word).inserted {
            unique.append(word)
        }
        return unique
    }

    static func forEachFoldedWord(in text: String, _ visit: (String) -> Void) {
        let bytes = text.utf8
        guard bytes.allSatisfy({ $0 < 128 }) else {
            for word in ShellSearchRules.words(text) {
                visit(word)
            }
            return
        }
        var buffer: [UInt8] = []
        buffer.reserveCapacity(32)
        for byte in bytes {
            if (97...122).contains(byte) || (48...57).contains(byte) {
                buffer.append(byte)
            } else if (65...90).contains(byte) {
                buffer.append(byte | 32)
            } else if !buffer.isEmpty {
                visit(String(decoding: buffer, as: UTF8.self))
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty {
            visit(String(decoding: buffer, as: UTF8.self))
        }
    }
}
