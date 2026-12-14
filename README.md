# RWU-RV64I-SoC
A RISC-V chip developed by students at the University of Ravensburg-Weingarten.

## About the project
This repository holds a scan-testable, pipelined **RV64I** microprocessor written in
SystemVerilog, built by the students of the M.Sc. SoC course (Prof. Dr.-Ing. Siggelkow, WS26).

- **Bus system:** AXI. Full AXI4 links between the core and the instruction/data memories,
  and an AXI4-Lite crossbar for the peripherals.
- **Testability:** a single clock domain, a TAP controller and a scan chain, so that a
  simple scan test can be shown.
- **Software:** system software in Assembler/C, built with a CMake toolchain.
- **Tools:** simulation sign-off in ModelSim/Vivado, synthesis with Vivado (target board: Zybo).

### Milestones
| Milestone | Deadline | Status |
|---|---|---|
| Block specification | 03.11.26 08:00 | done |
| Simulation sign-off | 15.12.26 17:30 | in progress |
| Synthesis sign-off | 12.01.27 17:30 | open |
| Final specification + presentation | 19.01.27 17:30 | open |

### Repository layout
| Path | Contents |
|---|---|
| `src/<block>/` | Synthesizable RTL, one folder per block |
| `tb/<block>/` | Testbenches for that block |

Current blocks: `bus-axil` (AXI bus + BPIs) and `qspi` (QSPI flash controller).

## Modules by team
The task split follows the course plan (SoC-Vorlesungsplanung WS26). The number in
brackets is the team size. **Each team keeps its own section up to date.**

Status legend: `done` · `in progress` · `open` (not started) · `on hold` · `—` (not applicable)

### Top-level (2)
Memory map, CPU top (PC, muxes, etc.), chip top, top-level TB.

| Module | RTL | TB | Notes |
|---|---|---|---|
| Memory map | open | — | Bus uses a placeholder map until this is defined |
| CPU top (PC, muxes) | open | open | |
| Chip top | open | open | |

### ALU (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| ALU | open | open | |

### Register file (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| RegFile + environment | open | open | |

### Instruction decoder (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| InstrDec (incl. IRQ decoding) | open | open | |

### Instruction memory (2)
| Module | RTL | TB | Notes |
|---|---|---|---|
| I-Mem | open | open | Load via JTAG, cache aware, sync. r/w aware |

### Data memory (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| D-Mem | open | open | Cache aware, sync. r/w aware |

### GPIO (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| GPIO | open | open | |

### Bus + BPI (2) — Marko Gjorgjievski, Abdul Wassif
Code in `src/bus-axil/`, testbenches in `tb/bus-axil/`. Needed by all peripherals.

| Module | RTL | TB | Formal | Notes |
|---|---|---|---|---|
| AXI4-Lite slave BPI (`axil_slave_bpi`) | done | done (simple + full random) | open | 1 outstanding, >= 4 cycles/access, no peripheral wait states |
| Register-file stub (`bpi_regfile_stub`) | done (sim only) | via slave BPI TBs | — | Stand-in peripheral for TBs |
| AXI4-Lite master BPI (`axil_master_bpi`) | done | done | open | Native cmd/rsp to AXI-Lite, 1 outstanding |
| Master + slave BPI integration | — | done (`tb_axil_master_slave`) | — | |
| I-side master BPI (full AXI4) | on hold | | | Not developed yet (team decision) |
| D-side master BPI (full AXI4) | open | open | open | |
| Address decoder | done (inside `axil_xbar`) | via xbar TB | open | Placeholder map: 3x 4 KiB at 0x4000_0000/1000/2000 until the top-level team gives the real one |
| AXI4-Lite crossbar (`axil_xbar`) | done | done (2x3 stress + system TB) | open | N_M x N_S, round-robin per slave, DECERR default slave, 1 rd + 1 wr in flight per master |
| AXI4-to-Lite bridge | open | open | open | |
| Skid buffer (`axil_skid`) | done | done | open | Full throughput, no comb. in-to-out path; REG=0 gives wires |
| Peripheral FIFO | open | open | open | |

All 7 bus testbenches pass in Verilator 5.020 (2026-12-14); still to be confirmed in Vivado xsim.

### CGU (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| Clock generation unit | open | open | |

### Toolchain (1)
| Item | Status | Notes |
|---|---|---|
| CMake build | open | |
| Support for all instructions | open | |
| Regression | open | |
| Memory map (SW side) | open | |

### IRQ (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| IRQ handling (inside CPU) | open | open | |

### ICU (1)
| Module | RTL | TB | Notes |
|---|---|---|---|
| Interrupt control unit | open | open | Receives peripheral IRQs |

### Pipeline + Hazards (2)
| Module | RTL | TB | Notes |
|---|---|---|---|
| Pipeline (inside CPU) | open | open | |
| Hazard unit | open | open | |

### QSPI (2)
Code in `src/qspi/`, testbench in `tb/qspi/`.

| Module | RTL | TB | Notes |
|---|---|---|---|
| QSPI controller, register mode (`qspi_top`) | done | done (`tb_qspi_top`) | Read/write via registers, TX/RX FIFO, IRQ, 32-bit AXI4-Lite slave |
| XIP (execute in place) | open | open | Required by the course plan |
| Code split / boot copy flash → I-Mem | open | open | Needs an AXI master port to load I-Mem |
| 64-bit bus attachment | open | open | Bus data path is 64-bit; `qspi_top` slave is 32-bit |

### Scan test (TAP + scan chain)
The course plan requires a TAP controller and a scan chain but does not assign them to a team yet.

| Module | RTL | TB | Notes |
|---|---|---|---|
| TAP controller | open | open | Owner to be decided |
| Scan chain | open | open | Owner to be decided |
