import Foundation

// All offsets are UTF-16 offsets at valid character boundaries. A move names
// its destination in the document BEFORE removal. A plain paste is an insert.
enum Edit: Codable, Equatable {
    case replace(Range<Int>, String)
    case move(Range<Int>, to: Int)

    /// AppKit may include untouched context in one storage callback. Only
    /// narrow it inside the observed occurrence, with both margins preserved.
    func confirmsReplacement(_ proposed: Range<Int>, with replacement: String, in input: String) -> Bool {
        guard case .replace(let observed, let inserted) = self,
              observed.lowerBound <= proposed.lowerBound, proposed.upperBound <= observed.upperBound else { return false }
        let left = input.slice(observed.lowerBound..<proposed.lowerBound)
        let right = input.slice(proposed.upperBound..<observed.upperBound)
        return (left + replacement + right).utf8.elementsEqual(inserted.utf8)
    }
}

enum Placement: Equatable {
    case exact(Range<Int>)
    case changed(Range<Int>)
    case missing
}

protocol PassageDocument {
    associatedtype Anchor: Codable
    init(_ text: String)
    var text: String { get }
    func capture(_ range: Range<Int>) -> Anchor
    func resolve(_ anchor: Anchor) -> Placement
    func originalText(_ anchor: Anchor) -> String
    mutating func apply(_ edit: Edit, revision: Int)
}

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func requireEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) throws {
    guard actual == expected else {
        throw CheckFailure("\(label)\n  expected \(expected)\n  observed \(actual)")
    }
}

extension String {
    func slice(_ range: Range<Int>) -> String {
        (self as NSString).substring(with: NSRange(range))
    }

    // Only the independent fixture oracle uses text lookup. Neither model
    // gets an occurrence number or the answer from these searches.
    func location(of quote: String, occurrence: Int = 1) -> Range<Int> {
        let string = self as NSString
        var offset = 0
        var found = NSRange()
        for _ in 0..<occurrence {
            found = string.range(of: quote, options: .literal,
                                 range: NSRange(location: offset, length: string.length - offset))
            precondition(found.location != NSNotFound, "Fixture has no occurrence of \(quote)")
            offset = NSMaxRange(found)
        }
        return found.location..<offset
    }
}

struct Step: Codable, Equatable {
    let revision: Int
    let parent: Int
    let edit: Edit
}

// A synthetic unsigned journal. Branch IDs survive serialization. Undo in the
// model experiment selects an earlier revision with known identity; the AppKit
// probe separately measures the evidence delivered by native undo.
struct Journal: Codable {
    let original: String
    var steps: [Step] = []

    mutating func append(_ edit: Edit, after parent: Int) -> Step {
        let step = Step(revision: steps.count + 1, parent: parent, edit: edit)
        steps.append(step)
        return step
    }

    func replay<D: PassageDocument>(_ type: D.Type, at revision: Int) -> D {
        var path: [Step] = []
        var head = revision
        while head != 0 {
            let step = steps[head - 1]
            precondition(step.revision == head && step.parent < head && step.parent >= 0)
            path.append(step)
            head = step.parent
        }
        var document = D(original)
        for step in path.reversed() {
            document.apply(step.edit, revision: step.revision)
        }
        return document
    }
}
