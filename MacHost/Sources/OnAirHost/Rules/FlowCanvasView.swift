import HostCore
import OnAirFlow
import SwiftUI

/// The scrollable drawing area. Block positions are canvas points; the named "canvas" space is
/// shared by every gesture so a wire dragged from a port lands where the pointer is.
struct FlowCanvasView: View {
    @Bindable var model: FlowEditorModel
    private static let space = "canvas"

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                grid
                // A port has at most one wire, so start block and port name a wire.
                ForEach(model.flow.edges, id: \.wireID) { edge in edgeShape(edge) }
                pendingShape
                ForEach(model.flow.nodes) { node in
                    NodeCardView(model: model, node: node, space: Self.space)
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            .coordinateSpace(name: Self.space)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = nil }
            .dropDestination(for: String.self) { kinds, location in
                guard let kind = kinds.first else { return false }
                return model.addNode(kind, at: CanvasPoint(x: location.x, y: location.y)) != nil
            }
        }
        .focusable()
        .onDeleteCommand { model.removeSelected() }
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
        if let from = model.flow.node(edge.from), let to = model.flow.node(edge.to),
           let kind = model.draft.catalog[from.kind],
           let start = CanvasGeometry.outputAnchor(of: from, port: edge.port, kind: kind) {
            let curve = CanvasGeometry.curve(from: start, to: CanvasGeometry.inputAnchor(of: to))
            let lit = model.highlight.contains(from.id) && model.highlight.contains(to.id)
            WireShape(curve: curve)
                .stroke(lit ? Color.accentColor : Color.white.opacity(0.7), style: StrokeStyle(lineWidth: lit ? 3 : 2, lineCap: .round))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var pendingShape: some View {
        if let wire = model.pending, let from = model.flow.node(wire.from), let kind = model.draft.catalog[from.kind],
           let start = CanvasGeometry.outputAnchor(of: from, port: wire.port, kind: kind) {
            WireShape(curve: CanvasGeometry.curve(from: start, to: wire.tip))
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                .allowsHitTesting(false)
        }
    }
}

extension OnAirFlow.Edge {
    var wireID: String { "\(from.uuidString)/\(port)" }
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

/// One block: title and settings summary, an input dot on the left and an output port per exit.
struct NodeCardView: View {
    @Bindable var model: FlowEditorModel
    let node: Node
    let space: String
    @State private var dragStart: CGPoint?

    var body: some View {
        let kind = model.draft.catalog[node.kind]
        let tint = kind?.tint ?? .action
        let selected = model.selection == node.id
        let lit = model.highlight.contains(node.id)
        let problems = model.issues(for: node.id)

        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind?.title ?? node.kind)
                    .font(.system(.callout, design: .rounded, weight: .semibold)).foregroundStyle(.white)
                let summary = kind.map { Inspector.summary(for: node, kind: $0) } ?? ""
                Text(summary.isEmpty ? " " : summary).font(.caption2).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(width: CanvasGeometry.nodeWidth, height: CanvasGeometry.nodeHeight, alignment: .leading)
            .background(tint.color.opacity(0.85), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.white : (lit ? Color.accentColor : Color.white.opacity(0.35)), lineWidth: selected || lit ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if !problems.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow).padding(5)
                        .help(problems.map(\.message).joined(separator: "\n"))
                }
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(space))
                    .onChanged { value in
                        let start = dragStart ?? CGPoint(x: node.x, y: node.y)
                        dragStart = start
                        model.selection = node.id
                        model.moveNode(node.id, to: CanvasPoint(x: start.x + value.translation.width, y: start.y + value.translation.height))
                    }
                    .onEnded { _ in dragStart = nil })
            .onTapGesture { model.selection = node.id }

            if let kind {
                if CanvasGeometry.acceptsInput(kind) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                        .offset(x: -5, y: CanvasGeometry.nodeHeight / 2 - 5)
                        .accessibilityLabel("Input of \(kind.title)")
                }
                ForEach(kind.ports, id: \.self) { port in
                    if let at = CanvasGeometry.outputAnchor(of: node, port: port, kind: kind) {
                        portHandle(port: port, kind: kind, at: at)
                    }
                }
            }
        }
        .offset(x: node.x, y: node.y)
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
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                .onChanged { value in
                    if model.pending == nil {
                        model.beginConnection(from: node.id, port: port, at: CanvasPoint(x: value.location.x, y: value.location.y))
                    }
                    model.dragConnection(to: CanvasPoint(x: value.location.x, y: value.location.y))
                }
                .onEnded { value in
                    model.endConnection(at: CanvasPoint(x: value.location.x, y: value.location.y))
                })
    }
}
