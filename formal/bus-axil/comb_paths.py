#!/usr/bin/env python3
"""Lists every combinatorial path from an input port to an output port.

usage: comb_paths.py netlist.json    (written by Yosys: prep -flatten; write_json)
"""
import json
import sys

mod = [m for m in json.load(open(sys.argv[1]))["modules"].values()
       if int(m["attributes"].get("top", "0"), 2)][0]
driver = {}                       # net bit -> cell that drives it
for cell in mod["cells"].values():
    for port, bits in cell["connections"].items():
        if cell["port_directions"][port] == "output":
            driver.update({b: cell for b in bits})
source = {b: name for name, p in mod["ports"].items()
          if p["direction"] == "input" for b in p["bits"]}

found = 0
for name, port in mod["ports"].items():
    if port["direction"] != "output":
        continue
    seen, todo, inputs = set(), list(port["bits"]), set()
    while todo:
        bit = todo.pop()
        if bit in seen or isinstance(bit, str):
            continue
        seen.add(bit)
        if bit in source:
            inputs.add(source[bit])
        cell = driver.get(bit)
        if cell is None or "ff" in cell["type"]:      # a register ends the path
            continue
        for p, bits in cell["connections"].items():
            if cell["port_directions"][p] == "input":
                todo += bits
    if inputs:
        found += 1
        print(f"  {name} <- {', '.join(sorted(inputs))}")
print("combinatorial outputs:", found)
