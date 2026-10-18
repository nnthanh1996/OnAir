# OnAir rule flows: link-based editor (amendment)

Date: 2026-10-12
Status: draft, awaiting review
Amends: `2026-10-09-rule-flows-design.md` (Canvas UI section only)

## Purpose

Today you build a rule by adding condition and action blocks and wiring their yes/no ports. That is slow and hard to read. The new editor works like a Jira workflow: the canvas holds **places** (the trigger and states). You **drag a link from one place to another**, then **pick a condition or an action from a list on the link**. A link without a pick always passes.

Design: Brilliant canvas "OnAir — Flight UI redesign", frame "Frame 691" (approved 2026-10-12).

Also fixed here: clicking a palette entry now adds a block, and dragging a block is smooth.

### Decision: the stored flow does not change

A link is a **view** over the existing flow JSON, not a new data model. The validator, `FlowSpec` (AI authoring), dry run, `flows.json` and the draft-only trust boundary stay as they are. Only the engine gains one rule (fan-out, below) and the editor changes.

## Model

A **place** is a node of category trigger or state (`state.named`, `state.any`). A **rule node** is a condition or action node. Both stay in `Flow.nodes`.

A **link** is a path from a place to a place:

- no rule: one edge `from → to`;
- with a rule: `from → rule node → to`, using the rule node's `yes` port (condition) or `next` port (action). The rule node's `no` port is unused.

`FlowLinks.project(flow, catalog)` (pure, in `OnAirFlow`) returns `links: [Link]` and `cards: [Node]`:

- `Link { id, from, port, to, rule: Node? }`, where `id` is stable (the `from` place, `port` and `to`).
- A rule node is **collapsed into its link** when it has exactly one inbound edge from a place, exactly one outbound edge (`yes` or `next`) to a place, and no `no` edge.
- Everything else (an AI flow that branches on `no`, chains rules, or fans in) is **not collapsed**. Its rule nodes stay visible as cards with their ports, wired as before. Old and AI-made flows therefore open and run unchanged.
- A collapsed rule node's canvas position is not used. The chip sits at the middle of the link.

`FlowDraft` gains link operations that keep the flow sound, the way its block operations do:

- `link(from:port:to:)` draws a plain link. Default port: `next`; from a state that already has a plain `next` link, a further link is allowed (see fan-out). `timeout` is only chosen by the "Time passed" rule.
- `setRule(link, kind, params)` replaces the link's rule: removes the old rule node, inserts the new one between the endpoints. Fails (changes nothing) for a kind not allowed in the flow's scope, or "Time passed" from a source that is not a named state, or when that state already has a timeout link.
- `clearRule(link)` turns it back into a plain link.
- `removeLink(link)` removes the edges and the rule node.
- `removeNode(place)` also removes the links touching it and their rule nodes.
- Dropping a link on empty canvas creates a new named state there and links to it.

"Time passed" is not a catalog kind. It sets the source state's `after` duration and puts the link on the `timeout` port. Clearing the rule removes the `after` value and moves the link to `next`.

## Engine: fan-out

A place may have several outgoing links on one port (Jira: many transitions from one status). The engine tries them in the order of `Flow.edges`.

At `(current, port)` it walks the candidate edges in order:

1. If the target is not a condition, take the edge.
2. If it is a condition that matches, take the edge (continue out of its `yes` port).
3. If it does not match and the condition has a `no` edge, take the `no` branch. This is today's behavior.
4. If it does not match and has no `no` edge, try the next candidate.
5. No candidate left: normal end (no match).

With one candidate per port this is identical to today, so existing flows behave the same. The step limit and fail-closed rules are unchanged.

The validator drops `duplicatePort` for edges to different targets, and keeps it for the same target twice. Everything else (unreachable, cycles, scope, unknown port) is unchanged. `FlowDraft.connect` keeps replacing an edge on the same port for legacy cards; link drawing appends.

## Editor

- **Palette** (left): State and Any state only (a flow has exactly one trigger). Rules are no longer blocks. A click adds a block at a free spot.
- **Drawing a link:** drag from a place's handle. A dashed wire follows the pointer. Release on a place to link; release on empty canvas to create a new state; anywhere else cancels.
- **Link chip:** an empty link shows "＋ Choose…". A link with a rule shows it ("IF Source is Claude Code", "Pin"). Risky actions use the red chip.
- **Picker:** clicking a chip opens a popover with Conditions and Actions tabs, listing only kinds allowed in the flow's scope, plus "Time passed…" for state sources. Choosing one that has settings shows its fields in the same popover (the existing inspector form). "No rule" clears it.
- **Inspector:** the right panel now serves only non-collapsed cards (legacy and AI flows). It still shows only when such a card is selected.
- **Selecting and deleting** a link or a block works with the Delete key.
- **Dry run:** the trace highlights links as well as places (a link is lit when the trace passes through its endpoints and its rule node).
- **AI authoring** is unchanged: the generator emits the same JSON; the editor collapses what it can.

### Drag smoothness

Dragging a block keeps its offset in view-local state and updates the card's position from that. The model is told once, on release. Wires and chips attached to the block follow the local offset during the drag. No validation, snapping or model mutation runs per mouse event; snapping happens on release.

### Click to add

The palette buttons call `model.addNode` directly (the `.draggable` modifier is gone, so nothing competes with the click). Verified in the running app.

## Trust and safety

Unchanged. Model output is validated by `FlowSpec.build` and re-validated by `FlowAuthoringModel.accept`; `FlowStore.save` forces draft; only the Mac UI enables flows; risky nodes (including on links) require the Mac-side confirm. The picker lists catalog kinds only, so a link cannot carry anything the registry does not define.

## Testing

- **FlowLinks:** projection of plain link, link with condition, link with action; a rule with a `no` edge, a chain and a fan-in stay as cards; round trip: `setRule` then `project` gives back the rule.
- **FlowDraft:** `link`, `setRule` (replace, wrong scope, Time passed rules), `clearRule`, `removeLink`, `removeNode` cleaning up rule nodes; the flow stays valid after each.
- **Engine:** fan-out order (first matching link wins); a failing condition with no `no` edge falls to the next link; single-edge flows give the same outcome as before (the existing table tests pass unchanged).
- **Validator:** same-target duplicate still rejected; different targets on one port accepted.
- **Editor model:** drawing a link, drop on empty canvas creates a state, picker sets the rule, delete a link, dry run lights links.
- **UI** (manual, in the running app): click-to-add; drag a block smoothly; draw a link; pick a condition and an action; a legacy flow still opens.

## Delivery

One plan, three tasks in order: (1) `FlowLinks`, engine fan-out and validator, with tests; (2) `FlowDraft` link operations and `FlowEditorModel`, with tests; (3) canvas, palette, chip and picker views, drag smoothness, and the manual check.
