"""Coverage bins that cannot be hit, with the reason (docs/verification_plan.md).

Waived bins stay in the model and in the report; they are left out of the
coverage percentage. Keys: (cover point, bin as it appears in the database).
"""
WAIVERS = {
    ("rv.axi.overlap", "read_during_write"):
        "impossible by design: the AXI master starts a read only when the write side "
        "is idle and the write buffer is empty (proved for every reachable state, make sva)",
    ("rv.axi.overlap", "write_during_read"):
        "unreachable in the system: every read stalls the pipeline (a D-cache read is the "
        "one D-cache request in flight; the I-cache registers a miss before requesting, so "
        "a store of the same cycle is already in the write buffer and the read waits for "
        "it). The master alone allows it, and its proof covers any request timing",
}
