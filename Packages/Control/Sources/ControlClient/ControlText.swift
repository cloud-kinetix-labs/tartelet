import Foundation

/// The tables `tartelet` prints on a terminal for the listings that name where work runs. A pipe, `--json` and an agent get the
/// JSON; `--text` forces these. Each row says `host` or `vm`, as the JSON does.
enum ControlText {
    typealias Object = [String: Any]

    static func supports(_ words: [String]) -> Bool {
        [["images", "list"], ["layout", "check"], ["layout", "plan"], ["layout", "size"], ["capacity"], ["status"], ["slots"]].contains(words)
    }

    static func render(words: [String], stdout: String) -> String? {
        guard let data = stdout.data(using: .utf8), let envelope = try? JSONSerialization.jsonObject(with: data) as? Object,
              envelope["ok"] as? Bool == true, let result = envelope["result"] as? Object else {
            return nil
        }
        switch words {
        case ["images", "list"]:
            return images(result) + warnings(result)
        case ["layout", "check"]:
            return layout(result, plan: false)
        case ["layout", "plan"]:
            return layout(result, plan: true)
        case ["layout", "size"]:
            return size(result)
        case ["capacity"], ["status"], ["slots"]:
            return places(result, words: words)
        default:
            return nil
        }
    }

    static func warnings(_ result: Object) -> String {
        objects(result["staleReferences"]).map { reference in
            let fix = string(reference["fix"])
            let advice = fix.hasPrefix("tartelet vm remove ")
                ? "Remount the library to see the VM again. To forget only the reference, run \(fix)"
                : fix
            return "VM \(string(reference["name"])) — Tart library \(string(reference["library"])) is unavailable. \(advice)\n"
        }.joined()
    }

    static func images(_ result: Object) -> String {
        let rows = objects(result["places"]).map { machine in
            [
                string(machine["where"]), string(machine["name"]), string(machine["system"]), string(machine["cpus"]),
                gib(machine["memoryBytes"]), string(machine["state"]), string(machine["use"]),
                machine["protected"] as? Bool == true ? "protected" : ""
            ]
        }
        return table(["WHERE", "NAME", "SYSTEM", "CPUS", "MEMORY", "STATE", "USE", "PROTECTED"], rows)
    }

    static func places(_ result: Object, words: [String]) -> String {
        var text = table(["WHERE", "NAME", "SYSTEM", "STATE", "CPUS", "MEMORY", "DETAIL"], objects(result["places"]).map { place in
            [
                string(place["where"]), string(place["name"]), string(place["system"]), string(place["state"]),
                string(place["cpus"]), gib(place["memoryBytes"]), string(place["detail"])
            ]
        })
        switch words {
        case ["capacity"]:
            let decision = result["decision"] as? Object
            text += "\nDecision: \(string(decision?["state"]))" + reasons(decision?["reasons"])
        case ["slots"]:
            text += "\nState: \(string(result["state"]))"
        default:
            break
        }
        return text + "\nAdd --json for the full reply.\n"
    }

    static func layout(_ result: Object, plan: Bool) -> String {
        var text = table(["WHERE", "NAME", "SYSTEM", "STATE", "ROLE", "STATUS", "ROW NAME"], objects(result["places"]).map { place in
            [
                string(place["where"]), string(place["name"]), string(place["system"]), string(place["state"]),
                string(place["role"]), string(place["status"]), string(place["suggestion"])
            ]
        })
        if plan {
            for row in objects(result["rows"]) {
                text += "\nRow \(string(row["row"])) (\(string(row["role"]))) points at \(string(row["machine"])):\n"
                text += strings(row["steps"]).map { "  \($0)\n" }.joined()
                text += strings(row["byHand"]).map { "  By hand: \($0)\n" }.joined()
            }
            for creation in objects(result["create"]) {
                text += "\nCreate \(string(creation["name"])) (\(string(creation["role"])), \(string(creation["system"])))\n"
            }
        } else {
            let missing = strings(result["missing"])
            text += "\nMissing: " + (missing.isEmpty ? "nothing (run and qa are never missing)" : missing.joined(separator: ", ")) + "\n"
        }
        for problem in objects(result["problems"]) {
            text += "Problem: \(string(problem["machine"])): \(string(problem["problem"]))"
            text += problem["fix"].map { " Fix: \(string($0))" } ?? ""
            text += "\n"
        }
        if let seats = result["macOS"] as? Object {
            text += "macOS seats: \(string(seats["seats"])) of \(string(seats["limit"])) (\(strings(seats["holders"]).joined(separator: ", ")))\n"
        }
        for note in strings(result["notes"]) {
            text += "Note: \(note)\n"
        }
        if let host = result["host"] as? Object {
            text += "\nWhat the project needs (\(strings(host["traits"]).joined(separator: ", "))):\n"
            text += strings(host["notes"]).map { "  Note: \($0)\n" }.joined()
            text += objects(host["stages"]).map { "  \(string($0["stage"]).padding(toLength: 10, withPad: " ", startingAt: 0)) \(string($0["runsOn"]))  \(string($0["reason"]))\n" }.joined()
            if let reserve = host["reserve"] as? Object {
                text += "  The host keeps \(string(reserve["cpus"])) CPUs and \(string(reserve["memoryGiB"])) GiB free: \(string(reserve["reason"]))\n"
            }
        }
        return text + warnings(result) + "Add --json for the full reply.\n"
    }

    static func size(_ result: Object) -> String {
        let host = result["host"] as? Object ?? [:]
        let budget = result["budget"] as? Object ?? [:]
        var rows = [[
            string(host["where"]), "this Mac", "host", string(host["cpus"]), "\(string(host["memoryGiB"])) GiB",
            "budget \(string(budget["vcpus"])) vCPUs, \(string(budget["memoryGiB"])) GiB; the host keeps "
                + "\(string(budget["hostVCPUs"])) vCPUs, \(string(budget["hostMemoryGiB"])) GiB"
        ]]
        for role in objects(result["roles"]) {
            rows.append([
                string(role["where"]), "\(string(role["role"]))-\(string(role["system"]))", "\(string(role["count"])) guest(s)",
                string(role["vcpus"]), "\(string(role["memoryGiB"])) GiB", strings(role["existing"]).joined(separator: ", ")
            ])
        }
        var text = table(["WHERE", "NAME", "COUNT", "VCPUS", "MEMORY", "DETAIL"], rows)
        if let short = result["shortfall"] as? Object {
            text += "\nShortfall: \(string(short["why"]))\n"
        }
        for pool in objects(result["pools"]) {
            text += "Pool \(string(pool["pool"])): \(string(pool["count"])) of \(string(pool["maximum"])) at \(string(pool["vcpus"])) vCPUs, \(string(pool["memoryGiB"])) GiB (\(string(pool["basis"])))\n"
        }
        for command in objects(result["commands"]) {
            text += "  \(string(command["command"]))\n"
        }
        for note in strings(result["notes"]) {
            text += "Note: \(note)\n"
        }
        if let stages = result["hostStages"] as? Object {
            text += "\nStages that need the host: " + objects(stages["stages"]).filter { string($0["runsOn"]) == "host" }.map { string($0["stage"]) }.joined(separator: ", ") + "\n"
        }
        return text + warnings(result) + "Add --json for the full reply.\n"
    }

    static func table(_ headers: [String], _ rows: [[String]]) -> String {
        let all = [headers] + rows
        let widths = headers.indices.map { column in all.map { $0[column].count }.max() ?? 0 }
        return all.map { row in
            row.enumerated().map { column, cell in
                column == row.count - 1 ? cell : cell.padding(toLength: widths[column], withPad: " ", startingAt: 0)
            }.joined(separator: "  ")
        }.joined(separator: "\n") + "\n"
    }

    private static func reasons(_ value: Any?) -> String {
        let reasons = strings(value)
        return reasons.isEmpty ? "" : "\n" + reasons.map { "  \($0)" }.joined(separator: "\n")
    }

    private static func objects(_ value: Any?) -> [Object] {
        value as? [Object] ?? []
    }

    private static func strings(_ value: Any?) -> [String] {
        value as? [String] ?? []
    }

    private static func string(_ value: Any?) -> String {
        switch value {
        case let text as String:
            text
        case let number as NSNumber:
            number.stringValue
        default:
            ""
        }
    }

    private static func gib(_ value: Any?) -> String {
        guard let bytes = (value as? NSNumber)?.uint64Value else {
            return ""
        }
        return "\(bytes >> 30) GiB"
    }
}
