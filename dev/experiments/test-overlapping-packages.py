#!/usr/bin/env python3
"""Standalone finite model; no Factorio imports, processes, or production edits.

Canonical output/ingredient variables project into two contexts. Compare a
compiled, guarded fixed-rank proof circuit with independently reflected rules,
exhaustive support choices, and unrestricted least-fixed-point reachability.
This tests the mathematics, not the production graph/reflection adapter.
"""

import itertools
import json
from dataclasses import dataclass


CONTEXTS = ("A", "B")
ORDER = """
r.A qr.A s.B qs.B s.A qs.A X.A r.B qr.B Y.A u.A l.A ql.A
X.B v.A m.A qm.A Y.B v.B u.B l.B ql.B m.B qm.B goal.A goal.B
""".split()
RANK = {pebble: i for i, pebble in enumerate(ORDER)}
GOALS = {f"goal.{context}" for context in CONTEXTS}
VARIABLES = ("O", "P", "T", "I", "J")
BASELINE = dict(zip(VARIABLES, ("X", "Y", "Y", "X", "Y")))
SWAP = dict(zip(VARIABLES, ("Y", "X", "Y", "Y", "X")))
INVALID = dict(zip(VARIABLES, ("Y", "Y", "X", "X", "Y")))
LATER_PROOF = dict(zip(VARIABLES, ("Y", "Y", "X", "Y", "X")))


@dataclass(frozen=True)
class Rule:
    head: str
    tails: tuple = ()
    guard: tuple = ()


def fixed_rules(context):
    def p(name):
        return f"{name}.{context}"

    return [
        Rule(p("r")), Rule(p("s")),
        Rule(p("qr"), (p("r"),)), Rule(p("qs"), (p("s"),)),
        Rule(p("l"), (p("u"),)), Rule(p("ql"), (p("l"),)),
        Rule(p("X"), (p("ql"),)),
        Rule(p("m"), (p("v"), p("X"))),
        Rule(p("qm"), (p("m"),)),
        Rule(p("goal"), tuple(p(n) for n in ("u", "v", "l", "m"))),
    ]


def compile_guarded_rules():
    rules = []
    for context in CONTEXTS:
        rules.extend(fixed_rules(context))
        for variable, route in (("O", "qr"), ("P", "qs"), ("T", "qm")):
            for material in ("X", "Y"):
                rules.append(Rule(f"{material}.{context}",
                                  (f"{route}.{context}",), ((variable, material),)))
        for variable, consumer in (("I", "u"), ("J", "v")):
            for material in ("X", "Y"):
                rules.append(Rule(f"{consumer}.{context}",
                                  (f"{material}.{context}",), ((variable, material),)))
    return rules


def reflect(assignment):
    # Mock semantic field addresses: each is written once, without a context key.
    return {
        "outputs": dict(zip(("r", "s", "m"), (assignment[v] for v in ("O", "P", "T")))),
        "inputs": dict(zip(("u", "v"), (assignment[v] for v in ("I", "J")))),
    }


def project_reflected(model, contexts=CONTEXTS):
    rules = []
    for context in contexts:
        rules.extend(fixed_rules(context))
        for route, material in model["outputs"].items():
            rules.append(Rule(f"{material}.{context}", (f"q{route}.{context}",)))
        for consumer, material in model["inputs"].items():
            rules.append(Rule(f"{consumer}.{context}", (f"{material}.{context}",)))
    return rules


def circuit_proof(assignment, rules, optimistic=False):
    reached, witness = set(), {}
    for pebble in ORDER:
        for rule in rules:
            if rule.head != pebble or any(
                    (k in assignment and assignment[k] != v)
                    or (k not in assignment and not optimistic) for k, v in rule.guard):
                continue
            if all(t in reached and RANK[t] < RANK[pebble] for t in rule.tails):
                reached.add(pebble)
                witness[pebble] = rule.tails
                break
    return reached, witness


def complete(pins, rules):
    """Bounded DFS; unknown guards are optimistic only for sound pruning."""
    assignment = dict(pins)

    def search():
        for variables, limits in ((("O", "P", "T"), {"X": 1, "Y": 2}),
                                  (("I", "J"), {"X": 1, "Y": 1})):
            for value, limit in limits.items():
                if sum(assignment.get(v) == value for v in variables) > limit:
                    return None
        if not GOALS <= circuit_proof(assignment, rules, optimistic=True)[0]:
            return None
        if len(assignment) == len(VARIABLES):
            return dict(assignment), circuit_proof(assignment, rules)[1]
        variable = next(v for v in VARIABLES if v not in assignment)
        for value in ("X", "Y"):
            assignment[variable] = value
            result = search()
            if result is not None:
                return result
        del assignment[variable]
        return None

    return search()


def exhaustive_certificate(rules):
    # Independent oracle: enumerate a support rule for every pebble, then check
    # only the goals' transitive proof closure. Unselected alternatives can be late.
    by_head = {p: [r for r in rules if r.head == p] or [None] for p in ORDER}
    for selected in itertools.product(*(by_head[p] for p in ORDER)):
        support = dict(zip(ORDER, selected))
        pending, seen, valid = list(GOALS), set(), True
        while pending and valid:
            pebble = pending.pop()
            if pebble in seen:
                continue
            seen.add(pebble)
            if support[pebble] is None:
                valid = False
                break
            for tail in support[pebble].tails:
                if RANK[tail] >= RANK[pebble]:
                    valid = False
                    break
                pending.append(tail)
        if valid:
            return True
    return False


def unrestricted_reachability(rules):
    reached = set()
    while True:
        grown = reached | {r.head for r in rules if set(r.tails) <= reached}
        if grown == reached:
            return reached
        reached = grown


def verify_returned_witness(assignment, witness):
    rules = set(project_reflected(reflect(assignment)))
    pending, seen = list(GOALS), set()
    while pending:
        pebble = pending.pop()
        if pebble in seen:
            continue
        seen.add(pebble)
        assert pebble in witness
        assert Rule(pebble, witness[pebble]) in rules
        assert all(RANK[tail] < RANK[pebble] for tail in witness[pebble])
        pending.extend(witness[pebble])


def motif(model, route, material, consumer):
    return model["outputs"].get(route) == material and model["inputs"].get(consumer) == material


def main():
    compiled = compile_guarded_rules()
    assignments = [dict(zip(VARIABLES, outputs + inputs))
                   for outputs in sorted(set(itertools.permutations(("X", "Y", "Y"))))
                   for inputs in itertools.permutations(("X", "Y"))]
    ranked, reachable = [], []
    for assignment in assignments:
        rules = project_reflected(reflect(assignment))
        active = {Rule(r.head, r.tails) for r in compiled
                  if all(assignment[k] == v for k, v in r.guard)}
        assert active == set(rules), "Conditional model disagrees with reflected fields"
        reached, _ = circuit_proof(assignment, compiled)
        rank_ok = GOALS <= reached
        assert rank_ok == exhaustive_certificate(rules), "Certificate oracle disagrees"
        full_ok = GOALS <= unrestricted_reachability(rules)
        assert not rank_ok or full_ok, "Unsound fixed-rank proof"
        if rank_ok:
            ranked.append(assignment)
        if full_ok:
            reachable.append(assignment)

    assert len(assignments) == 6 and len(ranked) == 4 and len(reachable) == 5
    partial_checks = 0
    for values in itertools.product((None, "X", "Y"), repeat=len(VARIABLES)):
        pins = {k: v for k, v in zip(VARIABLES, values) if v is not None}
        expected = [a for a in ranked if all(a[k] == v for k, v in pins.items())]
        result = complete(pins, compiled)
        assert (result is not None) == bool(expected), "Completion search disagrees"
        if result is not None:
            assert result[0] in expected
            verify_returned_witness(*result)
        partial_checks += 1
    assert complete({k: SWAP[k] for k in ("O", "P", "I", "J")}, compiled)[0] == SWAP
    assert complete(INVALID, compiled) is None
    assert complete({"O": "Y"}, compiled)[0] != BASELINE
    assert BASELINE in ranked and SWAP in ranked
    assert INVALID not in reachable
    assert LATER_PROOF in reachable and LATER_PROOF not in ranked
    before, after = reflect(BASELINE), reflect(SWAP)
    assert motif(before, "r", "X", "u") and motif(before, "s", "Y", "v")
    assert motif(after, "s", "X", "v") and motif(after, "r", "Y", "u")
    # Even the invalid proposal has legal structural motifs and inventory.
    bad = reflect(INVALID)
    assert motif(bad, "m", "X", "u") and motif(bad, "s", "Y", "v")
    _, old_witness = circuit_proof(BASELINE, compiled)
    _, new_witness = circuit_proof(SWAP, compiled)
    assert old_witness["X.A"] == ("qr.A",)
    assert new_witness["X.A"] == ("qs.A",)
    assert new_witness["Y.A"] == ("qr.A",)
    assert RANK["ql.A"] > RANK["X.A"]
    assert "ql.A" in circuit_proof(SWAP, compiled)[0]

    # Context-wise independent choices can all have proofs while conflicting on
    # one shared physical field. Of 16 rank-valid pairs, only 4 unify.
    independent_pairs = list(itertools.product(ranked, repeat=2))
    reflectable_pairs = [pair for pair in independent_pairs if pair[0] == pair[1]]
    mixed_rules = (project_reflected(reflect(SWAP), ("A",))
                   + project_reflected(reflect(BASELINE), ("B",)))
    assert exhaustive_certificate(mixed_rules)
    assert SWAP["O"] != BASELINE["O"]
    assert len(independent_pairs) == 16 and len(reflectable_pairs) == 4

    # A fixed-edge order plus one earlier candidate per head is insufficient.
    wrong_rank = dict(zip(("a", "h1", "h2", "b"), range(4)))
    domains = {h: {b for b in ("a", "b") if wrong_rank[b] < wrong_rank[h]}
               for h in ("h1", "h2")}
    assert all(domains.values()) and len(set.union(*domains.values())) == 1
    assert not any(a in domains["h1"] and b in domains["h2"]
                   for a, b in itertools.permutations(("a", "b")))

    # An AND before a context-forgetting transformation needs one common incoming
    # context, not independently transformed operands from incompatible contexts.
    arrivals = {"a": {"red"}, "b": {"blue"}}
    assert all(arrivals.values()) and not set.intersection(*arrivals.values())

    print(json.dumps({
        "physical_assignments": len(assignments),
        "partial_pin_maps_checked_against_exhaustive_oracle": partial_checks,
        "fixed_rank_completions": len(ranked),
        "unrestricted_completions": len(reachable),
        "contextwise_rank_valid_pairs": len(independent_pairs),
        "contextwise_pairs_with_consistent_reflection": len(reflectable_pairs),
        "successful_swap": SWAP,
        "invalid_cycle": INVALID,
        "needs_different_order": LATER_PROOF,
        "checks": "all assertions passed",
    }, indent=2))


if __name__ == "__main__":
    main()
