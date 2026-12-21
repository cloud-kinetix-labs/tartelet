import ControlProtocol
import Foundation
import GitHubDomain
import SettingsDomain
import VirtualMachineDomain

/// `tartelet auth status|set|clear`: the Keychain stores the Settings window already uses.
@MainActor
struct AuthCommands<Store: SettingsStore> {
    static var names: [String] {
        [
            "gitHub.appID", "gitHub.privateKey",
            "macOS.sshUsername", "macOS.sshPassword",
            "linux.sshUsername", "linux.sshPassword"
        ]
    }

    let store: Store
    let gitHub: GitHubCredentialsStore
    let ssh: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let pools: VirtualMachinePools
    let isEditorStarted: @MainActor () -> Bool
    let app: ControlAppInfo

    func handle(_ invocation: ControlInvocation, input: Data) -> Data {
        switch invocation.command.words {
        case ["auth", "status"]:
            return reply(status())
        case ["auth", "set"]:
            return set(invocation, input: input)
        case ["auth", "clear"]:
            return clear(invocation.arguments[0])
        default:
            return usage("\(invocation.command.name) is not answered by this app")
        }
    }

    private func status() -> AuthStatusProjection {
        AuthStatusProjection(credentials: Dictionary(uniqueKeysWithValues: Self.names.map { ($0, entry($0)) }))
    }

    private func set(_ invocation: ControlInvocation, input: Data) -> Data {
        let name = invocation.arguments[0]
        guard Self.names.contains(name) else {
            return unknown(name)
        }
        let stdin = invocation.switches.contains("--stdin")
        let env = invocation.strings["--env"]?.first
        if stdin == (env != nil) {
            return usage("auth set needs exactly one of --stdin or --env NAME. Usage: tartelet \(invocation.command.usage)")
        }
        guard let secret = Self.secret(from: input) else {
            return failure(.usage, code: "emptyInput", message: "The secret was empty. Pass it on standard input or in the environment variable.")
        }
        if let refused = lock(name) {
            return refused
        }
        if name == "gitHub.privateKey" {
            let appID = gitHub.appId ?? "1"
            guard let key = [input, Data(secret.utf8)].first(where: { Self.keyWorks($0, appID: appID) }) else {
                return failure(
                    .usage, code: "invalidValue",
                    message: "gitHub.privateKey needs an RSA private key in PEM form that the app can sign with: "
                        + "BEGIN RSA PRIVATE KEY or BEGIN PRIVATE KEY, with LF line endings. The stored key was left as it was."
                )
            }
            gitHub.setPrivateKey(key)
            guard gitHub.privateKey == key else {
                return failure(.internalError, code: "storeFailed", message: "The credential store did not keep the value.")
            }
            if store.gitHubPrivateKeyName == nil {
                store.gitHubPrivateKeyName = "auth set"
            }
            return reply(AuthChangeProjection(credential: name, state: "set"))
        }
        write(name, secret)
        guard isSet(name), current(name) == secret else {
            return failure(.internalError, code: "storeFailed", message: "The credential store did not keep the value.")
        }
        return reply(AuthChangeProjection(credential: name, state: "set"))
    }

    private func clear(_ name: String) -> Data {
        guard Self.names.contains(name) else {
            return unknown(name)
        }
        if !isSet(name) {
            return reply(AuthChangeProjection(credential: name, state: "unset"))
        }
        if let refused = lock(name) {
            return refused
        }
        write(name, nil)
        guard !isSet(name) else {
            return failure(.internalError, code: "storeFailed", message: "The credential store did not remove the value.")
        }
        return reply(AuthChangeProjection(credential: name, state: "unset"))
    }

    private func entry(_ name: String) -> AuthCredentialProjection {
        let set = isSet(name)
        return AuthCredentialProjection(state: set ? "set" : "unset", works: works(name, set: set))
    }

    private func works(_ name: String, set: Bool) -> Bool? {
        guard set else {
            return nil
        }
        switch name {
        case "gitHub.privateKey":
            guard let key = gitHub.privateKey else {
                return false
            }
            return Self.keyWorks(key, appID: gitHub.appId ?? "1")
        case "gitHub.appID":
            guard let key = gitHub.privateKey, let appID = gitHub.appId, !appID.isEmpty else {
                return nil
            }
            return Self.keyWorks(key, appID: appID)
        default:
            return nil
        }
    }

    private func isSet(_ name: String) -> Bool {
        switch name {
        case "gitHub.appID":
            !(gitHub.appId ?? "").isEmpty
        case "gitHub.privateKey":
            gitHub.privateKey != nil
        case "macOS.sshUsername":
            !(ssh[.macOS]?.username ?? "").isEmpty
        case "macOS.sshPassword":
            !(ssh[.macOS]?.password ?? "").isEmpty
        case "linux.sshUsername":
            !(ssh[.linux]?.username ?? "").isEmpty
        case "linux.sshPassword":
            !(ssh[.linux]?.password ?? "").isEmpty
        default:
            false
        }
    }

    /// What the store holds after a write, for the read-back.
    private func current(_ name: String) -> String? {
        switch name {
        case "gitHub.appID":
            gitHub.appId
        case "macOS.sshUsername":
            ssh[.macOS]?.username
        case "macOS.sshPassword":
            ssh[.macOS]?.password
        case "linux.sshUsername":
            ssh[.linux]?.username
        case "linux.sshPassword":
            ssh[.linux]?.password
        default:
            nil
        }
    }

    private func write(_ name: String, _ secret: String?) {
        switch name {
        case "gitHub.appID":
            gitHub.setAppID(secret)
        case "gitHub.privateKey":
            gitHub.setPrivateKey(secret.map { Data($0.utf8) })
            store.gitHubPrivateKeyName = secret == nil ? nil : store.gitHubPrivateKeyName
        case "macOS.sshUsername":
            ssh[.macOS]?.setUsername(secret)
        case "macOS.sshPassword":
            ssh[.macOS]?.setPassword(secret)
        case "linux.sshUsername":
            ssh[.linux]?.setUsername(secret)
        case "linux.sshPassword":
            ssh[.linux]?.setPassword(secret)
        default:
            break
        }
    }

    private func lock(_ name: String) -> Data? {
        let gitHubLocked = pools.isAnyStarted || isEditorStarted()
        if name.hasPrefix("gitHub."), gitHubLocked {
            return failure(.refused, code: "refused", message: "\(name) cannot change while a pool or the template editor is running.")
        }
        if name.hasPrefix("macOS."), pools.fleet(.macOS).isStarted || isEditorStarted() {
            return failure(.refused, code: "refused", message: "\(name) cannot change while the macOS pool is running.")
        }
        if name.hasPrefix("linux."), pools.fleet(.linux).isStarted {
            return failure(.refused, code: "refused", message: "\(name) cannot change while the linux pool is running.")
        }
        return nil
    }

    private func unknown(_ name: String) -> Data {
        failure(.usage, code: "notFound", message: "\(name) is not a credential. `tartelet auth status` lists every name.")
    }

    /// One trailing newline is stripped; anything else empty is empty input. Non-UTF-8 is empty.
    static func secret(from input: Data) -> String? {
        guard var text = String(data: input, encoding: .utf8) else {
            return nil
        }
        if text.hasSuffix("\r\n") {
            text.removeLast(2)
        } else if text.hasSuffix("\n") {
            text.removeLast()
        }
        return text.isEmpty ? nil : text
    }

    static func keyWorks(_ key: Data, appID: String) -> Bool {
        (try? GitHubJWTTokenFactory.makeJWTToken(privateKey: key, appID: appID)) != nil
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    private func usage(_ message: String) -> Data {
        ControlJSON.failure(.usage, code: "usage", message: message, app: app)
    }

    private func failure(_ exit: ControlExit, code: String, message: String) -> Data {
        ControlJSON.failure(exit, code: code, message: message, app: app)
    }
}

struct AuthCredentialProjection: Encodable {
    var state: String
    var works: Bool?

    enum CodingKeys: String, CodingKey {
        case state
        case works
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(works, forKey: .works)
    }
}

struct AuthStatusProjection: Encodable {
    var credentials: [String: AuthCredentialProjection]
}

struct AuthChangeProjection: Encodable {
    var credential: String
    var state: String
}
