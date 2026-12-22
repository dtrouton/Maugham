import Foundation

/// Many sequences looked for in one pass over a text (Aho and Corasick), so
/// the cost is the text plus the sequences and never their product.
struct PhraseMatcher<Element: Hashable> {
    private var next: [[Element: Int]] = [[:]]
    private var fail: [Int] = [0]
    /// The nodes, nearest the root first.
    private var order: [Int] = []
    /// Where each phrase ends, in the order given.
    private(set) var ends: [Int] = []

    init(_ phrases: [[Element]]) {
        for phrase in phrases {
            var node = 0
            for element in phrase {
                if let child = next[node][element] {
                    node = child
                } else {
                    next.append([:])
                    fail.append(0)
                    next[node][element] = next.count - 1
                    node = next.count - 1
                }
            }
            ends.append(node)
        }
        var queue = Array(next[0].values)
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            for (element, child) in next[node] {
                var steps = 0
                fail[child] = step(fail[node], element, &steps)
                queue.append(child)
            }
        }
        order = queue
    }

    private func step(_ from: Int, _ element: Element, _ steps: inout Int) -> Int {
        var node = from
        while true {
            steps += 1
            if let child = next[node][element] { return child }
            if node == 0 { return 0 }
            node = fail[node]
        }
    }

    /// Whether each phrase is anywhere in `text`, and the steps that took.
    func found(in text: some Sequence<Element>) -> (found: [Bool], steps: Int) {
        var reached = Array(repeating: false, count: next.count)
        var node = 0, steps = 0
        for element in text {
            node = step(node, element, &steps)
            reached[node] = true
        }
        for node in order.reversed() where reached[node] { reached[fail[node]] = true }
        return (ends.map { reached[$0] }, steps)
    }
}
