import Foundation

/// What the sign-in screen knows about the login in its fields. A login is sent to a camera at
/// most once: a rejected one stays rejected for the life of the sheet, so a camera that locks out
/// after a few bad tries never sees the same wrong password twice. Memory only, never saved.
struct SignInCheck: Equatable {
    struct Login: Hashable, Sendable {
        var host: String
        var username: String
        var password: String
    }

    enum Status: Equatable {
        /// Not sent yet. The person can check it.
        case ready
        /// Sent because the person asked.
        case checking
        /// A saved or default password, sent on its own when the camera was picked.
        case tryingSaved
        /// The camera accepted this exact login.
        case verified
        /// The camera refused this exact login.
        case rejected
        /// Something other than the password went wrong for this login. Safe to ask again.
        case failed(CameraProber.Failure)
    }

    private(set) var inFlight: Login?
    private(set) var inFlightIsQuiet = false
    private(set) var verified: Login?
    private(set) var rejected: Set<Login> = []
    private var lastFailure: Login?
    private var lastFailureReason: CameraProber.Failure?

    func status(for login: Login) -> Status {
        if inFlight != nil { return inFlightIsQuiet ? .tryingSaved : .checking }
        if login == verified { return .verified }
        if rejected.contains(login) { return .rejected }
        if login == lastFailure, let reason = lastFailureReason { return .failed(reason) }
        return .ready
    }

    /// True when sending this login would be the first time, or a retry of a non-password failure.
    func canCheck(_ login: Login) -> Bool {
        switch status(for: login) {
        case .ready, .failed: true
        default: false
        }
    }

    /// Marks the login as sent. False means don't send it: one is already out, or it was refused before.
    mutating func begin(_ login: Login, quiet: Bool = false) -> Bool {
        guard canCheck(login) else { return false }
        inFlight = login
        inFlightIsQuiet = quiet
        return true
    }

    /// The camera accepted `login`. `refused` is a login it turned down on the way (a saved web
    /// password that was wrong before the default video login worked).
    mutating func succeeded(_ login: Login, refused: Login? = nil) {
        if let refused { rejected.insert(refused) }
        verified = login
        inFlight = nil
        inFlightIsQuiet = false
    }

    mutating func failed(_ login: Login, _ failure: CameraProber.Failure) {
        if failure == .wrongPassword {
            rejected.insert(login)
        } else {
            lastFailure = login
            lastFailureReason = failure
        }
        inFlight = nil
        inFlightIsQuiet = false
    }

    /// The person left the camera: whatever was out no longer matters. What was refused stays refused.
    mutating func abandon() {
        inFlight = nil
        inFlightIsQuiet = false
        verified = nil
        lastFailure = nil
        lastFailureReason = nil
    }
}
