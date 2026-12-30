# Synthesis results: bus top level (`bus_top`)

Size and timing of the bus on the **Digilent Zybo (1st gen)**, Zynq-7000 `xc7z010clg400-1`.

| | Used | Available | Share |
|---|---|---|---|
| LUTs | 1142 | 17600 | 6.5 % |
| Flip-flops | 1957 | 35200 | 5.6 % |
| Latches | 0 | | |
| Block RAM | 0 | 60 | 0 % |
| DSP blocks | 0 | 80 | 0 % |

| Timing | |
|---|---|
| Target clock | 100 MHz (10 ns) |
| Worst setup slack | 2.727 ns, met |
| Worst hold slack | 0.257 ns, met |
| Slowest path | `ls_mem_rd_ready` (input) to `dmem_en` (output), no register in between |

## What was measured
- `bus_top` on its own, with 3 peripherals (the default). The core, the memories, the QSPI
  and the peripherals are not included.
- Vivado 2024.1, synthesis only, 2026-12-30, RTL of commit `89915c6`. No errors and no
  critical warnings.
- **Timing is an estimate before placement and routing.** The 100 MHz clock is a
  placeholder, and so are the 2 ns kept free at the inputs and at the outputs for the
  blocks around the bus.

## Size per module

| Module | Used for | LUTs | Flip-flops |
|---|---|---|---|
| `axil_xbar` | crossbar, 2 masters and 3 peripherals | 764 | 777 |
| `axi4_master_bpi` | QSPI to I-mem | 117 | 146 |
| `axi4_master_bpi` | load/store to D-mem | 102 | 142 |
| `axi4_master_bpi` | fetch from I-mem (read only) | 71 | 63 |
| `axi4_mem_slave_bpi` | I-mem | 32 | 32 |
| `axi4_mem_slave_bpi` | D-mem | 23 | 32 |
| `axil_master_bpi` | load/store to the crossbar | 11 | 179 |
| `axil_master_bpi` | fetch to the crossbar (read only) | 7 | 103 |
| `axil_slave_bpi` | 3 peripherals, 5 LUTs and 161 flip-flops each | 15 | 483 |
| **Total** | | **1142** | **1957** |

## Run it again
```sh
vivado -mode batch -source tcl/bus-top/synth_bus_top.tcl
```
The full reports go to `build/bus-top/synth/reports/` (git-ignored). Please update this page
when the RTL of the bus changes.
