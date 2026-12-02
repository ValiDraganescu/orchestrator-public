import Foundation

/// What the Wallpaper tab and the wallpaper helper (`FlowWallpaper`, a
/// process of its own) say to each other.
///
/// The app sends a command as a distributed notification (`commandNote`,
/// object = the channel, userInfo `id` + `value`). The helper answers every
/// command, and every change of its own, by writing its whole state as JSON to
/// `stateFile` in its home folder and posting `stateNote` on the same channel.
///
/// The helper owns the list of controls (it used to be its menu bar menu): the
/// tab draws whatever `State.sections` holds and never repeats a choice list.
public enum WallpaperWire {
    public static let commandNote = "com.orchestrator.wallpaper.command"
    public static let stateNote = "com.orchestrator.wallpaper.state"
    public static let stateFile = "state.json"

    /// Commands that are not a control: ask for the state again, pause or
    /// resume the animation (`value` "1" / "0").
    public static let askState = "state"
    public static let pause = "pause"

    /// The environment the app starts the helper with.
    public static let channelEnv = "FLOW_SUITE"
    public static let homeEnv = "FLOW_HOME"
    public static let followParentEnv = "FLOW_FOLLOW_PARENT"

    public struct State: Codable, Equatable, Sendable {
        public var pid: Int32
        public var paused: Bool
        /// Something the last command could not do, in words for the user.
        public var notice: String?
        public var sections: [Section]

        public init(pid: Int32, paused: Bool, notice: String?, sections: [Section]) {
            self.pid = pid
            self.paused = paused
            self.notice = notice
            self.sections = sections
        }
    }

    public struct Section: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var controls: [Control]

        public init(id: String, title: String, controls: [Control]) {
            self.id = id
            self.title = title
            self.controls = controls
        }
    }

    public enum Kind: String, Codable, Sendable {
        /// One of `choices`; the command's value is the choice's value.
        case choice
        /// On / off; the command's value is "1" / "0".
        case toggle
        /// A button; the command has no value.
        case action
        /// A text the user types and sends; `value` is what the field starts with.
        case text
        /// A line of text, no command.
        case note
        /// Saved things by name (`choices`): the command loads one, `deleteID` deletes one.
        case library
    }

    public struct Control: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var kind: Kind
        public var value: String
        public var choices: [Choice]
        /// A choice's or text's explanation, a note's text.
        public var detail: String?
        public var deleteID: String?
        /// A text's send button ("Set" when nil).
        public var button: String?

        public init(id: String, title: String, kind: Kind, value: String = "", choices: [Choice] = [],
                    detail: String? = nil, deleteID: String? = nil, button: String? = nil) {
            self.id = id
            self.title = title
            self.kind = kind
            self.value = value
            self.choices = choices
            self.detail = detail
            self.deleteID = deleteID
            self.button = button
        }
    }

    public struct Choice: Codable, Equatable, Sendable, Identifiable {
        public var value: String
        public var title: String
        /// Choices with the same group sit in one submenu.
        public var group: String?
        public var id: String { value }

        public init(value: String, title: String, group: String? = nil) {
            self.value = value
            self.title = title
            self.group = group
        }
    }
}
