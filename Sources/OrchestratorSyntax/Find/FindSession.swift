import AppKit
import Combine
import OrchestratorShared

/// One viewer's searchable surface: the editor, a rendering (table, tree,
/// Markdown, PDF) or a diff. Each finds in its own content, highlights
/// every match, marks the current one and scrolls to it.
@MainActor
public protocol FindEngine: AnyObject {
    /// Editable content: the bar offers Replace / Replace All.
    var canReplace: Bool { get }
    /// A one-line selection, to seed the query when the bar opens (and for
    /// Use Selection for Find, ⌘E).
    var selectionForFind: String? { get }
    /// Search again. `matcher` is nil for an empty or invalid query: clear
    /// the highlights and report nothing. `.typing` lands on the first
    /// match at or after where the search started; `.refresh` (the content
    /// changed, the bar reopened) stays on the current match, or the one
    /// after where it was. Report through `FindSession.report`.
    func search(_ matcher: TextMatcher?, mode: FindSearchMode)
    /// The next / previous match, wrapping at the ends.
    func step(forward: Bool)
    /// Replace the current match (or move to the next one when none is
    /// current yet), then go to the next.
    func replaceCurrent(_ matcher: TextMatcher, with replacement: String)
    func replaceAll(_ matcher: TextMatcher, with replacement: String)
    /// The bar closed: drop the highlights (the current match stays
    /// selected where the content has a selection).
    func endFind()
    /// Focus back on the content, after the bar closes.
    func focusContent()
}

public enum FindSearchMode: Sendable {
    case typing
    case refresh
}

/// The find bar's state for one file viewer, shared by its panes: the
/// query, the toggles and the replacement survive closing the bar,
/// switching panes and opening another file (the next ⌘F starts from
/// them, as in VS Code and JetBrains). The bar shows over one pane at a
/// time (`pane`), and that pane's engine does the searching.
///
/// Engines report from AppKit and WebKit callbacks, some inside SwiftUI
/// updates, so `report` publishes a tick later.
@MainActor
public final class FindSession: ObservableObject {
    public enum Pane: Hashable, Sendable {
        /// The text editor.
        case text
        /// The rendering beside or instead of the text: the CSV table, the
        /// JSON tree, the Markdown page, the PDF.
        case rendered
        /// The file's diff.
        case diff
    }

    public enum Status: Equatable, Sendable {
        /// Empty query.
        case idle
        /// `index` is 1-based, 0 when no match is current.
        case matches(index: Int, total: Int, capped: Bool)
        case invalidPattern
    }

    @Published public private(set) var isOpen = false
    /// Where the bar shows.
    @Published public private(set) var pane: Pane?
    @Published public var showsReplace = false
    @Published public private(set) var query = TextFindQuery()
    @Published public var replacement = ""
    @Published public private(set) var status: Status = .idle
    /// Bumped to put the focus in the query field (⌘F while open too).
    @Published public private(set) var focusRequest = 0
    /// Bumped to focus the replacement field (⌥⌘F).
    @Published public private(set) var replaceFocusRequest = 0

    /// The last pane the bar showed over, for ⌘F with the focus outside
    /// every pane.
    public private(set) var lastPane: Pane?
    public private(set) var matcher: TextMatcher?

    private var engines: [Pane: WeakEngine] = [:]
    private var pendingStatus: Status?

    public init() {}

    // MARK: Engines

    /// Each pane's engine registers on every update (cheap); a recreated
    /// view replaces its predecessor.
    public func register(_ engine: FindEngine, for pane: Pane) {
        if engines[pane]?.engine !== engine { engines[pane] = WeakEngine(engine: engine) }
    }

    public func engine(for pane: Pane) -> FindEngine? {
        engines[pane]?.engine
    }

    /// The engine the bar drives.
    public var activeEngine: FindEngine? {
        pane.flatMap(engine(for:))
    }

    /// Whether `engine` is the one the bar drives (it should highlight).
    public func isActive(_ engine: FindEngine) -> Bool {
        isOpen && activeEngine === engine
    }

    public var canReplace: Bool { activeEngine?.canReplace ?? false }

    // MARK: Bar

    /// ⌘F (or ⌥⌘F with `replace`) in `pane`: opens the bar there, seeded
    /// with a one-line selection, or refocuses it when it's already open.
    public func open(_ pane: Pane, replace: Bool = false) {
        guard let engine = engine(for: pane) else { return NSSound.beep() }
        let moving = !isOpen || self.pane != pane
        if moving, isOpen { activeEngine?.endFind() }
        var seeded = false
        if let selected = engine.selectionForFind, !selected.isEmpty, selected != query.text {
            query.text = selected
            recompile()
            seeded = true
        }
        if replace, engine.canReplace { showsReplace = true }
        self.pane = pane
        lastPane = pane
        isOpen = true
        if replace, engine.canReplace { replaceFocusRequest += 1 } else { focusRequest += 1 }
        // A seeded query starts at the selection; reopening shows the
        // last query's matches from where the content is.
        if seeded {
            engine.search(matcher, mode: .typing)
        } else if moving {
            engine.search(matcher, mode: .refresh)
        }
        if matcher == nil { status = query.isEmpty ? .idle : .invalidPattern }
    }

    public func close() {
        guard isOpen else { return }
        let engine = activeEngine
        isOpen = false
        engine?.endFind()
        engine?.focusContent()
    }

    /// The bar's own pane went away (another view mode, another file).
    public func dismiss(ifIn pane: Pane) {
        guard isOpen, self.pane == pane else { return }
        isOpen = false
        activeEngine?.endFind()
    }

    /// Another file: the bar closes, the query stays for the next ⌘F.
    public func reset() {
        guard isOpen else { return }
        activeEngine?.endFind()
        isOpen = false
    }

    // MARK: Query

    public func setQuery(_ query: TextFindQuery) {
        guard query != self.query else { return }
        self.query = query
        recompile()
        activeEngine?.search(matcher, mode: .typing)
        if matcher == nil { status = query.isEmpty ? .idle : .invalidPattern }
    }

    /// ⌘E: the selection becomes the query, without opening the bar.
    public func useSelection(in pane: Pane) {
        guard let selected = engine(for: pane)?.selectionForFind, !selected.isEmpty else { return NSSound.beep() }
        query.text = selected
        recompile()
        lastPane = pane
        if isOpen { activeEngine?.search(matcher, mode: .typing) }
    }

    private func recompile() {
        switch TextMatcher.compile(query) {
        case .success(let compiled): matcher = compiled
        case .failure: matcher = nil
        }
    }

    // MARK: Steps

    public func next() { step(forward: true) }
    public func previous() { step(forward: false) }

    /// ⌘G with the bar closed steps with the last query in the last pane,
    /// as in every Mac editor.
    public func step(forward: Bool, in pane: Pane? = nil) {
        if !isOpen, let pane, matcher != nil, let engine = engine(for: pane) {
            self.pane = pane
            lastPane = pane
            isOpen = true
            engine.search(matcher, mode: .refresh)
        }
        guard isOpen, matcher != nil else { return NSSound.beep() }
        activeEngine?.step(forward: forward)
    }

    public func replaceCurrent() {
        guard isOpen, let matcher, let engine = activeEngine, engine.canReplace else { return NSSound.beep() }
        engine.replaceCurrent(matcher, with: replacement)
    }

    public func replaceAll() {
        guard isOpen, let matcher, let engine = activeEngine, engine.canReplace else { return NSSound.beep() }
        engine.replaceAll(matcher, with: replacement)
    }

    // MARK: Reports

    /// An engine's count, published a tick later (engines report from
    /// inside view updates).
    public func report(index: Int, total: Int, capped: Bool) {
        publish(matcher == nil ? (query.isEmpty ? .idle : .invalidPattern) : .matches(index: index, total: total, capped: capped))
    }

    private func publish(_ status: Status) {
        let scheduled = pendingStatus != nil
        pendingStatus = status
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending = self.pendingStatus else { return }
            self.pendingStatus = nil
            if self.status != pending { self.status = pending }
        }
    }

    private struct WeakEngine {
        weak var engine: FindEngine?
    }
}

/// An AppKit view that belongs to one pane of a find session: ⌘F with the
/// focus inside it opens the bar over that pane (`FindKeyCatcher`).
@MainActor
public protocol FindPaneView: NSView {
    var findSession: FindSession? { get }
    var findPane: FindSession.Pane { get }
}

extension NSView {
    /// The nearest `FindPaneView` at or above this view.
    @MainActor
    var enclosingFindPane: FindPaneView? {
        var view: NSView? = self
        while let current = view {
            if let pane = current as? FindPaneView, pane.findSession != nil { return pane }
            view = current.superview
        }
        return nil
    }
}

/// Edit ▸ Find menu actions (`performTextFinderAction` /
/// `performFindPanelAction`, tagged with an `NSTextFinder.Action`) on a
/// pane view, routed to its session.
@MainActor
public enum FindMenuAction {
    public static func perform(_ sender: Any?, session: FindSession, pane: FindSession.Pane) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        switch NSTextFinder.Action(rawValue: tag) {
        case .showReplaceInterface?, .replace?, .replaceAll?, .replaceAndFind?:
            session.open(pane, replace: true)
        case .nextMatch?:
            session.step(forward: true, in: pane)
        case .previousMatch?:
            session.step(forward: false, in: pane)
        case .setSearchString?:
            session.useSelection(in: pane)
        case .hideFindInterface?, .hideReplaceInterface?:
            session.close()
        default:
            session.open(pane)
        }
    }
}
