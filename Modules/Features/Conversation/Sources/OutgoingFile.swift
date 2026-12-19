// OutgoingFile (e2e item 7): one file the user picked in this conversation,
// from the pick until its message lands in the history — or the entry is
// dismissed. The view maps it onto a file bubble with a status line.

import FileTransfer
import Foundation

public struct OutgoingFile: Equatable, Identifiable {
    public enum State: Equatable {
        /// On its way; `progress` is nil until the transport reports a
        /// fraction.
        case sending(progress: Double?)
        case failed
    }

    public let id: String
    public let name: String
    public let size: Int64
    /// The staged copy the transfer reads; nil when the pick could not be
    /// read at all.
    let stagedURL: URL?
    public internal(set) var state: State
    /// True once the file is offered over the call's data channel.
    public internal(set) var isPeerToPeer = false
    /// The data-channel transfer's id once offered; nil otherwise.
    var fileId: String?

    init(id: String, name: String, size: Int64, stagedURL: URL?, state: State) {
        self.id = id
        self.name = name
        self.size = size
        self.stagedURL = stagedURL
        self.state = state
    }

    /// The in-flight fraction for the bubble's progress bar; nil when idle
    /// or unknown.
    public var progress: Double? {
        if case let .sending(progress) = state {
            return progress
        }
        return nil
    }

    /// A data-channel send that failed may be resent via the server
    /// (spec 4.2).
    public var canSendViaServer: Bool {
        state == .failed && isPeerToPeer
    }
}

extension OutgoingFile {
    /// Moves the in-flight fraction forward — clamped, never backward. An
    /// entry that is no longer sending (it failed) is left alone: a report
    /// landing late never revives it.
    mutating func advance(to progress: TransferProgress) {
        guard case .sending = state else { return }
        state = .sending(progress: progress.fraction(after: self.progress))
    }
}
