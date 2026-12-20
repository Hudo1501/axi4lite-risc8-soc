# =============================================================================
# Makefile  -  one-word commands for the P5 project
#   In Ubuntu (project folder):
#     make sim          RTL simulation of the whole chip         (Part I)
#     make exp          all simulation experiments in one table  (Part K)
#     make lec          logic equivalence check                  (Part N)
#     make gls          gate-level simulation                    (Part N)
#     make flow         layout at 100 MHz -> runs/run_100mhz      (Part O)
#     make flow200      layout at 200 MHz -> runs/run_200mhz      (Part Q)
#     make summary      signoff PASS/FAIL table, latest run      (Part P)
#   In the tool shell (librelane --dockerized):
#     make synth        Yosys synthesis                          (Part L)
#     make sta          OpenSTA pre-layout timing                (Part M)
# =============================================================================
CXX      ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall -Wextra
FLOW     ?= librelane --dockerized

.PHONY: sim exp synth sta lec gls flow flow200 summary clean

sim:
	bash scripts/run_sim.sh

exp:
	bash scripts/run_experiments.sh

synth:
	bash scripts/run_synth.sh

sta:
	bash scripts/run_sta.sh

lec:
	bash scripts/run_lec.sh

gls:
	bash scripts/run_gls.sh

flow:
	$(FLOW) --run-tag run_100mhz config.json

flow200:
	$(FLOW) --run-tag run_200mhz config_200mhz.json

scripts/signoff_summary: scripts/signoff_summary.cpp
	$(CXX) $(CXXFLAGS) -o $@ $<

summary: scripts/signoff_summary
	./scripts/signoff_summary

clean:
	rm -rf sim results reports scripts/signoff_summary
