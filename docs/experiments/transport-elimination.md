# Transport node elimination: design review and rejected first prototype

2026-10-12. This experiment does **not** change the production graph. It removes the actual `item-launch` and `item-deliver` vertices and their context state in a standalone evaluator, rather than removing their surrounding matching connectors. The evaluator passes the supported equivalence cases but fails the full acceptance criterion: it does not preserve the order-sensitive discovery mode, and repeated evaluation becomes more expensive with launch fanout. Do not integrate it as-is.

## Existing semantics

The reference is the working tree, including its item-craft reduction and ongoing source relocation. No existing production files were edited.

`src/logic/builders/concrete.lua:1350,1441–1473` builds this program for eligible items:

1. Apply the item-to-launch and deliver-to-launch edge transformations independently, including research-home injection based on each prerequisite's **original** context.
2. Intersect those arrivals in a common context. Both the item and `deliver` capability must have backing there. Both inputs have amount 1.
3. Apply the launch node's context forgetting. Simple contexts broadcast; isolatable complex contexts remain in their room, while weaker non-isolatable contexts broadcast; home contexts use the sorter's home-set rules.
4. The launch output is independently usable by launch-product and research-trigger branches. It does **not** require destination reachability.
5. Delivery intersects the launch output with the actual `reachable-room` contexts in the current graph. Its launch input has amount 1; the room prerequisite has no consumed amount.
6. The delivery-to-item edge has amount 1 and loses isolatability. Home contexts bypass ordinary ability filtering. Do not move this transformation to the source join or onto launch-product branches.

`src/logic/builders/abstract.lua:618–716` derives `reachable-room` from room nodes. `deliver` is an OR over launch and space-surface capabilities, with isolatability-losing inputs. The static room universe is used by forgetting, but is **not** evidence that a delivery destination is reachable.

`src/lib/sort/context-sort.lua:732–1037` defines the edge and node transformations. Research inputs/relays only carry research homes if they lead to a home carrier (`:1863–1900`). Discovery with homes additionally waits for the technology's ordinary context without isolatability in the destination (`:2227–2287`). Complex discovery without homes is a one-shot operation over technologies already reached or open (`:2201–2224`), and therefore depends on scheduling. The existing reduction check explicitly excludes this mode for that reason; this task requires considering it.

The price reference is `src/cost/graph-cost-core.lua:1–99`: AND inputs sum their consumed amounts, OR alternatives take the cheapest producer, AND-to-OR output amounts divide the action price, and slot costs are additional charges. Missing amounts gate availability without consumption. The price engine uses simple room contexts; reusing the reachability transform as a new price transform would silently change the model. The launch source and capability costs must stay in the same source context before minimization. Launch-product amounts remain on their distinct output branches.

### Verified documentation; model corrections deliberately excluded

Checked the installed 2.1.20 documentation (version confirmed in `prototype-api.json` and `runtime-api.json`) in `/Applications/factorio.app/Contents/doc-html`:

- `prototypes/ItemPrototype.html`, `weight`: explicit weight is optional; the default is recipe-derived with a utility-constant fallback. Checked neighboring `ingredient_to_weight_coefficient` and `auxiliary/item-weight.html`, including the recipe ordering rules. The optimization should use the builder's existing `lu.weight`, not invent a new eligibility formula.
- `prototypes/ItemPrototype.html`, `spoil_ticks`: default 0; neighboring `quality_affects_spoil_ticks` defaults true, and spoil-result properties load only for positive spoil time. `src/prototypes/data-utils.lua:97` currently accepts nonpositive times or times at least `constants.spoil_trip_ticks`; `src/config/constants.lua:130` sets the model's threshold to `30 * 60 * 60`. This threshold is a randomizer policy, not a documented universal journey duration.
- `prototypes/RocketSiloPrototype.html`, `lift_weight`: ignored when `launch_to_space_platforms` is false; that switch defaults false. `prototypes/UtilityConstants.html`, `default_rocket_lift_weight`, describes a tooltip/comparison value. The current builder's universal comparison against the default constant and its own heavy-item/platform TODO remain existing model limitations.
- `prototypes/ItemPrototype.html`, `rocket_launch_products` and neighboring `send_to_orbit_mode`: the latter defaults to `not-sendable` and describes launching an item on its own. The existing builder explicitly notes conflation between delivery launches and result launches. The trigger handler already avoids offering new send-to-orbit candidates because that distinction is unresolved.

None of these findings authorizes changing weight, spoilage, launch-product or trigger semantics as part of this optimization. No vanilla item or planet name is used to select eligibility in the experiment: the compiler takes the transport nodes the reference graph actually built.

## Consumer audit and required integration work

A search of every Lua source under `src` found these explicit consumers:

| Consumer | Obligation after elimination |
| --- | --- |
| `logic/builders/concrete.lua` | Delivery self-return, launch products, send-item-to-orbit triggers, amounts and prototype-derived eligibility. |
| `logic/builders/abstract.lua` | Shared capability and destination gates; research-input roles. |
| `cost/context-costs.lua:163` | Virtual delivery-context query for import availability. Acquisition contexts alone are insufficient. |
| `cost/simplex-cost.lua:218` | Virtual launch query before introducing launch-product material rows. |
| `randomizations/unified/handlers/item.lua:33–56` | Transport follows item identity through splitting, including both ends of the self-return. Source positions and identities are distinct. |
| `randomizations/unified/skeleton/monotone-matching.lua:349,802` | Replace chain walking and node-presence eligibility with explicit transport roles. Proof needs distinguish transporting a slot's contents from consuming an identity. Launchable there currently means deliverable. |
| `randomizations/planetary/transport.lua:93` | Replace absence-of-delivery-node eligibility with the graph's transport descriptor, rebuilt after weight/spoilage changes. |
| `randomizations/planetary/rewards.lua:379` | Trigger-source queries need launch proof bundles, not nonexistent node keys. |
| `runtime/panel/gui.lua:1016` | Hidden transport nodes and leaf/amount display need a virtual operation view if queried. |
| `randomizations/unified/handlers/tech-triggers.lua` | Its launch comment records a model limitation; do not offer new trigger candidates inadvertently. |
| `randomizations/unified/skeleton/check.lua` | Comment-only explicit mention; generic final identity mapping still matters. |

Generic consumers are equally important: `top.path`, immediate backings, rooms/watched-needed, reusable-sort fingerprinting, implied ability ranks, `graph-utils.make_orands`, claiming/subdivision in unified execution, promotion's source-context and debt proofs, `superpose.union/add_debt/continue_through_debt`, and graph rebuild/combination. Programs must participate in identity remapping, edge mutation and graph fingerprints. Every gate needs reverse dependencies: a new destination or capability must reawaken existing source items. Removal requires invalidation/re-sort, not monotone continuation of old proofs. Debt provenance must survive **inside** an operation, including zero-consumption gates; returning only prerequisite ranks is insufficient for promotion's solvency test.

The standalone tests exercise subdivision, endpoint rewiring, cached gate addition, and pre-compilation superposition reachability. They do **not** prove production identity splitting, claiming, matching, promotion, debt solvency, reusable-sort invalidation or graph-combination behavior. Those remain integration gates, not implicit successes.

## Representation comparison

| Representation | Assessment |
| --- | --- |
| Plain item-to-itself edge with a destination list | Reject: loses capability join, graph-backed destinations, launch branches and multi-source witnesses. |
| Separate gated edge per item/destination/context | Reject as default: recreates the removed state and adds fanout/index storage. |
| Per-item launch/delivery context caches hidden on edges | Reject: the targeted pebbles still exist under another name. |
| Staged transport operation attached to edges, sharing global gate relations | Smallest coherent direction: source join, launch output, destination join and final ability transform remain distinct, with no persistent transport context tables. |

The prototype tests the last direction using lazily evaluated expression programs. It keeps the original input-edge records and four static program records in the two-item fixture; it does **not** claim static topology-record savings. Surviving vertices alone have context/rank tables. Queries return a bundle of real surviving prerequisite ranks instead of a fabricated rank for a removed vertex. The current prototype's proof bundles do not yet include per-edge debt provenance.

For an item self-return, `(item, source context)` and `(item, destination context)` are separate pebbles. At insertion rank `r`, every source, capability and room witness must already have rank `< r`. Recursively expanding a program ends only at such surviving ranks; a cycle with no initial producer cannot obtain its first rank. Proof traces strictly decrease, so they terminate. This also prevents a capability or destination depending on the as-yet-unavailable item from bootstrapping it. Alternative producers remain OR alternatives; prices minimize independently of first-availability witnesses.

Next candidate: put the staged operation into the production event and witness machinery, sharing only capability/home relations and reverse dependency indexes. Include transient queues, gate subscribers and proof provenance in the accounting. Delivery-only removal could be a first stage, but its edge interface must already support source-context transformations and multiple witnesses. A cached replacement for each eliminated node-context is not an acceptable shortcut.

## Prototype findings

Run `lua tests/unit/logic/analysis/test-transport-prototype.lua`. The test is also discovered by `dev/run-unit-tests.py`.

Thirteen checks include actual launch/delivery vertex and pebble removal; surviving contexts against `top.sort`; virtual queries; simple and complex abilities; nested research homes; discovery with homes; reversed iteration order; alternative producers; late capability/destination availability; gate removal with rebuilding; unsupported cycles; source/capability/room witnesses; launch products and quantities; ordinary and slot prices against the production price engine; subdivision; rewiring; superposition reachability; and a production cached-sort comparison.

One check deliberately captures a **known non-equivalence**, rather than asserting the prototype is correct: technology 2 becomes available after technology 1 discovers a room, through an edge that loses isolatability. The fixed-point evaluator later grants technology 2 an isolated destination context; the production one-shot discovery rule does not. This is an evaluator/scheduling defect, not a proof that transport elimination is impossible. Even the standalone expanded evaluator would need this fixed before it could replace the production sorter. The equivalent cases are explicitly scoped away from this counterexample. Changing the production discovery rule would be a separate model change.

### Paired two-copy microbenchmark

Raw output: `transport-prototype-results.txt`. Same fixture, context metadata and evaluator for both sides; only program elimination differs. Five pairs alternate execution order, collect garbage before each solve, and sample a Lua instruction hook every 1,000 instructions. Timing is Lua process CPU time from `os.clock` and includes that hook. These are synthetic two-copy fixtures, **not** the complete two-copy game. This evaluator stores each context explicitly; it does not implement production implied-ability compression.

| Fixture | Actual vertices | Edge/input records | Static programs | Stored pebbles | Represented contexts | Witness rank references |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Logic | 23 → 19 | 33 → 33 | 0 → 4 | 192 → 156 | 192 → 156 | 219 → 199 |
| Subdivided matching | 42 → 38 | 52 → 52 | 0 → 4 | 346 → 310 | 346 → 310 | 373 → 373 |
| Launch fanout | 39 → 35 | 49 → 49 | 0 → 4 | 336 → 300 | 336 → 300 | 363 → 487 |

The fanout fixture's surviving dependency incidences rise from 49 to 65. The programs have no persistent context cache; all original edge records are nevertheless retained, and witness tables/references on surviving contexts are counted. These structural counts are not a byte-allocation measurement.

All tables reachable from the model and sort state are counted below, including context metadata once, node/rule descriptors, program inputs, rank maps, pebble arrays and proof tables. The original input graph and shared module implementation are outside both counts. This exposes the transferred static bookkeeping as well as the eliminated state; it does not measure allocator capacity or peak transient allocations.

| Fixture | Retained tables | Retained table entries |
| --- | ---: | ---: |
| Logic | 359 → 315 | 1597 → 1403 |
| Subdivided matching | 608 → 564 | 2713 → 2539 |
| Launch fanout | 583 → 539 | 2605 → 2555 |

| Fixture | Expanded CPU seconds min / median / max | Transformed CPU seconds min / median / max | Expanded / transformed instructions |
| --- | --- | --- | --- |
| Logic | 0.056745 / 0.056871 / 0.057133 | 0.056414 / 0.056711 / 0.057286 | 3,495,000 / 3,458,000 |
| Subdivided matching | 0.090799 / 0.092469 / 0.095041 | 0.088979 / 0.089801 / 0.090728 | 6,049,000 / 5,771,000 |
| Launch fanout | 0.082206 / 0.082958 / 0.083382 | 0.129145 / 0.130012 / 0.132494 | 5,337,000 / 8,127,000 |

Within each five-pair run instruction samples were identical; CPU time varied as shown. Launch fanout uses about 52% more instructions despite removing 36 pebbles. This is enough to reject recursive recomputation as the integration implementation. No whole-load speedup follows from these results.

### Real two-copy headless baseline

`python3 dev/experiments/run-transport-probe.py` snapshots the current tree, prepends a read-only probe **in that snapshot**, and invokes `dev/run-tests.py` with its process limiter. Settings: Space Age, seed 1, unified preview, development unified off, duplicates enabled, dupe-count 2. No production settings or source are edited. It records the first fresh complex+home logic sort and first subdivided complex+home sort, not the same build stage as the prompt's earlier measurement.

| Graph | Actual nodes | Actual edges | Stored pebbles | Represented contexts |
| --- | ---: | ---: | ---: | ---: |
| Logic baseline | 10,120 | 24,808 | 140,169 | 243,017 |
| Expanded matching baseline | 25,792 | 42,793 | 348,553 | 594,718 |

| Graph/family | Nodes | Stored pebbles | Represented contexts |
| --- | ---: | ---: | ---: |
| Logic launch | 499 | 8,228 | 14,532 |
| Logic delivery | 491 | 7,856 | 14,276 |
| Expanded matching launch | 499 | 8,270 | 14,510 |
| Expanded matching delivery | 491 | 7,743 | 14,254 |

These are baseline measurements only. There is no production after-snapshot or whole-load timing comparison because the candidate failed the semantic/performance gate before integration. Subtracting the family totals would be an upper-bound projection, not measured savings. Do not combine these denominators with the prompt's 292,395 contexts.

## Validation and next decision

Production integration, caller replacement and extension of the production reduction-check switch are intentionally deferred until there is an equivalent scheduling/witness implementation. The next implementation should reuse the production sorter semantics, preserve one-shot discovery scheduling or explicitly retain an exception for that mode, preserve debt provenance, and measure shared gate bookkeeping before claiming a win. This experiment provides executable equivalence cases and a rejection case to enforce that boundary.


Validation results:

- `python3 dev/run-unit-tests.py --only lib/sort --only logic/builders/test-item-craft --only logic/analysis/test-transport-prototype --only cost/test-context-costs`: 9 files passed, 0 failed (80 seconds). The final prototype-only run passes 13 checks, including the explicitly expected rejection case.
- `python3 dev/style-check.py`: no errors. Existing working-tree/fixture style warnings remain; no unrelated formatting was changed.
- `python3 dev/hardcoded-names.py`: 0 unapproved tables. No approvals were added. The audit needed its existing `.git` lock outside the sandbox's writable paths.
- Two-copy headless probe: **failed map creation** after collecting the footprints and completing a final MECHCHECK with an `ok` verdict. At 616.697 seconds, the engine rejected `propertyrandomizer-package-impact-item-rocket` because its explosion prototype lacks an `icon`. The source constructing that prototype is `src/randomizations/unified/handler-helpers/projectile-packages.lua:256–289`, outside this experiment's edits. The probe does not mutate prototypes or the graph. No unrelated fix was made. The harness classifies unified as work-in-progress and returns zero despite that failure; its final “ALL TESTS PASSED” line must not be interpreted as a successful map load.

Selected headless evidence is retained in `transport-headless-results.txt`; the full source snapshot/log location is recorded there. Production after-counts and paired whole-load timings remain unmeasured because this prototype was rejected before integration.


## Missing-icon follow-up

The failed headless source snapshot predates the current working-tree fix in `packages.place`: after creating the impact explosion, the current code copies `common.icon_layers(record.look, "")` onto that entity with `common.set_icon_layers`. That line is absent from the failing snapshot. The evidence therefore identifies missing icon assignment, not an outdated graphics path caused by moving Lua files. The current change was already present when the follow-up investigation began and was preserved.

Verified in installed 2.1.20 `prototype-api.json` / `prototypes/EntityPrototype.html`: an entity with the `placeable-player` flag requires `icon` or nonempty `icons`; `ExplosionPrototype` inherits these fields. The generated impact has that flag, so copying an icon only to its placing item does not satisfy the entity's requirement. The current icon helpers preserve the donor's paths and sizes, copying layered data independently.

Added regression coverage to `tests/unit/randomizations/unified/handler-helpers/test-projectile-packages.lua` for the generated entity's donor icon, its size, the distinction from the placing item's icon, layered icons, tint/shift/scale retention, and independent copies. Both targeted helper test files pass (the entity helper reports 48 checks). Removing only the current icon-copy line in a temporary module makes the new regression fail at the expected assertion. No production fix was reapplied and no unrelated working-tree changes were replaced. This follow-up did not rerun the full two-copy headless seed; its earlier map-load failure remains a historical result rather than being relabeled as a pass.

The transport difficulties appear tractable: reuse the production event schedule for discovery; introduce staged multi-input operations and complete witness bundles; teach mutation, identity and debt consumers about those operations; and share gate evaluation without recreating per-item context caches. The first prototype's discovery failure is a limitation of its evaluator, not a proof against eliminating the transport nodes. Whether a correct implementation saves enough work to justify the added machinery remains an empirical question, especially for launch-product fanout.
