# tcl/bus-top: Vivado simulation script for the bus top level

Same scheme as [`tcl/bus-axil`](../bus-axil/README.md). The project goes to
`build/bus-top/bus_top_directed/` (git-ignored) and is overwritten on every run.

```sh
vivado -mode batch -source tcl/bus-top/sim_bus_top_directed.tcl
```

In the GUI, use **Tools > Run Tcl Script...** and pick the script. The signals open
grouped by link.

| Script | Testbench (top) | RTL |
|---|---|---|
| `sim_bus_top_directed.tcl` | `tb_bus_top_directed` | `bus_top`, all BPIs, the crossbar; simulation only: `generic_bram` and `bpi_regfile_stub` |
