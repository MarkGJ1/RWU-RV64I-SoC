# RWU-RV64I — Bus Subsystem (AXI4 / AXI4-Lite / BPI)

> Living context file for the Claude Project. Update it when a decision is made,
> not after every chat. Last reviewed: 2026-12-30

---

## 1. Project at a glance
- **What:** Scan-testable, pipelined RV64I microprocessor in SystemVerilog — RWU M.Sc. SoC course (Prof. Dr.-Ing. Siggelkow, WS26)
- **Team:** Marko Gjorgjievski, Abdul Wassif (bus subsystem); other team members own the rest of the chip
- **My scope:** AXI bus + BPIs (bus protocol interfaces)
  - Address decoders
  - Full AXI4 master BPIs (fetch, load/store, QSPI) and memory slave BPIs (I-mem, D-mem)
  - AXI4-Lite interconnect (crossbar)
  - AXI4-Lite slave BPIs for peripherals
  - Bus top level (`bus_top`): only bus components
  - Skid buffer
- **Not my scope:** memory map (top-level team), core pipeline, memories, TAP/scan chain, peripherals themselves (including any FIFOs in them), connecting the core, memories and peripherals to `bus_top` (top-level team). Don't edit other teams' files

## 2. Milestones
| Milestone | Deadline | Status |
|---|---|---|
| Block spec | 03.11.26 08:00 | done |
| Simulation | 15.12.26 17:30 | done |
| Synthesis | 12.01.27 17:30 | open |
| Final spec + presentation | 19.01.27 17:30 | open |

## 3. Architecture (current)
- Single clock for the whole chip (scan testability) → **no CDC FIFOs**
- Asynchronous, active-low reset in every bus module, as in the QSPI block (D14)
- Every AXI connection is drawn as **master BPI → slave BPI**
- The fetch and load/store pipeline stages are the bus masters. Each one drives two master BPIs: full AXI4 to its memory and AXI4-Lite to the crossbar

| Link | Protocol | Master BPI | Slave BPI |
|---|---|---|---|
| Fetch → I-mem (reads) | AXI4 | `axi4_master_bpi` | `axi4_mem_slave_bpi` |
| QSPI → I-mem (writes, boot copy) | AXI4 | `axi4_master_bpi` | same I-mem slave BPI |
| Load/store → D-mem | AXI4 | `axi4_master_bpi` | `axi4_mem_slave_bpi` |
| Fetch → crossbar (XIP from flash) | AXI4-Lite | `axil_master_bpi` | in the crossbar |
| Load/store → crossbar | AXI4-Lite | `axil_master_bpi` | in the crossbar |
| Crossbar → QSPI, peripherals P1..Pn | AXI4-Lite | in the crossbar | `axil_slave_bpi`, one per peripheral |

- **Bus top level (`bus_top`):** wires all BPIs and the crossbar together, no logic of its own. The core, both memories, the QSPI and the peripherals are outside; the top-level team connects them to its ports:

| Ports of `bus_top` | Connects to |
|---|---|
| `fetch_mem_*`, `fetch_lite_*` | Fetch stage: I-mem, peripheral bus |
| `ls_mem_*`, `ls_lite_*` | Load/store stage: D-mem, peripheral bus |
| `qspi_mem_*` | QSPI: writes the program into I-mem |
| `periph_*` | Registers of the QSPI and the peripherals, `N_PERIPH` of them (default 3, no. 0 planned for the QSPI) |
| `imem_*`, `dmem_*` | Synchronous memory ports |

- **QSPI:** no 64-to-32-bit adapter in the bus (D15). The current `qspi_top` has its own 32-bit AXI4-Lite slave, so it doesn't fit the `periph_*` port as it is
- **Boot:** the core first runs from the QSPI NOR flash (XIP, through the QSPI's AXI4-Lite port). That software starts the copy flash → I-mem, which the QSPI does as an AXI4 master
- **Memory map:** owned by the top-level team. `bus_top` uses placeholders until the real map exists: I-mem 0x0000_0000, D-mem 0x2000_0000 (64 KB each), peripherals from 0x4000_0000 (4 KB each)
- Peripheral IRQs → ICU

### Design notes (suggestions, not decided)
- No arbiter at I-mem as long as fetch only reads and the QSPI only writes. A second reader or writer changes that
- AXI gives no ordering between reads and writes (IHI0022H A3.3, A6.1). Boot code must poll a QSPI done bit before it jumps to I-mem, and the QSPI may set that bit only after its last write response
- Don't hold the core in reset during the copy: software starts it, so the core has to run
- Keep the generic BPIs unchanged. Add thin fetch and load/store wrappers only if the core's signals don't match
- The fetch and load/store stages pick the AXI4 or the AXI4-Lite port by address. `bus_top` doesn't check that
- A slow QSPI burst into I-mem holds up fetches from I-mem until it ends (one transaction at a time)
- The chip needs one reset synchronizer (assert at once, release in step with the clock), with a bypass for scan. Neither the bus nor `qspi_top` has one

### Fetch side: what an adapter would need (IF stage, not started)
- Core side in: `fetch_pc`, `fetch_req`, `flush` (+ stall from hazard unit); core side out: `instr`, `instr_valid`, `stall_req`, `fetch_err`. To be confirmed by the core team
- Selects the 32-bit half of a 64-bit read via `PC[2]`; drops stale responses after a redirect
- ARPROT instruction bit set, ARCACHE non-cacheable (parameters `PROT`, `CACHE` of `axi4_master_bpi`)

## 4. Decision log (ADR-lite)
| # | Decision | Why | Date |
|---|---|---|---|
| D1 | RV64I, not RV32I | Course requirement | WS26 |
| D2 | Single clock domain | Scan testability | — |
| D3 | No I-cache | Confirmed by professor | — |
| D4 | First module: simple AXI4-Lite slave BPI, Cummings 4-always FSM, 1 outstanding txn, no skid buffer | Get a verified baseline before optimizing | — |
| D5 | Verification: module + testbench (Vivado 2024.1 xsim) first, then formal with yosys | — | — |
| D6 | AXI signal names in uppercase, as in the spec | Matches IHI0022H and existing RTL | 2026-12-14 |
| D7 | ~~Full-AXI4 I-side master BPI on hold~~ Replaced by D10 | Team decision | 2026-12-14 |
| D8 | Full AXI4 with bursts on both memory links (I-mem and D-mem) | Professor's requirement | 2026-12-24 |
| D9 | Generic BRAM stands in for I-mem and D-mem | Real memories not known yet | 2026-12-24 |
| D10 | One generic AXI4 burst master BPI: shared read/write FSM, one burst open at a time | Usable for every AXI4 link before the memories are known | 2026-12-25 |
| D11 | XIP fetches use the QSPI's AXI4-Lite port, through the crossbar | — | 2026-12-26 |
| D12 | Software starts the copy flash → I-mem | — | 2026-12-26 |
| D13 | JTAG is not a bus master | — | 2026-12-26 |
| D14 | Asynchronous, active-low reset in every bus module | Same as the QSPI block | 2026-12-27 |
| D15 | No 64-to-32-bit adapter for the QSPI in the bus top level | Connecting the parts is up to the top-level team | 2026-12-29 |
| D16 | No peripheral FIFO from the bus team | — | 2026-12-29 |
| D17 | Scan chain is inserted by Cadence Modus DFT, no scan logic or scan ports in our RTL | — | 2026-12-29 |
| D18 | Unmapped addresses on the AXI4 memory links return SLVERR from the memory slave BPI | The link has no interconnect that could return DECERR; the core sees the same error bit | 2026-12-29 |

## 5. Open questions
None left on our side. For other teams:
- [ ] Top-level: final address ranges for flash window, QSPI registers, memories and peripherals. Who builds the reset synchronizer?
- [ ] Core: request and stall signals of fetch and load/store; can fetch stall? Do bus errors become access-fault traps?
- [ ] Memories: AXI or raw SRAM ports? Sizes and read latency? The course plan loads I-mem via JTAG: is that still needed next to the QSPI copy? It would need its own way into the memory, since JTAG is not a bus master (D13)
- [ ] QSPI: who adds the AXI4 master port, copy registers, done bit and XIP window, and when? Who fits its 32-bit AXI4-Lite port to the 64-bit `periph_*` port?

## 6. Conventions
- **Language:** SystemVerilog (synthesizable subset for RTL)
- **FSM style:** Cummings/Chambers SNUG 2019 (Part I)
- **Naming:** AXI signals per IHI0022H names in UPPERCASE (`AWVALID`, `AWREADY`, ...); asynchronous active-low reset `ARESETn`, clock `ACLK`. Crossbar ports add an `s_`/`m_` prefix (`s_AWVALID`, `m_AWVALID`)
- **Tools:** Vivado 2024.1 (in Docker on Ubuntu), xsim for simulation; target board Zybo (1st gen); yosys for formal
- **Every module ships with:** testbench, port table, short description of its FSM/handshake behavior
- **Testbenches:** `tb/<bus>/directed/` = short, readable, one printed line per check (`tb_<module>_directed`); `tb/<bus>/regression/` = random, self-checking, run after every RTL change (`tb_<module>`)
- **xsim pitfall:** don't pass `cond ? "a" : "b"` directly to a task's `string` argument, it crashes the xsim 2024.1 kernel; use if/else
- **Contributing:** branch, commit and PR rules are in `README.md`
- **Spec documents:** LaTeX, professor's template ("Spezifikation: How To")

## 7. References (uploaded to Project knowledge)
- AMBA AXI spec IHI0022H
- ZipCPU wb2axip / AXI-Lite formal properties
- Cummings & Chambers, SNUG 2019 SV FSM paper Part I
- Block spec (submitted 03.11.26)
- Background, not a source for the bus RTL: Harris & Harris, *Digital Design and Computer Architecture, RISC-V Edition* (core pipeline); Wang, Wu & Wen, *VLSI Test Principles and Architectures* (scan design rules)
- AXI4-Lite: `src/bus-axil/`, `tb/bus-axil/`, `tcl/bus-axil/`
- Full AXI4: `src/bus-axi4/`, `tb/bus-axi4/`, `tcl/bus-axi4/`
- Bus top level: `src/bus-top/`, `tb/bus-top/`, `tcl/bus-top/`
- Formal checks: `formal/<block>/`, run with `sh run.sh`, see the README there
- `tcl/bus-axi4/` and `tcl/bus-top/` need `tcl/bus-axil/bus_axil_sim.tcl`

## 8. Module status
| Module | RTL | TB | Formal | Notes |
|---|---|---|---|---|
| AXI4-Lite slave BPI (`axil_slave_bpi`) | done | done (directed + regression) | passes | 1 outstanding, >= 4 cycles/access, no peripheral wait states |
| Register-file stub (`bpi_regfile_stub`) | done (sim only) | via slave BPI TBs | — | Stand-in peripheral for TBs |
| AXI4-Lite master BPI (`axil_master_bpi`) | done | done (directed + regression) | passes | Native cmd/rsp to AXI-Lite, 1 outstanding |
| Master + slave BPI integration | — | done (regression: `tb_axil_master_slave`) | — | |
| AXI4 burst master BPI (`axi4_master_bpi`) | done | done (directed + regression) | passes | Generic, for fetch, load/store and QSPI. Splits at 256 beats and 4 KB, 1 burst open |
| AXI4 memory slave BPI (`axi4_mem_slave_bpi`) | done | done (directed + regression) | passes | For I-mem and D-mem. INCR/WRAP/FIXED, 1 transaction at a time |
| Generic memory (`generic_bram`) | done | via AXI4 BPI TBs | passes (16 words) | Stand-in for I-mem and D-mem (D9) |
| Bus top level (`bus_top`) | done | done (directed) | not planned | Wiring only, see sec. 3. No random test yet |
| Fetch and load/store adapters | open | | | Only if the core's signals need them |
| Address decoder | done (inside `axil_xbar`) | via xbar TB | with the crossbar | Placeholder map until the top-level team gives the real one |
| AXI4-Lite crossbar (`axil_xbar`) | done | done (directed + 2x3 regression + `tb_axil_system`) | passes | N_M x N_S, round-robin per slave, DECERR default slave, 1 rd + 1 wr in flight per master |
| Skid buffer (`axil_skid`) | done | done (directed + regression) | passes | Full throughput, no comb. in-to-out path; REG=0 gives wires |

**Simulation:** all 16 bus tests pass in Vivado 2024.1 xsim with the asynchronous reset (2026-12-29): 11 AXI4-Lite (4 directed, 7 regression), 4 full AXI4 (2 directed, 2 regression) and the directed `bus_top` test (41 checks). `tb_axil_xbar_directed` reports false failures in Verilator 5.020; use xsim or Icarus for it.

**Formal:** "passes" = full proof of the AXI rules with yosys on the asynchronous-reset RTL (rerun 2026-12-29). Five extra checks fail, as expected: they test READY within 16 cycles, which AXI only recommends. Files and result tables: `formal/bus-axil/`, `formal/bus-axi4/`.

**Synthesis:** not run in Vivado yet, and there is no script for it.
