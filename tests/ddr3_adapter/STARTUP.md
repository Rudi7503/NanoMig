# Tang Console 138K DDR3 startup check

The reference clock runs even while the memory PLL is reset. A pulled-up
input alone gives no defined reset interval at configuration. This experiment
holds the DDR3 PLL and controller in reset together, then releases both on
the reference clock. The controller still sees the real PLL lock. The delay
approximates the [Sipeed key filter](https://github.com/sipeed/TangMega-138K-example/blob/77e500376807c1e11e16f18d35b21f839b1cda6f/ddr_memory/ddr_memory_test_uart/src/key_debounce.v#L23-L27).
It does not specify the external DRAM reset timing.

From the repository root with Icarus Verilog and a POSIX shell:

```sh
iverilog -g2012 -s tb_ddr3_startup -o /tmp/startup.vvp \
  tests/ddr3_adapter/tb_ddr3_startup.sv \
  src/tang/console138k/sprite_ddr3_adapter.v \
  src/tang/console138k_ddr3/ddr3_sprite_subsystem.v
vvp /tmp/startup.vvp
```

Require the final PASS line and no FATAL. Simulation uses stand-ins for
the generated Gowin modules. Keep this bench out of the synthesis project.
It checks both reset pins, delayed lock and calibration, one upload,
continued operation and a bouncing reset while idle. It cannot verify
physical training, placement, timing or recovery of an interrupted transfer.

## Hardware comparison

Use the same generated IP, routing options and LED probes as the control.
Keep the renderer on clk_85m. Start cold with sprite DMA off and a zero
list pointer. Record PLL lock, UI-clock activity, ddr_rst and calibration
before the first write. Check F12 and floppy independently. Only upload
when calibrated and idle, then verify readback. Stop on timeout. A pass
requires actual data as well as a calibration indication. Record the build
hash and timing report. Do not mix in the controller-only reset delay.

## Optional, separate placement experiment

The active constraints are unchanged. Compare the placed memory PLL, DLL
and clock divider with the [Sipeed constraints](https://github.com/sipeed/TangMega-138K-example/blob/77e500376807c1e11e16f18d35b21f839b1cda6f/ddr_memory/ddr_memory_test_uart/src/ddr3_1v4_hs.cst#L161-L163).
Skip this experiment if all sites already match. If they differ, first check
the generated instance paths and make sure no site is occupied by the HDMI
clock tree. Use a disposable build copy with the same RTL and options.
Append the three directives from `src/tang/console138k_ddr3/sipeed_placement.cst.example`
once to `src/tang/console138k_ddr3/nanomig_ddr3.cst` in that copy only.
Verify that each directive resolves and compare actual locations, setup
and hold results before testing. Reject ignored or conflicting constraints.
Never replace the full board constraints with the example.
