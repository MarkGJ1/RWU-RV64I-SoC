# tcl/bus-axi4: Vivado simulation scripts for the full AXI4 bus

Same scheme as [`tcl/bus-axil`](../bus-axil/README.md): each `sim_<test>.tcl` creates a
fresh Vivado project, runs one testbench in xsim and reports PASS or FAIL. Projects go
to `build/bus-axi4/<test>/` (git-ignored) and are overwritten on every run.

```sh
vivado -mode batch -source tcl/bus-axi4/sim_axi4_mem_slave_bpi_directed.tcl
```

In the GUI, use **Tools > Run Tcl Script...** and pick the script. The directed
tests open with their signals grouped by channel. Close an open simulation before starting the next one.

| Script | Testbench (top) | RTL | Plusargs |
|---|---|---|---|
| `sim_axi4_mem_slave_bpi_directed.tcl` | `tb_axi4_mem_slave_bpi_directed` | `axi4_mem_slave_bpi` + `generic_bram` | none |
| `sim_axi4_mem_slave_bpi.tcl` | `tb_axi4_mem_slave_bpi` | `axi4_mem_slave_bpi` + `generic_bram` | `SEED=1 NUM=1500` |
| `sim_axi4_master_bpi_directed.tcl` | `tb_axi4_master_bpi_directed` | `axi4_master_bpi` + `axi4_mem_slave_bpi` + `generic_bram` | none |
| `sim_axi4_master_bpi.tcl` | `tb_axi4_master_bpi` | `axi4_master_bpi` + `axi4_mem_slave_bpi` + `generic_bram` | `SEED=1 NUM=3000` |

**Directed** tests (`tb/bus-axi4/directed/`) print one line per check, read them first.
**Regression** tests (`tb/bus-axi4/regression/`) are random and self-checking, run them
after every RTL change. Change `SEED=` in the table in `bus_axi4_sim.tcl` for other traffic.

The scripts need `tcl/bus-axil/bus_axil_sim.tcl`, which holds the shared procedures.
To add a test, add an entry to the table in `bus_axi4_sim.tcl` and copy the two-line
`sim_<test>.tcl`. A file `waves/<test>.tcl` is optional.
