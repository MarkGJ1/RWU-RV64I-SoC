# tcl/bus-top: Vivado scripts for the bus top level

| Script | What it does |
|---|---|
| `sim_bus_top_directed.tcl` | Simulates `bus_top` with `tb_bus_top_directed`. Simulation only: `generic_bram` and `bpi_regfile_stub` |
| `synth_bus_top.tcl` | Synthesizes `bus_top` for the Zybo and checks the result |

```sh
vivado -mode batch -source tcl/bus-top/sim_bus_top_directed.tcl
vivado -mode batch -source tcl/bus-top/synth_bus_top.tcl
```

In the GUI, use **Tools > Run Tcl Script...** and pick the script. The projects go to
`build/bus-top/` (git-ignored) and are overwritten on every run.

## Simulation
Same scheme as [`tcl/bus-axil`](../bus-axil/README.md). The signals open grouped by link.

## Synthesis
- `bus_top` is synthesized on its own, without I/O pins ("out of context"), because it is
  an inner block of the chip.
- The summary at the end says **PASS** if synthesis finished without errors, critical
  warnings and latches. Size and timing are shown next to it.
- Timing is an estimate before placement. The clock (100 MHz) and the time left for the
  blocks around the bus are placeholders in `bus_top_synth.xdc`.
- Reports: `build/bus-top/synth/reports/` (`utilization.rpt`, `utilization_per_module.rpt`,
  `timing.rpt`).
