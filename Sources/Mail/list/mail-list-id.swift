import Foundation
import Primitives

/// An RFC 2919 list identifier, such as `news.example.org`: dot-separated
/// labels of atom characters, lowercased.
public struct MailListID: CodableInvariant, Hashable, Sendable, CustomStringConvertible {
    public enum Error: Swift.Error, Sendable, Equatable {
        case empty
        case tooLong
        case emptyLabel
        case singleLabel
        case invalidCharacter(Character)
    }

    public let raw: String

    public init(
        _ raw: String
    ) throws(Error) {
        let candidate = raw
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !candidate.isEmpty else {
            throw .empty
        }
        guard candidate.utf8.count <= 255 else {
            throw .tooLong
        }
        if let invalid = candidate.first(where: { !Self.isAllowed($0) }) {
            throw .invalidCharacter(invalid)
        }
        let labels = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.contains(where: \.isEmpty) else {
            throw .emptyLabel
        }
        // RFC 2919 §2: a list label and a namespace, so at least two labels.
        guard labels.count >= 2 else {
            throw .singleLabel
        }
        self.raw = candidate
    }

    public var description: String {
        raw
    }

    /// RFC 5322 `atext` and the dot.
    private static func isAllowed(
        _ character: Character
    ) -> Bool {
        guard character.isASCII else {
            return false
        }
        return character.isLetter || character.isNumber || "!#$%&'*+-/=?^_`{|}~.".contains(character)
    }
}
