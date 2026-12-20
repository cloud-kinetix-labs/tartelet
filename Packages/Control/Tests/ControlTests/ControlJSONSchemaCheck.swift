import Foundation
import XCTest

/// Checks a JSON value against the subset of JSON Schema `tartelet schema` emits.
enum ControlJSONSchemaCheck {
    static func assertValid(
        _ value: Any, schema: [String: Any], path: String = "$", file: StaticString = #filePath, line: UInt = #line
    ) {
        let problems = failures(value, schema: schema, path: path)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"), file: file, line: line)
    }

    static func failures(_ value: Any, schema: [String: Any], path: String) -> [String] {
        var problems = enumProblems(value, schema: schema, path: path)
        if let typeProblem = typeProblem(value, schema: schema, path: path) {
            return problems + [typeProblem]
        }
        problems.append(contentsOf: objectProblems(value, schema: schema, path: path))
        problems.append(contentsOf: arrayProblems(value, schema: schema, path: path))
        problems.append(contentsOf: oneOfProblems(value, schema: schema, path: path))
        if let minimum = schema["minimum"] as? Int, let number = intValue(value), number < minimum {
            problems.append("\(path): \(number) is less than minimum \(minimum)")
        }
        return problems
    }

    private static func oneOfProblems(_ value: Any, schema: [String: Any], path: String) -> [String] {
        guard let branches = schema["oneOf"] as? [[String: Any]] else {
            return []
        }
        let matched = branches.filter { failures(value, schema: $0, path: path).isEmpty }.count
        return matched == 1 ? [] : ["\(path): matched \(matched) of \(branches.count) oneOf branches"]
    }

    private static func enumProblems(_ value: Any, schema: [String: Any], path: String) -> [String] {
        guard let allowed = schema["enum"] as? [Any], !allowed.contains(where: { equalJSON($0, value) }) else {
            return []
        }
        return ["\(path): \(describe(value)) is not one of \(allowed)"]
    }

    private static func typeProblem(_ value: Any, schema: [String: Any], path: String) -> String? {
        guard let types = schemaTypes(schema["type"]) else {
            return nil
        }
        let actual = jsonType(value)
        let ok = types.contains(actual) || (types.contains("number") && actual == "integer")
        return ok ? nil : "\(path): expected \(types.joined(separator: "|")), got \(actual) (\(describe(value)))"
    }

    private static func objectProblems(_ value: Any, schema: [String: Any], path: String) -> [String] {
        guard jsonType(value) == "object", let object = value as? [String: Any] else {
            return []
        }
        let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
        var problems: [String] = []
        for key in schema["required"] as? [String] ?? [] where object[key] == nil {
            problems.append("\(path): missing required \(key)")
        }
        if schema["additionalProperties"] as? Bool == false {
            for key in object.keys where properties[key] == nil {
                problems.append("\(path): unexpected property \(key)")
            }
        }
        for (key, child) in object {
            if let childSchema = properties[key] {
                problems.append(contentsOf: failures(child, schema: childSchema, path: "\(path).\(key)"))
            } else if let additional = schema["additionalProperties"] as? [String: Any] {
                problems.append(contentsOf: failures(child, schema: additional, path: "\(path).\(key)"))
            }
        }
        return problems
    }

    private static func arrayProblems(_ value: Any, schema: [String: Any], path: String) -> [String] {
        guard jsonType(value) == "array", let array = value as? [Any], let items = schema["items"] as? [String: Any] else {
            return []
        }
        return array.enumerated().flatMap { index, child in
            failures(child, schema: items, path: "\(path)[\(index)]")
        }
    }

    private static func schemaTypes(_ raw: Any?) -> [String]? {
        if let type = raw as? String {
            return [type]
        }
        return raw as? [String]
    }

    static func jsonType(_ value: Any) -> String {
        if value is NSNull {
            return "null"
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return "boolean"
            }
            if CFNumberIsFloatType(number) {
                return "number"
            }
            return "integer"
        }
        if value is String {
            return "string"
        }
        if value is [Any] {
            return "array"
        }
        if value is [String: Any] {
            return "object"
        }
        return String(describing: type(of: value))
    }

    private static func intValue(_ value: Any) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        return nil
    }

    private static func equalJSON(_ lhs: Any, _ rhs: Any) -> Bool {
        if let left = lhs as? String, let right = rhs as? String {
            return left == right
        }
        if let left = intValue(lhs), let right = intValue(rhs) {
            return left == right
        }
        return describe(lhs) == describe(rhs)
    }

    private static func describe(_ value: Any) -> String {
        // A bare string or null is not a valid top-level object; serializing one raises an exception `try?` cannot catch.
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: value)
    }
}
