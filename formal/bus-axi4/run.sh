#!/bin/sh
# Usage:  sh run.sh axi4_mem_slave_bpi [task]    memory slave BPI, generic_bram
#         sh run.sh axi4_master_bpi [task]       burst master BPI
# Free tools: pip install yowasp-yosys yices-solver
f=$1; shift
exec yowasp-sby --yosys yowasp-yosys --smtbmc yowasp-yosys-smtbmc --witness yowasp-yosys-witness \
     -f "$f.sby" "$@"
