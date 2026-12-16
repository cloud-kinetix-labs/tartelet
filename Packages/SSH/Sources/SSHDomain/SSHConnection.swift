public protocol SSHConnection {
    func executeCommand(_ command: String) async throws
    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String
    func close() async throws
}
