import Foundation

package extension Array {
    /// `Array.prototype.sort(comparator)` as JavaScriptCore runs it (WebKit `StableSort`, 2025): binary insertion
    /// sort below 8 elements, else Powersort over non-descending runs, each run under 8 elements extended to
    /// 64 (or the rest) by binary insertion. `isLess` stands for `comparator(a, b) < 0`.
    ///
    /// For a comparator that orders the elements consistently this is the stable ascending order. One that
    /// is not (a NaN among numbers compared by subtraction) gives this version's order; other versions of
    /// the engine place such elements elsewhere.
    ///
    /// Bounded for any input: every loop runs over indices of the array.
    func javaScriptSorted(by isLess: (Element, Element) -> Bool) -> [Element] {
        withoutActuallyEscaping(isLess) { isLess in
            var sorter = JavaScriptSorter(elements: self, isLess: isLess)
            sorter.sort()
            return sorter.elements
        }
    }
}

private struct JavaScriptSorter<Element> {
    var elements: [Element]
    let isLess: (Element, Element) -> Bool

    /// A run: first and last index, both included.
    private struct Run {
        var begin: Int
        var end: Int
    }

    mutating func sort() {
        let count = elements.count
        if count < 2 { return }
        if count < 8 {
            insert(begin: 0, size: count, sorted: 0)
            return
        }
        var stack: [(run: Run, power: Int)] = []
        var current = run(from: 0)
        while current.end + 1 < count {
            let next = run(from: current.end + 1)
            let power = Self.power(left: current.begin, middle: next.begin, right: next.end, count: count)
            while let top = stack.last, top.power > power {
                stack.removeLast()
                merge(top.run, current)
                current = Run(begin: top.run.begin, end: current.end)
            }
            stack.append((current, power))
            current = next
        }
        while let top = stack.popLast() {
            merge(top.run, current)
            current = Run(begin: top.run.begin, end: current.end)
        }
    }

    /// Binary insertion of `begin + sorted + 1 ..< begin + size` into the sorted `begin ... begin + sorted`.
    private mutating func insert(begin: Int, size: Int, sorted: Int) {
        var index = sorted + 1
        while index < size {
            let value = elements[begin + index]
            var low = 0
            var high = index
            while low < high {
                let middle = (low + high) / 2
                if !isLess(value, elements[begin + middle]) {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            var position = index
            while position > low {
                elements[begin + position] = elements[begin + position - 1]
                position -= 1
            }
            elements[begin + low] = value
            index += 1
        }
    }

    /// The non-descending run from `begin`, a short one extended to 64 elements (or the rest) first.
    private mutating func run(from begin: Int) -> Run {
        let count = elements.count
        var end = begin
        while end + 1 < count, !isLess(elements[end + 1], elements[end]) {
            end += 1
        }
        if end - begin < 8 {
            let size = Swift.min(64, count - begin)
            insert(begin: begin, size: size, sorted: end - begin)
            end = begin + size - 1
        }
        while end + 1 < count, !isLess(elements[end + 1], elements[end]) {
            end += 1
        }
        return Run(begin: begin, end: end)
    }

    /// Merges two adjacent runs; of equal elements the left run's come first.
    private mutating func merge(_ left: Run, _ right: Run) {
        let source = Array(elements[left.begin ... right.end])
        let offset = left.begin
        var leftIndex = left.begin
        var rightIndex = right.begin
        for destination in left.begin ... right.end {
            if rightIndex <= right.end {
                if leftIndex > left.end || isLess(source[rightIndex - offset], source[leftIndex - offset]) {
                    elements[destination] = source[rightIndex - offset]
                    rightIndex += 1
                    continue
                }
            }
            elements[destination] = source[leftIndex - offset]
            leftIndex += 1
        }
    }

    /// Powersort's node power of the boundary between the run `left ..< middle` and `middle ... right`.
    private static func power(left: Int, middle: Int, right: Int, count: Int) -> Int {
        let leftSize = middle - left
        let rightSize = right - middle + 1
        // (x << 62) / count; x < 2 count, so the quotient is below 2^63
        func scaled(_ x: Int) -> UInt64 {
            let value = UInt64(x)
            return UInt64(count).dividingFullWidth((high: value >> 2, low: (value & 3) << 62)).quotient
        }
        let a = scaled(left * 2 + leftSize)
        let b = scaled(middle * 2 + rightSize)
        return (a ^ b).leadingZeroBitCount
    }
}
