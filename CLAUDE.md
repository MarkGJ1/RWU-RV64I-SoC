# RWU-RV64I — Bus Subsystem (AXI4 / AXI4-Lite / BPI)

> Living context file for the Claude Project. Update it when a decision is made,
> not after every chat. Last reviewed: 2026-12-24

---

## 1. Project at a glance
- **What:** Scan-testable, pipelined RV64I(F) microprocessor in SystemVerilog — RWU M.Sc. SoC course (Prof. Dr.-Ing. Siggelkow, WS26)
- **Team:** Marko Gjorgjievski, Abdul Wassif (bus subsystem); other team members own the rest of the chip
- **My scope:** AXI bus + BPIs (bus protocol interfaces)
  - Address decoders
  - I-side and D-side AXI4 master BPIs
  - AXI4-Lite interconnect (crossbar)
  - AXI4-Lite slave BPIs for peripherals
  - FIFOs, skid buffer
- **Not my scope:** memory map (top-level team), core pipeline, TAP/scan chain, peripherals themselves

## 2. Milestones
| Milestone | Deadline | Status |
|---|---|---|
| Block spec | 03.11.26 08:00 | done |
| Simulation | 15.12.26 17:30 | in progress |
| Synthesis | 12.01.27 17:30 | open |
| Final spec + presentation | 19.01.27 17:30 | open |

## 3. Architecture (current)
- Single clock for the whole chip (scan testability) → **no CDC FIFOs**
- Full AXI4 links: core ↔ I-mem, core ↔ D-mem
- AXI4-Lite crossbar for peripherals; **2 masters** (I-side + D-side), arbitration per slave port
- No I-cache → I-side needs no bursts (ARLEN = 0)
- Instruction fetch from QSPI NOR flash required → AXI4-to-Lite bridge (returns RLAST/RID, rejects bursts)
- QSPI controller is both slave and master (loads I-mem) → I-mem slave BPI needs write channels + 2-master arbiter
- Every AXI connection is drawn as **master BPI → slave BPI**
- Peripheral IRQs → ICU

### I-side master BPI (IF stage, beside PC)
- Core side in: `fetch_pc`, `fetch_req`, `flush` (+ stall from hazard unit)
- Core side out: `instr`, `instr_valid`, `stall_req`, `fetch_err`
- AXI: AR + R channels, ARID/RID; ARPROT instr bit set, ARCACHE non-cacheable; ARLOCK/ARQOS tied off; AW/W/B tied off
- Selects 32-bit half of 64-bit read via `PC[2]`; drops stale responses after redirect

## 4. Decision log (ADR-lite)
| # | Decision | Why | Date |
|---|---|---|---|
| D1 | RV64I, not RV32I | Course requirement | WS26 |
| D2 | Single clock domain | Scan testability | — |
| D3 | No I-cache | Confirmed by professor | — |
| D4 | First module: simple AXI4-Lite slave BPI, Cummings 4-always FSM, 1 outstanding txn, no skid buffer | Get a verified baseline before optimizing | — |
| D5 | Verification: module + testbench (Vivado 2024.1 xsim) first, then formal with yosys | — | — |
| D6 | AXI signal names in uppercase, as in the spec | Matches IHI0022H and existing RTL | 2026-12-14 |
| D7 | Full-AXI4 I-side master BPI on hold; don't develop yet | Team decision | 2026-12-14 |

## 5. Open questions
- [ ] Does the course *require* full AXI4 on the I-side, or is Lite enough?
- [ ] Who owns the full-AXI4 slave BPIs for I-mem/D-mem? Do memories expose AXI or raw SRAM ports?
- [ ] XIP vs copy-to-I-mem vs both; load trigger (SW register write or HW boot sequence)?
- [ ] DECERR / default-slave behavior
- [ ] Scan / reset / CGU interaction with the bus
- [ ] JTAG as bus master or not?

## 6. Conventions
- **Language:** SystemVerilog (synthesizable subset for RTL)
- **FSM style:** Cummings/Chambers SNUG 2019 (Part I)
- **Naming:** AXI signals per IHI0022H names in UPPERCASE (`AWVALID`, `AWREADY`, ...); active-low reset `ARESETn`, clock `ACLK`. Crossbar ports add an `s_`/`m_` prefix (`s_AWVALID`, `m_AWVALID`)
- **Tools:** Vivado 2024.1 (in Docker on Ubuntu), xsim for simulation; target board Zybo (1st gen); yosys for formal
- **Every module ships with:** testbench, port table, short description of its FSM/handshake behavior
- **Testbenches:** `tb/bus-axil/directed/` = short, readable, one printed line per check (`tb_<module>_directed`); `tb/bus-axil/regression/` = random, self-checking, run after every RTL change (`tb_<module>`)
- **xsim pitfall:** don't pass `cond ? "a" : "b"` directly to a task's `string` argument, it crashes the xsim 2024.1 kernel; use if/else
- **Spec documents:** LaTeX, professor's template ("Spezifikation: How To")

## 7. References (uploaded to Project knowledge)
- AMBA AXI spec IHI0022H
- ZipCPU wb2axip / AXI-Lite formal properties
- Cummings & Chambers, SNUG 2019 SV FSM paper Part I
- Block spec (submitted 03.11.26)
- RTL: `src/bus-axil/`, testbenches: `tb/bus-axil/`, Vivado scripts: `tcl/bus-axil/`

## 8. Module status
| Module | RTL | TB | Formal | Notes |
|---|---|---|---|---|
| AXI4-Lite slave BPI (`axil_slave_bpi`) | done | done (directed + regression) | open | 1 outstanding, >= 4 cycles/access, no peripheral wait states |
| Register-file stub (`bpi_regfile_stub`) | done (sim only) | via slave BPI TBs | — | Stand-in peripheral for TBs |
| AXI4-Lite master BPI (`axil_master_bpi`) | done | done (directed + regression) | open | Native cmd/rsp to AXI-Lite, 1 outstanding |
| Master + slave BPI integration | — | done (regression: `tb_axil_master_slave`) | — | |
| I-side master BPI (full AXI4) | on hold (D7) | | | Don't develop yet |
| D-side master BPI (full AXI4) | | | | |
| Address decoder | done (inside `axil_xbar`) | via xbar TB | open | Placeholder map: 3x 4 KiB at 0x4000_0000/1000/2000 until top-level team gives the real one |
| AXI4-Lite crossbar (`axil_xbar`) | done | done (directed + 2x3 regression + `tb_axil_system`) | open | N_M x N_S, round-robin per slave, DECERR default slave, 1 rd + 1 wr in flight per master |
| AXI4-to-Lite bridge | | | | |
| Skid buffer (`axil_skid`) | done | done (directed + regression) | open | Full throughput, no comb. in-to-out path; REG=0 gives wires |
| Peripheral FIFO | | | | |

TB status: all 11 bus tests (4 directed, 7 regression) pass in Vivado 2024.1 xsim (2026-12-24). `tb_axil_xbar_directed` reports false failures in Verilator 5.020; use xsim or Icarus for it.
