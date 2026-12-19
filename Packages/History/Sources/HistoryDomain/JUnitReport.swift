import Foundation

/// Reads a JUnit XML report into counts, failing names and the slowest tests. Failure messages and
/// the XML body are discarded.
enum JUnitReport {
    static let slowestLimit = 10

    static func parse(_ data: Data) -> JobTestRecord? {
        let parser = JUnitParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse(), parser.sawSuite else {
            return nil
        }
        return parser.summary()
    }

    static func looksLikeJUnit(_ data: Data) -> Bool {
        guard let text = String(data: data.prefix(2_048), encoding: .utf8)?.lowercased() else {
            return false
        }
        return text.contains("<testsuite") || text.contains("<testsuites")
    }
}

private final class JUnitParser: NSObject, XMLParserDelegate {
    var sawSuite = false
    private var cases: [Case] = []
    private var current: Case?
    private var declaredTests: Int?
    private var declaredFailures: Int?
    private var declaredErrors: Int?
    private var declaredSkipped: Int?

    struct Case {
        var name: String
        var failed = false
        var skipped = false
        var duration: Double?
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        switch elementName {
        case "testsuites", "testsuite":
            sawSuite = true
            if elementName == "testsuite" || declaredTests == nil {
                declaredTests = int(attributes["tests"]) ?? declaredTests
                declaredFailures = int(attributes["failures"]) ?? declaredFailures
                declaredErrors = int(attributes["errors"]) ?? declaredErrors
                declaredSkipped = int(attributes["skipped"]) ?? declaredSkipped
            }
        case "testcase":
            let classname = attributes["classname"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let full: String
            if classname.isEmpty {
                full = name
            } else if name.isEmpty {
                full = classname
            } else {
                full = "\(classname).\(name)"
            }
            current = Case(name: full.isEmpty ? "unnamed" : full, duration: double(attributes["time"]))
        case "failure", "error":
            current?.failed = true
        case "skipped":
            current?.skipped = true
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
    ) {
        if elementName == "testcase", let current {
            cases.append(current)
            self.current = nil
        }
    }

    func summary() -> JobTestRecord {
        if cases.isEmpty, let declaredTests {
            let failed = (declaredFailures ?? 0) + (declaredErrors ?? 0)
            let skipped = declaredSkipped ?? 0
            let passed = max(0, declaredTests - failed - skipped)
            return JobTestRecord(
                total: declaredTests, passed: passed, failed: failed, skipped: skipped, failing: [], slowest: []
            )
        }
        let failed = cases.filter(\.failed).count
        let skipped = cases.filter { $0.skipped && !$0.failed }.count
        let passed = cases.count - failed - skipped
        let failing = cases.filter(\.failed).map(\.name)
        let slowest = cases
            .compactMap { item -> JobSlowTest? in
                guard let duration = item.duration else {
                    return nil
                }
                return JobSlowTest(name: item.name, durationSeconds: duration)
            }
            .sorted { lhs, rhs in
                if lhs.durationSeconds != rhs.durationSeconds {
                    return lhs.durationSeconds > rhs.durationSeconds
                }
                return lhs.name < rhs.name
            }
            .prefix(JUnitReport.slowestLimit)
        return JobTestRecord(
            total: cases.count, passed: passed, failed: failed, skipped: skipped,
            failing: failing, slowest: Array(slowest)
        )
    }

    private func int(_ text: String?) -> Int? {
        text.flatMap(Int.init)
    }

    private func double(_ text: String?) -> Double? {
        text.flatMap(Double.init)
    }
}
