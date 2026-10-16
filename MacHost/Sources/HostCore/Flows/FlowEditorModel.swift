import Foundation
import Observation
import OnAirFlow

/// The state behind one open rule in the editor. Edits go to a `FlowDraft`; only `save` touches
/// the store, and the store always keeps a draft.
@MainActor @Observable
public final class FlowEditorModel {
    /// A wire being dragged: from an output port to wherever the pointer is.
    public struct PendingConnection: Equatable {
        public let from: UUID
        public let port: String
        public var tip: CanvasPoint
    }

    public private(set) var draft: FlowDraft {
        didSet { links = draft.links; report = draft.report }
    }
    public var selection: UUID? {
        didSet { if selection != nil, selectedLink != nil { selectedLink = nil } }
    }
    /// The link whose picker is open, by `Link.id`. Mutually exclusive with `selection`.
    public var selectedLink: String? {
        didSet { if selectedLink != nil, selection != nil { selection = nil } }
    }
    /// The link projection and the validation report, refreshed once per edit rather than on
    /// every read, so redrawing the canvas (e.g. while a block is dragged) does no validation.
    public private(set) var links: FlowLinks
    public private(set) var report: ValidationReport
    public private(set) var pending: PendingConnection?
    public private(set) var isDirty = false
    /// The rule was on when opened; saving will turn it off until it is enabled again.
    public private(set) var willDisableOnSave: Bool
    /// The last save turned an enabled rule off.
    public private(set) var returnedToDraft = false
    public private(set) var saveError: String?
    public private(set) var dryRun: DryRunResult?
    /// Which dry-run row is highlighted on the canvas.
    public var selectedSample: String?
    /// Optional app name for approval what-ifs.
    public var whatIfApp = ""
    /// Dry runs treat every event as having happened at this time. Nil = the events' own times.
    /// Not part of the rule: setting it is not an edit.
    public var pretendDate: Date?
    /// Not part of the rule: setting either is not an edit. Nil = the dry run leaves that state unknown.
    public var pretendMac: PretendMac?
    public var pretendWatch: Bool?

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let feedSamples: () -> [DryRunSample]

    public init(flow: Flow, store: FlowStore, feedSamples: @escaping () -> [DryRunSample], catalog: Catalog = .v1) {
        let draft = FlowDraft(flow: flow, catalog: catalog)
        self.draft = draft
        self.links = draft.links
        self.report = draft.report
        self.store = store
        self.feedSamples = feedSamples
        self.willDisableOnSave = flow.status == .enabled
    }

    public var flow: Flow { draft.flow }

    /// The blocks the selected dry-run row passed through.
    public var highlight: Set<UUID> {
        dryRun?.rows.first { $0.id == selectedSample }?.visited ?? []
    }

    public func issues(for node: UUID) -> [FlowIssue] { report.issues.filter { $0.node == node } }

    // MARK: blocks

    @discardableResult
    public func addNode(_ kindID: String, at point: CanvasPoint? = nil) -> UUID? {
        guard let id = draft.addNode(kindID, at: point ?? CanvasGeometry.freeSpot(in: draft.flow)) else { return nil }
        selection = id
        edited()
        return id
    }

    /// Position only: it does not change what the rule does, so a dry run stays valid.
    public func moveNode(_ id: UUID, to point: CanvasPoint) {
        draft.moveNode(id, to: point)
        isDirty = true
    }

    @discardableResult
    public func removeSelected() -> Bool {
        if let link = selectedLink {
            let removed = removeLink(link)
            selectedLink = nil
            return removed
        }
        guard let id = selection, draft.removeNode(id) else { return false }
        selection = nil
        edited()
        return true
    }

    public func setParam(_ node: UUID, _ name: String, _ value: Param?) {
        draft.setParam(node, name, value)
        edited()
    }

    public var hasTimeWindow: Bool { flow.nodes.contains { $0.kind == KindID.time } }
    public var hasMacCondition: Bool { flow.nodes.contains { $0.kind == KindID.mac } }
    public var hasWatchCondition: Bool { flow.nodes.contains { $0.kind == KindID.watch } }

    /// Switches one weekday on or off for a Time window. Days are stored in week order; with none
    /// left the setting is removed (an empty list would be invalid).
    public func toggleDay(_ id: UUID, _ day: String) {
        guard let node = flow.node(id), node.kind == KindID.time, TimeWindow.dayNames.contains(day) else { return }
        var days = Set(node.list("days") ?? [])
        if !days.insert(day).inserted { days.remove(day) }
        let ordered = TimeWindow.dayNames.filter(days.contains)
        setParam(id, "days", ordered.isEmpty ? nil : .list(ordered))
    }

    /// "All day" removes the hours; turning it off starts from working hours.
    public func setAllDay(_ id: UUID, _ allDay: Bool) {
        guard let node = flow.node(id), node.kind == KindID.time else { return }
        if allDay {
            setParam(id, "from", nil); setParam(id, "to", nil)
        } else if node.int("from") == nil, node.int("to") == nil {
            setParam(id, "from", .int(9)); setParam(id, "to", .int(18))
        }
    }

    /// Sets what a state does, seeds the timing it needs and removes what it no longer uses.
    /// A behavior that does not fit the flow's scope is ignored. The link's own timer (`after`)
    /// is left alone unless the behavior needs one.
    public func setBehavior(_ id: UUID, _ behavior: StateBehavior) {
        guard behavior.scopes.contains(flow.scope), let node = flow.node(id), node.kind == KindID.state else { return }
        setParam(id, "behavior", behavior == .none ? nil : .choice(behavior.rawValue))
        switch behavior {
        case .hold:
            if node.duration("after") == nil { setParam(id, "after", .duration(900)) }
            setParam(id, "delay", nil); setParam(id, "escalateTo", nil)
        case .remember, .remindLater, .escalate:
            if node.duration("delay") == nil { setParam(id, "delay", .duration(behavior == .remember ? 600 : 60)) }
            if behavior != .escalate { setParam(id, "escalateTo", nil) }
        case .none, .mute:
            setParam(id, "delay", nil); setParam(id, "escalateTo", nil)
        }
    }

    public func rename(_ name: String) {
        draft.rename(name)
        isDirty = true
        saveError = nil
    }

    // MARK: wires

    public func beginConnection(from node: UUID, port: String, at point: CanvasPoint) {
        pending = PendingConnection(from: node, port: port, tip: point)
    }

    public func dragConnection(to point: CanvasPoint) {
        pending?.tip = point
    }

    /// Finishes the drag. True when a link or wire was made; dropping anywhere else changes nothing.
    /// From a place, a drop on a state links to it, and a drop on empty canvas makes a new state
    /// there and links to that. From a rule card's port it makes a wire, as before.
    @discardableResult
    public func endConnection(at point: CanvasPoint) -> Bool {
        guard let wire = pending else { return false }
        pending = nil
        // Rule nodes collapsed into a link are not drawn, so only the cards can be hit.
        var visible = draft.flow
        visible.nodes = links.cards
        let target = CanvasGeometry.inputNode(at: point, in: visible, catalog: draft.catalog, excluding: wire.from)
        guard draft.isPlace(wire.from) else {
            guard let target, draft.connect(from: wire.from, port: wire.port, to: target) else { return false }
            edited()
            return true
        }
        var end = target
        if end == nil, CanvasGeometry.isEmpty(at: point, in: visible) {
            let corner = CanvasPoint(x: point.x - CanvasGeometry.nodeWidth / 2, y: point.y - CanvasGeometry.nodeHeight / 2)
            end = draft.addNode(KindID.state, at: CanvasPoint(x: max(0, corner.x), y: max(0, corner.y)))
            if let end { draft.setParam(end, "name", .string("New state")) }
        }
        guard let end else { return false }
        // A place only links to states; a drop on any other block cancels.
        guard draft.flow.node(end).flatMap({ draft.catalog[$0.kind] })?.category == .state,
              draft.addLink(from: wire.from, to: end) else { return false }
        selectedLink = Link(from: wire.from, port: "next", to: end, rule: nil).id
        edited()
        return true
    }

    public func disconnect(from node: UUID, port: String, to target: UUID? = nil) {
        draft.disconnect(from: node, port: port, to: target)
        edited()
    }

    @discardableResult
    public func setRule(_ linkID: String, kind: String) -> UUID? {
        guard let id = draft.setRule(linkID, kind: kind) else { return nil }
        edited()
        return id
    }

    @discardableResult
    public func setTimer(_ linkID: String, seconds: Double = 300) -> Bool {
        guard draft.setTimer(linkID, seconds: seconds) else { return false }
        edited()
        return true
    }

    public func clearRule(_ linkID: String) { if draft.clearRule(linkID) { edited() } }

    @discardableResult
    public func removeLink(_ linkID: String) -> Bool {
        guard draft.removeLink(linkID) else { return false }
        if selectedLink == linkID { selectedLink = nil }
        edited()
        return true
    }

    // MARK: save and dry run

    /// Stores the rule as a draft. Incomplete rules save fine; they just cannot be enabled.
    @discardableResult
    public func save() -> Bool {
        do {
            try store.save(draft.flow)
            isDirty = false
            saveError = nil
            if willDisableOnSave { returnedToDraft = true; willDisableOnSave = false }
            return true
        } catch {
            saveError = "Couldn't save the rule"
            return false
        }
    }

    public func runDryRun() {
        let app = whatIfApp.trimmingCharacters(in: .whitespacesAndNewlines)
        let samples = draft.flow.scope == .feed
            ? feedSamples()
            : DryRunSample.approvalWhatIfs(app: app.isEmpty ? nil : app, catalog: draft.catalog)
        let result = DryRun.run(draft.flow, samples: samples, catalog: draft.catalog,
                               pretendNow: pretendDate, pretendMac: pretendMac, pretendWatch: pretendWatch)
        dryRun = result
        selectedSample = result.rows.first { $0.matched }?.id ?? result.rows.first?.id
    }

    /// Something that changes what the rule does: an old dry run no longer describes it.
    private func edited() {
        isDirty = true
        dryRun = nil
        selectedSample = nil
        saveError = nil
    }
}
