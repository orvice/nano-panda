import Foundation

public struct AWSCredentials: Equatable, Sendable {
    public let accessKeyID: String
    public let secretAccessKey: String
    public let sessionToken: String?
    public let expiration: Date?

    init(accessKeyID: String, secretAccessKey: String, sessionToken: String?, expiration: Date?) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = sessionToken
        self.expiration = expiration
    }
}

extension AWSCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private static let redacted = "<AWSCredentials redacted>"

    public var description: String { Self.redacted }
    public var debugDescription: String { Self.redacted }

    public var customMirror: Mirror {
        Mirror(self, children: [], displayStyle: .struct)
    }
}
