import Foundation
import ServiceManagement

public enum LoginItemStatus: Sendable, Equatable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable(String)

    public var isEnabled: Bool {
        self == .enabled
    }

    public var label: String {
        switch self {
        case .enabled:
            return "Enabled"
        case .disabled:
            return "Disabled"
        case .requiresApproval:
            return "Requires Approval in System Settings"
        case .unavailable(let reason):
            return reason.isEmpty ? "Unavailable" : reason
        }
    }
}

public enum LoginItemError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case registrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .registrationFailed(let message):
            return message
        }
    }
}

public protocol LoginItemControlling: Sendable {
    func status() -> LoginItemStatus
    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus
}

protocol LoginItemServiceAdapting: Sendable {
    var serviceStatus: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

private struct SystemLoginItemServiceAdapter: LoginItemServiceAdapting {
    var serviceStatus: SMAppService.Status {
        SMAppService.mainApp.status
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}

public final class LoginItemController: LoginItemControlling, @unchecked Sendable {
    private static let nonAppBundleReason = "Launch at Login requires running WallspaceLocal from its .app bundle."

    private let bundleURL: URL
    private let service: any LoginItemServiceAdapting

    public convenience init() {
        self.init(bundleURL: Bundle.main.bundleURL, service: SystemLoginItemServiceAdapter())
    }

    init(
        bundleURL: URL = Bundle.main.bundleURL,
        service: any LoginItemServiceAdapting = SystemLoginItemServiceAdapter()
    ) {
        self.bundleURL = bundleURL
        self.service = service
    }

    public static func mapServiceStatus(_ status: SMAppService.Status) -> LoginItemStatus {
        switch status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable("Launch at Login service was not found for this app bundle.")
        @unknown default:
            return .unavailable("Launch at Login status is unavailable on this macOS version.")
        }
    }

    public func status() -> LoginItemStatus {
        guard isRunningFromAppBundle else {
            return .unavailable(Self.nonAppBundleReason)
        }
        return Self.mapServiceStatus(service.serviceStatus)
    }

    public func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        guard isRunningFromAppBundle else {
            throw LoginItemError.unavailable(Self.nonAppBundleReason)
        }

        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            return Self.mapServiceStatus(service.serviceStatus)
        } catch {
            let refreshedStatus = Self.mapServiceStatus(service.serviceStatus)
            if enabled && refreshedStatus == .requiresApproval {
                return .requiresApproval
            }
            throw LoginItemError.registrationFailed(Self.formatRegistrationError(error, enabling: enabled))
        }
    }

    private var isRunningFromAppBundle: Bool {
        bundleURL.pathExtension.lowercased() == "app"
    }

    private static func formatRegistrationError(_ error: Error, enabling: Bool) -> String {
        let action = enabling ? "enable" : "disable"
        let rawDetail = error.localizedDescription.replacingOccurrences(of: "\u{2014}", with: "-")
        let trimmed = rawDetail.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Could not \(action) Launch at Login."
        }
        return "Could not \(action) Launch at Login: \(trimmed)"
    }
}
