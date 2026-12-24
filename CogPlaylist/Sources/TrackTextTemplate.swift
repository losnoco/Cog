import Foundation

/// The small template language shared by the playlist rows and the Mac title bar.
public struct TrackTextTemplate {
	public enum SyntaxError: Error, Equatable {
		case unexpectedDelimiter
		case unclosedGroup
		case invalidField
		case invalidJoin
		case invalidRawTag
		case nestingLimit
	}

	private indirect enum Part {
		case text(String)
		case field(String)
		case join(String, [String])
		case group([Part])
	}

	private let parts: [Part]
	public let source: String

	public init(_ source: String) throws {
		var parser = Parser(rest: source[...])
		parts = try parser.parts(depth: 0)
		self.source = source
	}

	/// A complete expression for pasting into a template editor.
	public static func rawTagExpression(for name: String) -> String {
		let escaped = name
			.replacingOccurrences(of: "\\", with: "\\\\")
			.replacingOccurrences(of: "\"", with: "\\\"")
		return "{raw(\"\(escaped)\")}"
	}

	public func render(_ lookup: (String) -> String?) -> String? {
		let result = render(parts) { field in
			lookup(field)?.trimmingCharacters(in: .whitespacesAndNewlines)
		}
		guard !result.hasField || result.hasValue else { return nil }
		let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
		return text.isEmpty ? nil : text
	}

	private func render(_ parts: [Part], lookup: (String) -> String?) -> Rendered {
		var result = Rendered()
		for part in parts {
			switch part {
			case let .text(text):
				result.text += text
			case let .field(field):
				result.appendValue(lookup(field) ?? "")
			case let .join(separator, fields):
				let values = fields.compactMap(lookup).filter { !$0.isEmpty }
				result.appendValue(values.joined(separator: separator))
			case let .group(parts):
				let group = render(parts, lookup: lookup)
				result.hasField = result.hasField || group.hasField
				if group.hasField && !group.missingValue {
					result.text += group.text
					result.hasValue = result.hasValue || group.hasValue
				}
			}
		}
		return result
	}

	private struct Rendered {
		var text = ""
		var hasField = false
		var hasValue = false
		var missingValue = false

		mutating func appendValue(_ value: String) {
			hasField = true
			hasValue = hasValue || !value.isEmpty
			missingValue = missingValue || value.isEmpty
			text += value
		}
	}

	private struct Parser {
		var rest: Substring

		mutating func parts(depth: Int) throws -> [Part] {
			guard depth <= 16 else { throw SyntaxError.nestingLimit }
			var result: [Part] = []
			var literal = ""
			while let character = rest.popFirst() {
				switch character {
				case "\\":
					guard let escaped = rest.popFirst() else { throw SyntaxError.unexpectedDelimiter }
					literal.append(escaped)
				case "{", "[":
					if !literal.isEmpty {
						result.append(.text(literal))
						literal = ""
					}
					if character == "{" {
						result.append(try expression())
					} else {
						result.append(.group(try parts(depth: depth + 1)))
					}
				case "]":
					guard depth > 0 else { throw SyntaxError.unexpectedDelimiter }
					if !literal.isEmpty { result.append(.text(literal)) }
					return result
				case "}":
					throw SyntaxError.unexpectedDelimiter
				default:
					literal.append(character)
				}
			}
			guard depth == 0 else { throw SyntaxError.unclosedGroup }
			if !literal.isEmpty { result.append(.text(literal)) }
			return result
		}

		mutating func expression() throws -> Part {
			let name = try field()
			if name == "join", take("(") {
				let separator = try quotedString()
				var fields: [String] = []
				while take(",") {
					let fieldName = try field()
					fields.append(try fieldReference(named: fieldName))
				}
				guard !fields.isEmpty, take(")"), take("}") else { throw SyntaxError.invalidJoin }
				return .join(separator, fields)
			}
			let reference = try fieldReference(named: name)
			guard take("}") else { throw SyntaxError.invalidField }
			return .field(reference)
		}

		mutating func fieldReference(named name: String) throws -> String {
			guard name == "raw", take("(") else { return name }
			let tag = try quotedString(error: .invalidRawTag)
			guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, take(")") else {
				throw SyntaxError.invalidRawTag
			}
			// Both raw("…") and tag: use the stored tag without display fallbacks.
			return "tag:" + tag
		}

		mutating func field() throws -> String {
			rest = rest.drop(while: \.isWhitespace)
			let name = rest.prefix { $0.isLetter || $0.isNumber || "_-:.".contains($0) }
			guard !name.isEmpty else { throw SyntaxError.invalidField }
			rest = rest.dropFirst(name.count)
			return String(name)
		}

		mutating func quotedString(error: SyntaxError = .invalidJoin) throws -> String {
			let closingQuote: Character
			if take("\"") {
				closingQuote = "\""
			} else if take("“") {
				closingQuote = "”"
			} else {
				throw error
			}
			var result = ""
			while let character = rest.popFirst() {
				if character == closingQuote { return result }
				if character == "\\" {
					guard let escaped = rest.popFirst() else { throw error }
					result.append(escaped)
				} else {
					result.append(character)
				}
			}
			throw error
		}

		mutating func take(_ character: Character) -> Bool {
			rest = rest.drop(while: \.isWhitespace)
			guard rest.first == character else { return false }
			rest = rest.dropFirst()
			return true
		}
	}
}
