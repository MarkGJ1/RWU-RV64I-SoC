# RWU-RV64I-SoC
A RISC-V chip developed by students at the University of Ravensburg-Weingarten.

## About the project
A scan-testable, pipelined **RV64I** microprocessor written in SystemVerilog, built in the
M.Sc. SoC course (WS26).

- **Core:** pipelined RV64I with register file, ALU, instruction decoder, hazard unit and
  interrupt handling.
- **Memories:** separate I-Mem and D-Mem, plus external flash.
- **Interconnect:** AXI4 to the memories, AXI4-Lite to the peripherals.
- **Testability:** a single clock domain, a TAP controller and a scan chain, so that a
  simple scan test can be shown.
- **Software:** system software in Assembler/C, built with a CMake toolchain.
- **Tools:** simulation in ModelSim/Vivado, synthesis with Vivado (target board: Zybo).

## How to contribute
**Please read this before you push anything.** These rules keep `main` clean and the
history easy to follow for everyone.

### Setup (once)
1. **Install Git.**
   - **Windows:** [Git for Windows](https://git-scm.com/download/win). It includes
     *Git Bash*, a terminal for all commands below. If you prefer a full Unix-like
     environment, [MSYS2](https://www.msys2.org/) with its `git` package works too.
   - **Prefer a GUI?** [GitHub Desktop](https://desktop.github.com/) (Windows/macOS)
     does clone, branch, commit, push and PRs with buttons.
   - **Linux/macOS:** install `git` with your package manager (`apt install git`,
     `brew install git`, ...).
2. **Clone the repository:**
   ```sh
   git clone https://github.com/MarkGJ1/RWU-RV64I-SoC.git
   cd RWU-RV64I-SoC
   ```

### Workflow (every change)
1. **Never push to `main` directly.** Every change goes through a branch and a pull request (PR).
2. **Create a branch** named `<your initials or user name>/<part>`, in path format:
   ```sh
   git checkout main
   git pull --rebase
   git checkout -b jdoe/alu-adder
   ```
3. **Put your files in your block's folders**: RTL in `src/<block>/`, testbenches in
   `tb/<block>/`, Vivado scripts in `tcl/<block>/`. Create the folders before you push
   (e.g. `src/alu/`, `tb/alu/`).
4. **Stay inside your own folders.** Don't change another team's files. Changes to shared
   files (this README, `.gitignore`, ...) go in their own, separate PR.
5. **Don't commit generated files**: Vivado projects, `build/`, `.Xil/`, `*.jou`, `*.log`
   (most are already in `.gitignore`).
6. **Add, commit, push**, then open a PR on GitHub:
   ```sh
   git add src/alu/alu.sv tb/alu/tb_alu.sv
   git commit -m "alu: add adder and testbench"
   git push -u origin jdoe/alu-adder
   ```
   Commit messages start with the block: `<block>: short summary`
   (e.g. `regfile: fix write enable`).
7. **Wait for a colleague to review your PR** before merging. You may skip the review for
   your very first PR, or when time is short.
8. **Keep the history linear: only one team member merges at a time, and rebase onto
   `main` right before merging.**
   ```sh
   git fetch
   git rebase origin/main
   git push --force-with-lease
   ```
   Then merge on GitHub with **"Squash and merge"** or **"Rebase and merge"**, never with
   a merge commit.
9. **Clean up after the merge:** delete the remote branch (button on the PR, or the
   *Branches* page on GitHub) and your local one:
   ```sh
   git checkout main
   git pull --rebase
   git branch -d jdoe/alu-adder
   git fetch --prune
   ```

More commands: [Git cheat sheet](docs/git-cheatsheet.md).

**Questions?** Send Marko ([@MarkGJ1](https://github.com/MarkGJ1)) a message. If you'd like
something about these rules or the repository changed, bring it up and we'll discuss it.

## Repository layout
| Path | Contents |
|---|---|
| `src/<block>/` | Synthesizable RTL, one folder per block |
| `tb/<block>/` | Testbenches for that block |
| `tcl/<block>/` | Vivado TCL scripts: create the project and run the block's simulations |
| `formal/<block>/` | Formal checks for that block, with a README on how to run them |
| `docs/` | Specifications and other documentation (e.g. the [Git cheat sheet](docs/git-cheatsheet.md)) |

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
| Bus + BPI | AXI4 and AXI4-Lite bus: BPIs, crossbar, bus top level | done |
| CGU | Clock generation unit | open |
| Toolchain | CMake, all instructions, regression, memory map | open |
| IRQ | IRQ handling (inside CPU) | open |
| ICU | Interrupt control unit | open |
| Pipeline + Hazards | Pipeline, hazard unit | open |
| QSPI | QSPI controller (register mode) | done |
| QSPI | XIP, boot copy flash → I-Mem | open |
| Scan test | TAP controller, scan chain (owner to be decided) | open |
