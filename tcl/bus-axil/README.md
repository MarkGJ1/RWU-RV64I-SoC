# tcl/bus-axil: Vivado simulation scripts for the AXI4-Lite bus

Each `sim_<test>.tcl` creates a fresh Vivado project with the bus RTL from
`src/bus-axil/` and one testbench from `tb/bus-axil/`, then runs that testbench
in xsim until `$finish` and reports PASS or FAIL. Projects go to
`build/bus-axil/<test>/` (git-ignored) and are overwritten on every run.

## Run

From the repository root (any folder works, paths are taken from the script):

```sh
# one testbench
vivado -mode batch -source tcl/bus-axil/sim_axil_xbar.tcl

# all testbenches, with a summary at the end
vivado -mode batch -source tcl/bus-axil/run_all.tcl

# only some of them
vivado -mode batch -source tcl/bus-axil/run_all.tcl -tclargs axil_xbar axil_system
```

In batch mode the exit code is 0 when every test passed and 1 otherwise.

In the GUI, use **Tools > Run Tcl Script...** and pick a `sim_*.tcl`, or type
`source tcl/bus-axil/sim_axil_xbar.tcl` in the Tcl console. The project stays open
with the waveform window and every signal logged, so you can add signals and
**Relaunch Simulation**.

Add `-nojournal -nolog` to the batch commands to keep `vivado.jou` / `vivado.log`
out of the current folder.

## Tests

**Directed** (`tb/bus-axil/directed/`): short, hand-written sequences with one printed
line per check. Read these first to see how a module behaves.

| Script | Testbench (top) | RTL | Plusargs |
|---|---|---|---|
| `sim_axil_skid_directed.tcl` | `tb_axil_skid_directed` | `axil_skid` | none |
| `sim_axil_slave_bpi_directed.tcl` | `tb_axil_slave_bpi_directed` | `axil_slave_bpi` + `bpi_regfile_stub` | none |
| `sim_axil_master_bpi_directed.tcl` | `tb_axil_master_bpi_directed` | `axil_master_bpi` | none |
| `sim_axil_xbar_directed.tcl` | `tb_axil_xbar_directed` | `axil_xbar` + `axil_skid` | none |

**Regression** (`tb/bus-axil/regression/`): self-checking random tests with reference
model, protocol checks and coverage. Run these after every RTL change.

| Script | Testbench (top) | RTL | Plusargs |
|---|---|---|---|
| `sim_axil_skid.tcl` | `tb_axil_skid` | `axil_skid` | `SEED=1 NUM=20000` |
| `sim_axil_skid_reg0.tcl` | `tb_axil_skid`, generic `REG=0` | `axil_skid` | `SEED=1 NUM=20000` |
| `sim_axil_slave_bpi.tcl` | `tb_axil_slave_bpi` | `axil_slave_bpi` + `bpi_regfile_stub` | `SEED=1` |
| `sim_axil_master_bpi.tcl` | `tb_axil_master_bpi` | `axil_master_bpi` | `SEED=1` |
| `sim_axil_master_slave.tcl` | `tb_axil_master_slave` | master + slave BPI + stub | `SEED=1 NUM=1500` |
| `sim_axil_xbar.tcl` | `tb_axil_xbar` | `axil_xbar` + `axil_skid` | `SEED=1` |
| `sim_axil_system.tcl` | `tb_axil_system` | BPIs + xbar + skid + stub | `SEED=1 NUM=800` |

`bpi_regfile_stub` is added as a simulation source, the rest as design sources.

## Change a test

All tests are defined in one table at the top of `bus_axil_sim.tcl`: the
testbench, its RTL files, generics and plusargs. To run with another seed,
change `SEED=` there; add `VCD` to the plusargs of a test to dump `tb.vcd`.
A new testbench goes to `directed/` or `regression/` and needs a new entry in that
table and a two-line `sim_<test>.tcl` (copy an existing one).

## Waveform layouts

In the GUI the directed tests open with their signals already grouped: clock, reset and
FSM state on top, then the channels, internal signals last. The layouts are in
`waves/<test>.tcl`, one file per test. To change one, edit its signal lists and source
the `sim_<test>.tcl` again. A new file `waves/<test>.tcl` is picked up by its name; a test
without one gets Vivado's default view. A signal that does not exist prints a warning in
the Tcl console. Batch runs do not use the layouts.

## Files

| File | Purpose |
|---|---|
| `bus_axil_sim.tcl` | Shared procedures and the test table; sourced by the other scripts |
| `sim_<test>.tcl` | Create the project for one test and run it |
| `waves/<test>.tcl` | Waveform layout of one test (GUI only) |
| `run_all.tcl` | Run every test (or the ones named after `-tclargs`) and print a summary |

The project part is the Zybo's `xc7z010clg400-1`. It only matters for synthesis.
