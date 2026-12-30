# Formal check of the AXI-Lite bus modules

Free tools only (tested with Yosys 0.72 and Yices 2.6.5), in a Python virtual environment:

```
python3 -m venv ~/formal-venv          # once (Ubuntu may need: sudo apt install python3-venv)
. ~/formal-venv/bin/activate           # in every new terminal
pip install yowasp-yosys yices-solver  # once
```

`sh run.sh axil_bpi` runs the BPIs and the skid buffer, `sh run.sh axil_xbar` the crossbar.
Add a task name to run one task. Rules: `ap_*` come from the YosysHQ property set,
`my_*` are our own, `inv_*` are helper relations. Start reading at the `my_*` rules.

**The first run** compiles Yosys for about 20 seconds. Start one task on its own first, for
example `sh run.sh axil_bpi skid`: many tasks at once can run out of memory before that is done.

Results (2026-12-29, RTL with the asynchronous reset):

| Task | What it checks | Kind | Result |
|---|---|---|---|
| `slave`, `slave_32` | slave BPI, 64 and 32-bit data | full proof | pass |
| `slave_ar_served` | a read is not starved by writes, if AWVALID stays low for one cycle after each B | full proof | pass |
| `slave_wait_aw`, `slave_wait_ar` | READY within 16 cycles for any master (a recommendation, not a rule) | bounded | **fails** |
| `master`, `master_32` | master BPI, 64 and 32-bit data | full proof | pass |
| `skid` | skid buffer (`REG=1`): order, no loss, one beat per cycle | full proof | pass |
| `wr`, `rd` | crossbar, 2 masters, 3 slaves, default address map | full proof | pass |
| `wr_3x2`, `rd_3x2` | crossbar, 3 masters, 2 overlapping windows of different size | full proof | pass |
| `wr_wires`, `rd_wires` | crossbar, 2x3, `REGISTER_PORTS=0` | full proof | pass |
| `*_cover` | example cases (contention, DECERR, stalls, W before AW) can occur | witness | all reached |

- With the synchronous reset, the rule "VALID low during reset" fails in all of them.
- `slave_wait_aw`: AWREADY waits for WVALID. `slave_wait_ar`: writes win, so a master that
  sends writes with no gap holds off reads. The crossbar leaves a gap (`my_gap_after_b`).
- `comb_paths.py` lists paths from an input to an output without a register. There are none
  in the BPIs, the skid buffer and the crossbar with `REGISTER_PORTS=1`. With
  `REGISTER_PORTS=0` 19 outputs have one, which AXI does not allow (A3.1.1).

Assumed: masters and slaves follow AXI. A master that sends AW but never W keeps its slave
locked for the others. Not checked: X values, reset release timing, other sizes and maps,
and the wiring in the top module `axil_xbar`, which only joins the write and read path.
