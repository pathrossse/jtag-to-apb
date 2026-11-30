# JTAG-to-APB Register Bridge

A Verilog RTL project that lets a JTAG tester read and write registers on an APB bus. A self-checking SystemVerilog testbench sends commands through the JTAG pins and verifies the resulting data and status.

## How it works

The JTAG Test Access Port (TAP) runs on `TCK`. It supports `IDCODE` for device identification, `BYPASS` for a one-bit scan path, and `REGACC` for register access. A 42-bit REGACC command contains a start bit, a read/write bit, an 8-bit address, and 32 bits of write data.

When the TAP accepts a command, it holds the command fields steady and flips a request bit. A two-flop synchronizer carries that bit to the APB master, which runs on `PCLK`. The master performs the transfer and flips an acknowledgement bit. A second two-flop synchronizer carries the acknowledgement back to the TAP. The bridge handles one outstanding request at a time. The tester polls REGACC to read the busy, error, and dropped-request flags and the returned data.

For example, the testbench writes `0xDEADBEEF` to address `0x04` and reads it back through JTAG. Address `0x00` is a read-only ID register. Addresses `0x04` through `0x1C` hold seven word-aligned read/write registers.

## Reset behavior

`TRST` resets the TAP and its selected instruction. An APB transfer already in flight can finish. System reset clears the handshake, APB master, and APB register file while preserving the TAP state and instruction. Reset release is synchronized in each clock domain.

## Run the simulation

Install Icarus Verilog and run the simulation from the repository root:

```sh
sh run.sh
```

The script compiles the Verilog modules in `rtl/` and runs the self-checking
SystemVerilog testbench in `tb/`. A successful run prints `ALL TESTS PASSED`.
The testbench exits with a nonzero status if a check fails or the run times out.

Icarus Verilog 12.0 produced this summary from a clean checkout:

```text
==== 51 checks, 0 errors ====
ALL TESTS PASSED
```

For EDA Playground, select **SystemVerilog/Verilog** and **Icarus Verilog**. Put the four Verilog source files from `rtl/` in the Design pane and the SystemVerilog testbench in the Testbench pane. Enable **Open EPWave after run** to view the generated `jtag_apb.vcd`.

The testbench checks register readback, invalid accesses, requests submitted while busy, and TAP reset during an APB transfer. In the waveform, follow `req_toggle` into `psel`, `penable`, and `pready`, then watch `ack_toggle` and its synchronized copy `a2`.

## Waveform

![EPWave trace of a TAP-only reset with no APB transaction](jtag.png)

*TAP-only reset near 213 µs leaves the handshake toggles unchanged and does not assert `psel`.*

## Scope

This project demonstrates TAP-based register access and clock-domain crossing in RTL simulation. Full boundary-scan compliance and hardware CDC sign-off are outside the project scope.

## License

[MIT](LICENSE)
