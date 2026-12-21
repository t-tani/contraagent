# Layered graph

`<cae-layered-graph>` draws nodes in layers, joined by edges, inside clusters: a
pipeline, a build, any flow of steps. Each node holds a group of marks, one per
series id, at the same place in every node, so one series can be followed across
the graph. Register it with `@contraagent/elements/graph/define` (it registers
`<cae-mark-matrix>` and `<cae-segmented>` too); the types, `arrange` and
`layoutGraph` are in `@contraagent/elements/graph`.

![A layered graph: commit, then build, then a retry loop of test and deploy, a mark per series in each node, and the legend](images/graph.webp)

<!-- not on the site -->
Live on this topic's page of the documentation site (`pnpm run docs` in `web/`).

::code{file="examples/graph.ts"}

## The model

A `GraphInput` names the series, the nodes, the clusters, the edges and the stubs
(edges from outside the graph). A state is any id: `states` (`StateStyles`) gives
each its word, its tone and its shape, and its key order is the legend's.

A mark is in a series when the same item has a mark in several nodes: a service
built, tested and deployed is a series, and its marks line up across the steps.
A mark of one node only (a job of one CI step) is in that node's `loose`.

A node's `counts` (the bar of a node with many marks) and `progress` (the count
in its header, "2/3") default to what its marks say: its marks by state, and its
marks whose state has the tone `done` of all its marks, in the words of
`strings.progress`. Give them when a node stands for more items than it has marks.

::code{file="../src/graph/types.ts" from="export interface GraphNodeInput {" to="/** A node as the graph draws it"}

An edge is `solid`, `dotted` or `dashed`: three kinds of link, which the legend
names (`strings.solidEdge`, `dottedEdge`, `dashedEdge`) as soon as one that is not
solid is drawn, and the node table gives a column each. A node's `expected` is a
count of items not in it yet, drawn after its marks as a tag in a dotted line.

A cluster is a box of nodes (and of other clusters). A cluster that `cycle`s draws
a return from its last layer to its first, and an icon before its name whose
tooltip is `strings.cycle`; an edge with `ranks: false` closes that
cycle: it never sets the layers and is not drawn. An edge may join items in
different clusters, at any depth: it leaves and enters each box on its way.

An item the host can draw open or closed carries `toggle`: a node with `toggle:
'closed'` draws a control in its header (`strings.open`, "Show inside") and a
cluster with `toggle: 'open'` one in its corner (`strings.close`); either sends
`cae-toggle` with the item's id and whether it is to be open, and the host draws
the graph again. A cluster named by a `path` of parts shows them as "a › b › c":
the first part is its name, and each later part sends `cae-drill` with that part's
id. `focusToggle(id)` puts the focus on an item's control once it is drawn again.

`key` is the graph's identity. A new `key` is a new graph: the frame shows all of
it again, and the focused mark of each node is forgotten. Keep the `key` while the
same graph changes (a run in progress), so the reader's zoom and pan stay.

## Order and drawing

`arrange` gives each item its layer by the longest path to it, orders each layer to
reduce crossings, and gives each edge its edge path: a point on every layer it crosses.
The order depends on the structure only. Give the element the `order` of an earlier
drawing of the same graph to keep its items in place: an item that appears later is
added at the end of its layer. `layoutGraph` places everything from the measured
sizes; the element measures its nodes itself. Below 640 px of width, `direction:
'auto'` draws top to bottom. `extentOf(arrangement)` gives a drawing's shape before
it is measured: the layers it spans along the flow and the items it stacks across
it at most, a cluster counted as what it holds; a host can choose the direction,
or how much to draw, from it.

## The canvas

The element draws one panel, the canvas. A toolbar runs along its top edge: the
`crumbs` slot at its start (where the graph is, and the host's own controls), "Graph
| Table" at its end. An element in the `crumbs` slot with `display: contents` makes
each of its children an item of the toolbar, so they wrap with the switch on a
narrow screen. Under the toolbar, the `aside` slot is a column at the frame's start,
as tall as the frame (an outline of the graph, a list of its parts); on a narrow
screen it is above the frame. The host shows and hides it by filling the slot. The
legend and the zoom buttons float over the frame's bottom corners, and the whole
drawing keeps clear of them.

The drawing lies on a grid of fine crosses in the colour of `--line`, 24 px apart at
the drawing's own size. The grid pans with the drawing and follows its zoom: its step
doubles or halves to stay between 20 and 40 px, so the crosses keep one density. In
forced colours there is no grid.

## Size

The element is as wide as its container. Without a height, the frame is as tall
as the whole drawing at that width (never scaled up), up to 70% of the window's
height or 360 px, whichever is more, and taller for the `aside` column, up to the
same limit; top to bottom, as tall as the drawing. With a height set on the element
(or given by a flex or grid container), the toolbar and the line of key hints keep
their height, and the frame takes the rest, with the whole drawing fitted and
centred in it.

## Selection and events

A click selects a mark, a node or a cluster and sends `cae-select`; the element
does not select by itself: the host sets `selected`. Enter or a double click sends
`cae-activate`, or `cae-drill` for an item with `drill` (an inner view). "Graph |
Table" sends `cae-view-change`: the table is a row per node with the nodes it is
joined to. With `matrix`, the frame shows a [mark matrix](matrix.md) as the table.
With `controls` set to false, there are no zoom buttons and no "Graph | Table", for
a graph that is only shown, and no toolbar while the `crumbs` slot is empty; the
wheel with Ctrl or ⌘ and dragging still zoom and pan.

The card of the selected item is the host's content in the `inspector` slot,
beside the item in the frame; its first heading and its `[data-status]` element
name the item to a screen reader. With nothing in the slot when the element
draws (a new `selected` draws it), there is no card: a page that shows the
selection elsewhere leaves the slot empty.

Hovering, focusing or selecting a mark highlights its series; `related` names more
marks to light (a mark's id, or a series id, to the ids of the marks it lights). When
`related` gives a map, each lit mark takes a ring in the style of the edge it maps to
(`LitMarks`), so the kind of link shows in the marks too.

The line under the canvas holds the key hints. It keeps its height at all times,
and shows its words while the graph has the focus. On a screen with touch alone
(no fine pointer) there is no line; `::part(keys) { display: none; }` removes it
everywhere.

## Look

The words are `strings` ([Strings](strings.md)). `renderIcon` draws the icons a
node names (`icons`), and `iconStyles` adds styles for them. `promptIcon()` (a prompt
in a square) and `lambdaIcon()` (a lambda) are two icons it can return: drawn in
`currentColor`, with the classes `prompt-ic` and `lambda-ic` for their colours.

A node is a block of two compartments, split by a rule: its header on a band of its
own (the icons, the name, the count) and under it the marks, the items expected and
the notes. A node of the look `running` or `failed` has its line in that status and
a heavier one along its top; in forced colours, a line twice as wide.

A mark is a square cell 8 px wide (6 px in a node of more than 100 marks), its
corners rounded by 1 px, with the state's look as `data-tone` and `data-shape`. Each
shape has a form of its own, so a state reads without its colour, in forced colours
too: `round` a full cell, `square` a cell crossed out, `ring` a hollow cell, `half` a
cell filled to half, `hatched` a hatched cell. A mark of the tone `running` has a
ring around it, which pulses slowly; it stays still for a reader who asks for less
motion. The parts, for `::part()`:

| Part | What it is |
|---|---|
| `toolbar` | the line along the canvas's top edge |
| `frame` | the frame every view is drawn in |
| `stage` | what pans and zooms |
| `node`, `node-header`, `node-name`, `node-body` | each node, its header, its name, the compartment under the header |
| `mark` | each mark |
| `expected` | a node's items not in it yet |
| `cluster`, `cluster-label` | each cluster, its header |
| `edge`, `stub` | each edge, each stub |
| `legend` | the legend |
| `keys` | the line of key hints |
| `inspector` | the selected item's card |
| `table`, `row` | the node table, each of its rows |
