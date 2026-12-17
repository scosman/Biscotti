import Calendar
import Foundation

public extension MenuBarViewModel {
    /// The menu's one-click "Join & Record: …" / "Record: …" item for the
    /// next meeting in the join window.
    struct JoinItem: Equatable, Sendable {
        /// Longest meeting title shown before truncating. Native menu
        /// items grow to fit their title rather than truncating it.
        public static let maxTitleLength = 40

        public let eventKey: String
        public let conferenceURL: URL?
        public let title: String

        public init(event: CalendarEvent) {
            eventKey = event.id
            conferenceURL = event.conferenceURL
            title = event.title
        }

        /// "Join & Record: Standup" with a conference link,
        /// "Record: Standup" without one.
        public var label: String {
            let verb = conferenceURL == nil ? "Record" : "Join & Record"
            let shortTitle = MenuBarViewModel.truncateTitle(
                title, maxLength: Self.maxTitleLength
            )
            return "\(verb): \(shortTitle)"
        }
    }
}
