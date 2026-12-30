#!/bin/sh
# Usage:  sh run.sh axil_bpi [task]     slave BPI, master BPI, skid buffer
#         sh run.sh axil_xbar [task]    crossbar
# Free tools: pip install yowasp-yosys yices-solver
f=$1; shift
exec yowasp-sby --yosys yowasp-yosys --smtbmc yowasp-yosys-smtbmc --witness yowasp-yosys-witness \
     -f "$f.sby" "$@"
