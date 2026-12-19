import Foundation

/// A JSON Schema an agent can check a reply against. Only the keywords `tartelet schema` emits are modelled.
/// A class, so a schema can hold nested schemas without an infinite struct size.
public final class ControlJSONSchema: Codable, Equatable, Sendable {
    public let type: SchemaType?
    public let properties: [String: ControlJSONSchema]?
    public let required: [String]?
    public let items: ControlJSONSchema?
    public let additionalProperties: AdditionalProperties?
    public let `enum`: [String]?
    public let description: String?
    public let minimum: Int?
    public let oneOf: [ControlJSONSchema]?

    public init(
        type: SchemaType? = nil,
        properties: [String: ControlJSONSchema]? = nil,
        required: [String]? = nil,
        items: ControlJSONSchema? = nil,
        additionalProperties: AdditionalProperties? = nil,
        `enum`: [String]? = nil,
        description: String? = nil,
        minimum: Int? = nil,
        oneOf: [ControlJSONSchema]? = nil
    ) {
        self.type = type
        self.properties = properties
        self.required = required
        self.items = items
        self.additionalProperties = additionalProperties
        self.enum = `enum`
        self.description = description
        self.minimum = minimum
        self.oneOf = oneOf
    }

    public static func == (lhs: ControlJSONSchema, rhs: ControlJSONSchema) -> Bool {
        lhs.type == rhs.type && lhs.properties == rhs.properties && lhs.required == rhs.required && lhs.items == rhs.items
            && lhs.additionalProperties == rhs.additionalProperties && lhs.enum == rhs.enum && lhs.description == rhs.description
            && lhs.minimum == rhs.minimum && lhs.oneOf == rhs.oneOf
    }

    public enum SchemaType: Codable, Equatable, Sendable {
        case name(String)
        case union([String])

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let name = try? container.decode(String.self) {
                self = .name(name)
            } else {
                self = .union(try container.decode([String].self))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .name(name):
                try container.encode(name)
            case let .union(names):
                try container.encode(names)
            }
        }
    }

    public indirect enum AdditionalProperties: Codable, Equatable, Sendable {
        case allowed(Bool)
        case schema(ControlJSONSchema)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let allowed = try? container.decode(Bool.self) {
                self = .allowed(allowed)
            } else {
                self = .schema(try container.decode(ControlJSONSchema.self))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .allowed(allowed):
                try container.encode(allowed)
            case let .schema(schema):
                try container.encode(schema)
            }
        }
    }
}

extension ControlJSONSchema {
    static func object(
        _ properties: [String: ControlJSONSchema], required: [String], additional: AdditionalProperties = .allowed(false),
        description: String? = nil
    ) -> Self {
        Self(
            type: .name("object"), properties: properties, required: required, additionalProperties: additional,
            description: description
        )
    }

    static func array(_ items: ControlJSONSchema, description: String? = nil) -> Self {
        Self(type: .name("array"), items: items, description: description)
    }

    static func string(description: String? = nil, `enum`: [String]? = nil) -> Self {
        Self(type: .name("string"), enum: `enum`, description: description)
    }

    static func integer(description: String? = nil, minimum: Int? = nil) -> Self {
        Self(type: .name("integer"), description: description, minimum: minimum)
    }

    static func number(description: String? = nil) -> Self {
        Self(type: .name("number"), description: description)
    }

    static func bool(description: String? = nil) -> Self {
        Self(type: .name("boolean"), description: description)
    }

    static func null(description: String? = nil) -> Self {
        Self(type: .name("null"), description: description)
    }

    static func dictionary(_ values: ControlJSONSchema, description: String? = nil) -> Self {
        Self(type: .name("object"), additionalProperties: .schema(values), description: description)
    }

    static let spec = object(
        ["os": .string(), "cpus": .integer(minimum: 0), "memoryBytes": .integer(minimum: 0)],
        required: ["os", "cpus", "memoryBytes"]
    )

    static let error = object(
        [
            "code": .string(description: "Stable machine-readable error code."),
            "message": .string(),
            "reasons": .array(.string()),
            "generation": .integer(
                description: "The plan generation in force when a `--if-generation` write was refused.",
                minimum: 0
            ),
            "id": .string(description: "The operation id, when a wait ended while the app was still carrying the change out.")
        ],
        required: ["code", "message"],
        description: "The error object of a reply whose ok is false. A generation conflict includes `generation`. "
            + "A stillPending wait includes the operation `id`."
    )

    static let app = object(
        ["version": .string(), "build": .string(), "pid": .integer()],
        required: ["version", "build", "pid"]
    )

    static let envelope = ControlJSONSchema(
        type: .name("object"),
        properties: [
            "ok": .bool(),
            "exit": .integer(description: "The process exit status."),
            "app": ControlJSONSchema(type: .union(["object", "null"]), properties: app.properties, required: app.required),
            "result": .object([:], required: [], additional: .allowed(true)),
            "error": .error
        ],
        required: ["ok", "exit", "app"],
        additionalProperties: .allowed(false),
        description: "Every reply: ok true with result, or ok false with error, never both. "
            + "`tartelet events` is the exception: a successful stream is NDJSON event lines, documented on that command.",
        oneOf: [
            object(
                [
                    "ok": .bool(),
                    "exit": .integer(),
                    "app": ControlJSONSchema(type: .union(["object", "null"]), properties: app.properties, required: app.required),
                    "result": .object([:], required: [], additional: .allowed(true))
                ],
                required: ["ok", "exit", "app", "result"]
            ),
            object(
                [
                    "ok": .bool(),
                    "exit": .integer(),
                    "app": ControlJSONSchema(type: .union(["object", "null"]), properties: app.properties, required: app.required),
                    "error": .error
                ],
                required: ["ok", "exit", "app", "error"]
            )
        ]
    )
}
