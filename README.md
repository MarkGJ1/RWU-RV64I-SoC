# RWU-RV64I-SoC
A RISC-V chip developed by students at the University of Ravensburg-Weingarten.

## About the project
A scan-testable, pipelined **RV64I** microprocessor written in SystemVerilog, built in the
M.Sc. SoC course (WS26).

- **Bus system:** AXI. Full AXI4 links between the core and the instruction/data memories,
  and an AXI4-Lite crossbar for the peripherals.
- **Testability:** a single clock domain, a TAP controller and a scan chain, so that a
  simple scan test can be shown.
- **Software:** system software in Assembler/C, built with a CMake toolchain.
- **Tools:** simulation in ModelSim/Vivado, synthesis with Vivado (target board: Zybo).

## Repository layout
| Path | Contents |
|---|---|
| `src/<block>/` | Synthesizable RTL, one folder per block |
| `tb/<block>/` | Testbenches for that block |
| `tcl/<block>/` | Vivado TCL scripts: create the project and run the block's simulations |
| `docs/` | Specifications and other documentation |

## Module status
The modules follow the task split in the course plan. **Each team keeps its own rows up to date.**

Status: `done` · `in progress` · `open` · `on hold`

| Team | Module | Status |
|---|---|---|
| Top-level | Memory map, CPU top (PC, muxes), chip top | open |
| ALU | ALU | open |
| Register file | RegFile + environment | open |
| Instruction decoder | InstrDec (incl. IRQ) | open |
| Instruction memory | I-Mem (load via JTAG) | open |
| Data memory | D-Mem | open |
| GPIO | GPIO | open |
| Bus + BPI | AXI4-Lite master/slave BPIs, crossbar, skid buffer | done |
| Bus + BPI | Full-AXI4 I-side master BPI | on hold |
| Bus + BPI | Full-AXI4 D-side master BPI, AXI4-to-Lite bridge, peripheral FIFO | open |
| CGU | Clock generation unit | open |
| Toolchain | CMake, all instructions, regression, memory map | open |
| IRQ | IRQ handling (inside CPU) | open |
| ICU | Interrupt control unit | open |
| Pipeline + Hazards | Pipeline, hazard unit | open |
| QSPI | QSPI controller (register mode) | done |
| QSPI | XIP, boot copy flash → I-Mem | open |
| Scan test | TAP controller, scan chain (owner to be decided) | open |
