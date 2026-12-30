# Formal checks of the full-AXI4 BPIs

`sh run.sh axi4_mem_slave_bpi` runs the memory slave BPI, `sh run.sh axi4_master_bpi` the
master BPI. Add a task name to run one task. Free tools
only (tested with Yosys 0.72 and Yices 2.6.5), in a Python virtual environment:

```
python3 -m venv ~/formal-venv          # once (Ubuntu may need: sudo apt install python3-venv)
. ~/formal-venv/bin/activate           # in every new terminal
pip install yowasp-yosys yices-solver  # once
```

**The first run** compiles Yosys for about 20 seconds. Start one task on its own first, for
example `sh run.sh axi4_mem_slave_bpi bram_prove`: many tasks at once can run out of memory before that is done.

The YosysHQ property set (SVA-AXI4-FVIP, commit 250f1ff) uses SVA property blocks,
which only the commercial Yosys front end reads. `axi4_slave_formal.sv` and
`axi4_master_formal.sv` hold its rules as plain assertions, plus our own rules for
what the set lacks.

## Memory slave BPI (`axi4_mem_slave_bpi`)

| Task | What it checks | Kind | Result (2026-12-29) |
|---|---|---|---|
| `prove` | 13 rules of the set, 14 of our own, 15 helper relations; 64 KB at address 0 | full proof | pass |
| `prove_base` | the same with 16 KB at 0x8000_0000 | full proof | pass |
| `bram_prove` | `generic_bram` (16 words) returns what was written and holds its output | full proof | pass |
| `bram_bmc` | the same rules with the real `generic_bram` (4 KB) connected | bounded, 12 cycles | pass |
| `cover` | 12 cases (wrap, fixed, narrow, stalls, SLVERR, read-back) can occur | witness | all reached |
| `wait_aw`, `wait_w`, `wait_ar` | READY within 16 cycles (a recommendation, not a rule) | bounded | **fails** |

BVALID and RVALID are proven low at every clock edge that sees `ARESETn` low. This
needs the asynchronous reset; with a synchronous one the rule fails. The tool models
the asynchronous reset at clock edges only, so reset release timing is not checked.

Not checked: X values (the solver knows only 0 and 1), the USER and low-power
signals (the BPI has none), data widths other than 64 bits. Bytes that were never
written are left out of the read-data rule.

## Master BPI (`axi4_master_bpi`)

| Task | What it checks | Kind | Result (2026-12-29) |
|---|---|---|---|
| `prove` | all rules, 64-bit data, commands up to 65536 beats | full proof | pass |
| `prove_32` | all rules, 32-bit data, commands up to 256 beats | full proof | pass |
| `cover` | 13 cases (4 KB split, wrap, fixed, stalls, errors) can occur | witness | all reached |

The results are for the RTL with the asynchronous reset. With the synchronous
reset the rule "VALID low during reset" fails, as it did for the slave.

Our own rules (`my_*`) say that the BPI carries out its command: every burst starts
at the right address, a command is cut only at 256 beats or a 4 KB page, WLAST and
rd_last are at the right beat, data arrives unchanged and in order, rsp_valid comes
once after everything is finished, and rsp_err collects every error.

Assumed: the user sends legal commands, the slave follows AXI. Not checked: X values,
reset release timing, data widths other than 32 and 64 bits. The BPI passes WSTRB
through, so strobes on the wrong byte lanes are the user logic's responsibility.
