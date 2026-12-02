import Combine
import Foundation
import OrchestratorProjectDocs
import SwiftUI

/// What the Features page needs from the rest of the app.
struct FeaturesServices {
    /// Sends the operator's comment or reply to the agent beside the page, else the owner.
    var delivery: CommentDelivery
    /// The sidebar title of an agent session; nil when it is closed.
    var agentName: @MainActor (UUID) -> String?
    /// The agent terminal shown beside the page (the project's selected agent); nil = none,
    /// and comments go to the feature's owner.
    var activeAgent: @MainActor () -> UUID? = { nil }

    /// The app's delivery, without agent names (`LibraryDetailRouter` adds them).
    @MainActor static var live: FeaturesServices {
        FeaturesServices(delivery: ProjectDocsWiring.commentDelivery, agentName: { _ in nil })
    }
}

extension EnvironmentValues {
    /// Set by `LibraryDetailRouter`; nil falls back to `FeaturesServices.live`.
    @Entry var featuresServices: FeaturesServices?
}

/// The Features page's state: the list, the picked feature's tabs, threads and comments, and
/// the comment actions. Where the operator is (picked feature, tab, thread, comment mode) stays
/// in `ProjectDocsNavigation`; this reads it and re-publishes its changes.
///
/// Files are read and written off main; `loadRows` / `loadDetail` are called from `.task`.
@MainActor
final class FeaturesModel: ObservableObject {
    struct Notice: Equatable {
        let text: String
        var isError = false
    }

    /// The comment to scroll to and flash, once its page is on show.
    struct Focus: Equatable {
        let comment: DocComment
        let token: Int
    }

    let projectID: UUID
    let docs: URL
    let navigation: ProjectDocsNavigation
    private let services: FeaturesServices
    private var forwarding: AnyCancellable?
    private var tokens = 0

    /// Every feature, newest first; nil until the first read is back.
    @Published private(set) var rows: [FeatureRow]?
    /// The picked feature's files; nil or another feature's while it is being read.
    @Published private(set) var detail: FeatureDetail?
    /// What the last comment action did (sent to an agent, waiting, refused).
    @Published var notice: Notice?
    /// The New feature sheet.
    @Published var isCreating = false
    @Published var createError: String?
    /// The comment whose deletion waits for a confirmation.
    @Published var pendingDelete: DocComment?
    /// The comment a reply is being typed under, and its text.
    @Published var replyingTo: String?
    @Published var replyText = ""
    @Published private(set) var focus: Focus?
    /// The comment the panel scrolls to (its marker was clicked on the page).
    @Published private(set) var panelFocus: String?
    /// The revision pages stay on while a comment is being typed in one, so a file change
    /// doesn't reload the page under the composer.
    @Published private(set) var heldRevision: Int?
    /// Whether saving a comment opens the Comments panel (not where the panel would hide the page).
    var opensPanelOnSave = true

    init(projectID: UUID, docs: URL, navigation: ProjectDocsNavigation, services: FeaturesServices) {
        self.projectID = projectID
        self.docs = docs
        self.navigation = navigation
        self.services = services
        forwarding = navigation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// A binding to a field of the project's navigation.
    func binding<Value>(_ keyPath: ReferenceWritableKeyPath<ProjectDocsNavigation, Value>) -> Binding<Value> {
        let navigation = self.navigation
        return Binding(get: { navigation[keyPath: keyPath] }, set: { navigation[keyPath: keyPath] = $0 })
    }

    // MARK: - The list

    /// The rows the filter and "show done" leave.
    var visibleRows: [FeatureRow] {
        let words = navigation.featureQuery.lowercased().split(whereSeparator: \.isWhitespace)
        return (rows ?? []).filter { row in
            guard navigation.showsDoneFeatures || !row.feature.isDone else { return false }
            let text = "\(row.feature.id) \(row.feature.title) \(row.feature.status)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var doneCount: Int { (rows ?? []).filter(\.feature.isDone).count }

    /// The picked feature, whether the filter lists it or not; else the first one listed.
    var feature: Feature? {
        guard let rows else { return nil }
        if let id = navigation.featureID, let row = rows.first(where: { $0.id == id }) { return row.feature }
        return (visibleRows.first ?? rows.first)?.feature
    }

    func agentName(_ session: UUID?) -> String? {
        session.flatMap { services.agentName($0) }
    }

    func pick(feature id: String) {
        navigation.featureID = id
        navigation.showsFeatureList = false
    }

    // MARK: - The picked feature

    var tabs: [FeatureTab] {
        guard let detail, detail.id == feature?.id else { return [] }
        return detail.tabs
    }

    /// The picked tab, else the first one that has its file.
    var tab: FeatureTab? {
        guard let feature else { return nil }
        let tabs = self.tabs
        return tabs.first { $0.id == navigation.tab(of: feature.id) } ?? tabs.first { !$0.isMissing } ?? tabs.first
    }

    /// A file of the feature that no tab shows, opened by a link.
    var looseFile: String? {
        feature.flatMap { navigation.featureFiles[$0.id] }
    }

    func pick(tab id: String) {
        guard let feature else { return }
        navigation.pick(tab: id, of: feature.id)
    }

    func screen(of tab: FeatureTab) -> DesignScreen? {
        guard let feature else { return nil }
        return tab.screens.first { $0.file == navigation.designScreens[feature.id] } ?? tab.screens.first
    }

    func pick(screen file: String) {
        guard let feature else { return }
        navigation.designScreens[feature.id] = file
    }

    var threads: [IssueThread] {
        guard let detail, detail.id == feature?.id else { return [] }
        return detail.threads
    }

    /// The picked thread of Resolved issues, else the first (an open one when there is one).
    var thread: IssueThread? {
        guard let feature else { return nil }
        let threads = self.threads
        return threads.first { $0.id == navigation.featureThreads[feature.id] } ?? threads.first
    }

    func pick(thread id: String) {
        guard let feature else { return }
        navigation.featureThreads[feature.id] = id
    }

    var taskSummary: TaskSummary? {
        guard let detail, detail.id == feature?.id else { return nil }
        return detail.tasks
    }

    // MARK: - Comments

    var comments: [DocComment] {
        guard let detail, detail.id == feature?.id else { return [] }
        return detail.comments
    }

    var openComments: [DocComment] { comments.filter(\.isOpen) }
    var resolvedComments: [DocComment] { comments.filter { !$0.isOpen } }

    // MARK: - Loading

    func loadRows() async {
        let (docs, project, owners) = (self.docs, projectID, services.delivery.owners)
        let loaded = await Task.detached(priority: .userInitiated) {
            FeaturesLoader.rows(docs: docs, project: project, owners: owners)
        }.value
        if rows != loaded { rows = loaded }
    }

    func loadDetail() async {
        guard let id = feature?.id else {
            if detail != nil { detail = nil }
            return
        }
        let docs = self.docs
        let loaded = await Task.detached(priority: .userInitiated) { FeaturesLoader.detail(docs: docs, feature: id) }.value
        guard feature?.id == id else { return }
        if detail != loaded { detail = loaded }
    }

    func reload() async {
        await loadRows()
        await loadDetail()
    }

    // MARK: - New feature

    /// Creates `features/<id>/` from the template and shows it. The name gives the id.
    @discardableResult
    func createFeature(name: String) async -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = FeaturesLoader.featureID(fromName: title)
        guard !id.isEmpty else {
            createError = "Give the feature a name with letters or digits."
            return false
        }
        let docs = self.docs
        let result: Result<Void, Error> = await Task.detached {
            let catalog = FeatureCatalog(docs: docs)
            if catalog.feature(id) != nil { return .failure(FeatureExists(id: id)) }
            return Result { _ = try catalog.create(feature: id, title: title == id ? nil : title) }
        }.value
        switch result {
        case .success:
            createError = nil
            isCreating = false
            navigation.featureID = id
            await reload()
            return true
        case .failure(let error):
            createError = Self.words(error)
            return false
        }
    }

    private struct FeatureExists: LocalizedError {
        let id: String
        var errorDescription: String? { "There is a feature folder named \(id) already." }
    }

    // MARK: - Done by hand

    /// Marks the feature done (its old status kept, to come back to) or not done, in its
    /// `feature.md`; the auto-commit takes it from there.
    func setDone(_ done: Bool, feature id: String) async {
        let docs = self.docs
        let result = await Task.detached { Result { try FeatureCatalog(docs: docs).setDone(done, feature: id) } }.value
        switch result {
        case .success(let feature):
            notice = Notice(text: done ? "Marked \(feature.title) done" : "\(feature.title) is back to \(feature.status)")
        case .failure(let error):
            notice = Notice(text: Self.words(error), isError: true)
        }
        await reload()
    }

    // MARK: - Comment actions

    /// Saves the operator's comment and sends it to the feature's owner agent.
    @discardableResult
    func addComment(anchor: CommentAnchor, body: String) async -> Bool {
        guard let feature = feature?.id else { return false }
        let store = CommentStore(docs: docs)
        let result = await Task.detached { Result { try store.add(feature: feature, anchor: anchor, body: body) } }.value
        switch result {
        case .success(let comment):
            await deliver(comment, feature: feature)
            if opensPanelOnSave, !navigation.showsComments { navigation.showsComments = true }
            await reload()
            return true
        case .failure(let error):
            notice = Notice(text: Self.words(error), isError: true)
            return false
        }
    }

    /// Saves the operator's reply under a comment and sends it to the owner agent.
    @discardableResult
    func reply(to id: String, text: String) async -> Bool {
        guard let feature = feature?.id else { return false }
        let store = CommentStore(docs: docs)
        let result = await Task.detached {
            Result { try store.reply(feature: feature, id: id, text: text, author: CommentStore.operatorAuthor) }
        }.value
        switch result {
        case .success(let comment):
            if replyingTo == id {
                replyingTo = nil
                replyText = ""
            }
            await deliver(comment, feature: feature)
            await reload()
            return true
        case .failure(let error):
            notice = Notice(text: Self.words(error), isError: true)
            return false
        }
    }

    func resolve(_ id: String) async {
        await change { store, feature in _ = try store.resolve(feature: feature, id: id) }
    }

    func reopen(_ id: String) async {
        await change { store, feature in _ = try store.reopen(feature: feature, id: id) }
    }

    func delete(_ id: String) async {
        await change { store, feature in try store.delete(feature: feature, id: id) }
        if pendingDelete?.id == id { pendingDelete = nil }
    }

    private func change(_ work: @escaping @Sendable (CommentStore, String) throws -> Void) async {
        guard let feature = feature?.id else { return }
        let store = CommentStore(docs: docs)
        let result = await Task.detached { Result { try work(store, feature) } }.value
        if case .failure(let error) = result { notice = Notice(text: Self.words(error), isError: true) }
        await reload()
    }

    private func deliver(_ comment: DocComment, feature: String) async {
        switch await services.delivery.deliver(comment: comment, feature: feature, project: projectID, to: services.activeAgent()) {
        case .sent(let session):
            notice = Notice(text: "Sent to \(services.agentName(session) ?? "the feature's agent")")
        case .noOwner:
            notice = Notice(text: "Waiting: no agent has claimed this feature")
        case .ownerGone:
            notice = Notice(text: "Waiting: the agent that claimed this feature is closed")
        }
    }

    private static func words(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Showing a comment on its page

    /// Switches to the comment's tab (its screen, its thread) and asks the page to scroll to
    /// what it points at and flash it.
    func show(_ comment: DocComment) {
        guard let feature = feature?.id else { return }
        let anchor = comment.anchor
        if let tab = anchor.tab, !tab.isEmpty {
            guard tabs.contains(where: { $0.id == tab }) else {
                notice = Notice(text: "\(comment.id) points at \(tab), which is no longer a tab of this feature", isError: true)
                return
            }
            navigation.pick(tab: tab, of: feature)
            if let screen = anchor.screen, !screen.isEmpty { navigation.designScreens[feature] = screen }
            if tab == FeatureTab.Kind.issues.rawValue, let thread = Self.thread(for: anchor, in: threads) {
                navigation.featureThreads[feature] = thread.id
            }
        }
        tokens += 1
        focus = Focus(comment: comment, token: tokens)
    }

    /// Shows the comment the navigation asks for (`commentToShow`), once its feature's comments are read.
    func showRequestedComment() {
        guard let id = navigation.commentToShow, let detail, detail.id == feature?.id else { return }
        navigation.commentToShow = nil
        if let comment = detail.comments.first(where: { $0.id == id }) {
            if !navigation.showsComments { navigation.showsComments = true }
            show(comment)
        }
    }

    /// The thread a comment on Resolved issues sits in: by its heading, else by its text.
    static func thread(for anchor: CommentAnchor, in threads: [IssueThread]) -> IssueThread? {
        if let heading = anchor.heading, let thread = threads.first(where: { $0.id == heading }) { return thread }
        guard let text = anchor.text, !text.isEmpty else { return nil }
        let probe = String(text.prefix(40))
        return threads.first { $0.markdown.contains(probe) }
    }

    /// The page showed the comment's anchor (or says it is gone).
    func settleFocus(token: Int, found: Bool) {
        guard let focus, focus.token == token else { return }
        self.focus = nil
        if !found {
            notice = Notice(text: "What \(focus.comment.id) pointed at is no longer on the page", isError: true)
        }
    }

    /// A marker on the page was clicked: open the panel on that comment.
    func open(comment id: String) {
        if !navigation.showsComments { navigation.showsComments = true }
        if comments.first(where: { $0.id == id })?.isOpen == false { navigation.showsResolvedComments = true }
        panelFocus = id
    }

    func clearPanelFocus() {
        if panelFocus != nil { panelFocus = nil }
    }

    /// A page opened or closed its composer.
    func composing(_ open: Bool, revision: Int) {
        if open {
            if heldRevision == nil { heldRevision = revision }
        } else if heldRevision != nil {
            heldRevision = nil
        }
    }
}
