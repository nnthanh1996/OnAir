import HostCore
import OnAirFlow
import SwiftUI

/// A block being dragged: where it is shown, kept in the view until the drag ends.
struct NodeDrag: Equatable {
    let id: UUID
    var translation: CGSize
}

/// The scrollable drawing area. Block positions are canvas points; the named "canvas" space is
/// shared by every gesture so a wire dragged from a port lands where the pointer is.
///
/// Places (the trigger and states) are joined by links that carry their rule on a chip. Rule nodes
/// that do not fit a link (older and AI-made flows) stay cards joined by port wires.
struct FlowCanvasView: View {
    @Bindable var model: FlowEditorModel
    private static let space = "canvas"
    /// The block being dragged. The model hears about it once, on release.
    @State private var drag: NodeDrag?

    var body: some View {
        let projection = model.links
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                grid
                ForEach(projection.wires, id: \.wireID) { edge in edgeShape(edge) }
                ForEach(projection.links) { link in
                    LinkView(model: model, link: link, shown: shown)
                }
                pendingShape
                ForEach(projection.cards) { node in
                    NodeCardView(model: model, node: shown(node), space: Self.space,
                                 onDrag: { drag = NodeDrag(id: node.id, translation: $0) },
                                 onDrop: { t in
                                     drag = nil
                                     if let n = model.flow.node(node.id) {
                                         model.moveNode(node.id, to: CanvasPoint(x: n.x + t.width, y: n.y + t.height))
                                     }
                                 })
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            .coordinateSpace(name: Self.space)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = nil; model.selectedLink = nil }
        }
        .focusable()
        .onDeleteCommand { model.removeSelected() }
    }

    /// `node` where it is drawn: moved by the drag while it is the one being dragged.
    private func shown(_ node: Node) -> Node {
        guard let drag, drag.id == node.id else { return node }
        var moved = node
        moved.x += drag.translation.width
        moved.y += drag.translation.height
        return moved
    }

    /// Where a wire leaves `node`: a place has one handle mid-right, a card one per port.
    private func start(of node: Node, port: String) -> CanvasPoint? {
        if model.draft.isPlace(node.id) { return CanvasGeometry.linkStart(of: node) }
        guard let kind = model.draft.catalog[node.kind] else { return nil }
        return CanvasGeometry.outputAnchor(of: node, port: port, kind: kind)
    }

    private var canvasSize: CGSize {
        let right = model.flow.nodes.map(\.x).max() ?? 0, bottom = model.flow.nodes.map(\.y).max() ?? 0
        return CGSize(width: max(1200, right + CanvasGeometry.nodeWidth + 400), height: max(800, bottom + 400))
    }

    private var grid: some View {
        Canvas { context, size in
            var x = 0.0
            while x < size.width {
                var y = 0.0
                while y < size.height {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.25)))
                    y += CanvasGeometry.grid * 2
                }
                x += CanvasGeometry.grid * 2
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func edgeShape(_ edge: OnAirFlow.Edge) -> some View {
        if let from = model.flow.node(edge.from).map(shown), let to = model.flow.node(edge.to).map(shown),
           let start = start(of: from, port: edge.port) {
            let curve = CanvasGeometry.curve(from: start, to: CanvasGeometry.inputAnchor(of: to))
            let lit = model.highlight.contains(from.id) && model.highlight.contains(to.id)
            WireShape(curve: curve)
                .stroke(lit ? Color.accentColor : Color.white.opacity(0.7), style: StrokeStyle(lineWidth: lit ? 3 : 2, lineCap: .round))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var pendingShape: some View {
        if let wire = model.pending, let from = model.flow.node(wire.from).map(shown),
           let start = start(of: from, port: wire.port) {
            WireShape(curve: CanvasGeometry.curve(from: start, to: wire.tip))
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                .allowsHitTesting(false)
        }
    }
}

extension OnAirFlow.Edge {
    /// Fan-out lets a port repeat, so the target is part of a wire's identity.
    var wireID: String { "\(from.uuidString)/\(port)/\(to.uuidString)" }
}

/// A link between two places: a curve, dashed until it has a rule, with its chip at the middle.
private struct LinkView: View {
    @Bindable var model: FlowEditorModel
    let link: OnAirFlow.Link
    let shown: (Node) -> Node

    var body: some View {
        if let from = model.flow.node(link.from).map(shown), let to = model.flow.node(link.to).map(shown) {
            let curve = CanvasGeometry.curve(from: CanvasGeometry.linkStart(of: from), to: CanvasGeometry.inputAnchor(of: to))
            let mid = CanvasGeometry.midpoint(of: curve)
            let lit = model.highlight.contains(from.id) && model.highlight.contains(to.id)
                && (link.rule.map { model.highlight.contains($0.id) } ?? true)
            let open = link.rule == nil && link.port != "timeout"
            ZStack(alignment: .topLeading) {
                WireShape(curve: curve)
                    .stroke(lit ? Color.accentColor : Color.white.opacity(0.7),
                            style: StrokeStyle(lineWidth: lit ? 3 : 2, lineCap: .round, dash: open ? [6, 5] : []))
                    .allowsHitTesting(false)
                LinkChipView(model: model, link: link)
                    .position(x: mid.x, y: mid.y)
            }
        }
    }
}

struct WireShape: Shape {
    let curve: CanvasCurve
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: curve.start.x, y: curve.start.y))
        path.addCurve(to: CGPoint(x: curve.end.x, y: curve.end.y),
                      control1: CGPoint(x: curve.control1.x, y: curve.control1.y),
                      control2: CGPoint(x: curve.control2.x, y: curve.control2.y))
        return path
    }
}

/// One block: title and settings summary, an input dot on the left, and on the right either one
/// link handle (a place) or an output port per exit (a rule card).
struct NodeCardView: View {
    @Bindable var model: FlowEditorModel
    let node: Node
    let space: String
    let onDrag: (CGSize) -> Void
    let onDrop: (CGSize) -> Void
    @GestureState private var live: CGSize = .zero

    var body: some View {
        let kind = model.draft.catalog[node.kind]
        let tint = kind?.tint ?? .action
        let selected = model.selection == node.id
        let lit = model.highlight.contains(node.id)
        let problems = model.issues(for: node.id)

        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind?.title ?? node.kind)
                    .font(.system(.callout, design: .rounded, weight: .semibold)).foregroundStyle(.primary)
                let summary = kind.map { Inspector.summary(for: node, kind: $0) } ?? ""
                Text(BehaviorText.summary(for: node) ?? (summary.isEmpty ? " " : summary))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(width: CanvasGeometry.nodeWidth, height: CanvasGeometry.nodeHeight, alignment: .leading)
            .background(tint.color.opacity(0.35), in: .rect(cornerRadius: 14))
            .skyGlass(in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.accentColor : (lit ? Color.accentColor : Color.white.opacity(0.35)), lineWidth: selected || lit ? 3 : 1))
            .shadow(color: .accentColor.opacity(selected ? 0.5 : 0), radius: 8)
            .overlay(alignment: .topLeading) {
                if !problems.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow).padding(5)
                        .help(problems.map(\.message).joined(separator: "\n"))
                }
            }
            .overlay(alignment: .topTrailing) {
                if let badge = BehaviorText.badge(for: node) {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.primary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .skyGlass(in: .capsule)
                        .offset(x: -6, y: -8)
                        .accessibilityLabel("Behavior: \(badge.capitalized)")
                }
            }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                    .updating($live) { value, state, _ in state = value.translation }
                    .onChanged { _ in if model.selection != node.id { model.selection = node.id } }
                    .onEnded { onDrop($0.translation) })
            // A cancelled drag never ends, but `live` still resets to zero: that releases the block.
            .onChange(of: live) { _, translation in onDrag(translation) }
            .onTapGesture { model.selection = node.id }

            if let kind {
                if CanvasGeometry.acceptsInput(kind) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                        .offset(x: -5, y: CanvasGeometry.nodeHeight / 2 - 5)
                        .accessibilityLabel("Input of \(kind.title)")
                }
                if model.draft.isPlace(node.id) {
                    linkHandle(kind: kind)
                } else {
                    ForEach(kind.ports, id: \.self) { port in
                        if let at = CanvasGeometry.outputAnchor(of: node, port: port, kind: kind) {
                            portHandle(port: port, kind: kind, at: at)
                        }
                    }
                }
            }
        }
        .offset(x: node.x, y: node.y)
    }

    /// A place has one handle, mid-right: drag it to another block to link the two.
    private func linkHandle(kind: NodeKind) -> some View {
        Circle().fill(.white).overlay(Circle().strokeBorder(kind.tint.color, lineWidth: 2)).frame(width: 16, height: 16)
            .padding(4)
            .contentShape(Rectangle())
            .offset(x: CanvasGeometry.nodeWidth - 12, y: CanvasGeometry.nodeHeight / 2 - 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Drag to another block to link")
            .gesture(connectionDrag(port: "next"))
    }

    private func connectionDrag(port: String) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .onChanged { value in
                if model.pending == nil {
                    model.beginConnection(from: node.id, port: port, at: CanvasPoint(x: value.location.x, y: value.location.y))
                }
                model.dragConnection(to: CanvasPoint(x: value.location.x, y: value.location.y))
            }
            .onEnded { value in
                model.endConnection(at: CanvasPoint(x: value.location.x, y: value.location.y))
            }
    }

    /// Ports sit just outside the right edge and carry their own drag, so dragging a port draws a
    /// wire while dragging the card body moves the block.
    private func portHandle(port: String, kind: NodeKind, at: CanvasPoint) -> some View {
        HStack(spacing: 4) {
            if kind.ports.count > 1 {
                Text(port).font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            Circle().fill(.white).overlay(Circle().strokeBorder(kind.tint.color, lineWidth: 2)).frame(width: 14, height: 14)
        }
        .padding(4)
        .contentShape(Rectangle())
        .offset(x: CanvasGeometry.nodeWidth - (kind.ports.count > 1 ? 30 : 11) , y: at.y - node.y - 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("“\(port)” output of \(kind.title)")
        .accessibilityHint("Drag to another block to connect")
        .gesture(connectionDrag(port: port))
    }
}
