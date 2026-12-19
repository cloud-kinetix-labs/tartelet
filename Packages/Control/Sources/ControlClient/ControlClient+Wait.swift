import Foundation

/// The fields of a `slots` answer that `--wait` reads.
struct SlotsReply: Decodable {
    var ok: Bool
    var result: SlotsResult?

    static func decode(_ data: Data) -> SlotsResult? {
        (try? JSONDecoder().decode(Self.self, from: data)).flatMap { $0.ok ? $0.result : nil }
    }
}

struct SlotsResult: Decodable {
    var plan: SlotsPlan?
    var state: String?
    var steps: [SlotsStep]?
    var blocked: [SlotsBlock]?
    var dryRun: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plan = try container.decodeIfPresent(SlotsPlan.self, forKey: .plan)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        steps = try container.decodeIfPresent([SlotsStep].self, forKey: .steps)
        blocked = try container.decodeIfPresent([SlotsBlock].self, forKey: .blocked)
        dryRun = try container.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case plan
        case state
        case steps
        case blocked
        case dryRun
    }
}

struct SlotsPlan: Decodable {
    var generation: Int
}

/// The pool state `--wait` reads from a `pool start|stop|drain` reply.
enum PoolReply {
    static func state(_ data: Data) -> String? {
        (try? JSONDecoder().decode(Envelope.self, from: data)).flatMap { $0.ok ? $0.result?.state : nil }
    }

    private struct Envelope: Decodable {
        var ok: Bool
        var result: Result?
    }

    private struct Result: Decodable {
        var state: String?
    }
}

struct SlotsStep: Decodable {
    var action: String
    var vm: String?
    var detail: String?
}

struct SlotsBlock: Decodable {
    var code: String
    var message: String
}
