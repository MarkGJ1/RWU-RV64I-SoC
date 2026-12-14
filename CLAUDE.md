# RWU-RV64I — Bus Subsystem (AXI4 / AXI4-Lite / BPI)

> Living context file for the Claude Project. Update it when a decision is made,
> not after every chat. Last reviewed: 2026-12-11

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
- **Naming:** AXI signals per IHI0022H names (`awvalid`, `awready`, ...); active-low reset `aresetn`
- **Tools:** Vivado 2024.1 (in Docker on Ubuntu), xsim for simulation; target board Zybo (1st gen); yosys for formal
- **Every module ships with:** testbench, port table, short description of its FSM/handshake behavior
- **Spec documents:** LaTeX, professor's template ("Spezifikation: How To")

## 7. References (uploaded to Project knowledge)
- AMBA AXI spec IHI0022H
- ZipCPU wb2axip / AXI-Lite formal properties
- Cummings & Chambers, SNUG 2019 SV FSM paper Part I
- Block spec (submitted 03.11.26)
- RTL + testbenches: `rtl/`, `tb/`

## 8. Module status
| Module | RTL | TB | Formal | Notes |
|---|---|---|---|---|
| AXI4-Lite slave BPI | | | | |
| AXI4-Lite master BPI (test) | | | | |
| I-side master BPI | | | | |
| D-side master BPI | | | | |
| Address decoder | | | | |
| AXI4-Lite crossbar | | | | |
| AXI4-to-Lite bridge | | | | |
| Skid buffer | | | | |
| Peripheral FIFO | | | | |
