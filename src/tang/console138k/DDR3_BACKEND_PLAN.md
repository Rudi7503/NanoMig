# Tang Console 138K – Optionales DDR3-Backend für `sprite_engine`

## Ziel
Die `sprite_engine` (`avm_*`, Avalon-MM 64-Bit, Burst 4) auf dem Tang Console 138K optional von der geteilten `16`-Bit-SDRAM-Schnittstelle (`p2`, mit CPU `68020` und Audio) entkoppeln — **ohne** den gemeinsamen Core (`src/sprite_engine/`, `minimig.v`) oder die MiSTer-Integration zu verändern.

## Aktuelle verifizierte Basis (`41179a2` / `46983F64`)
- **Bitstream:** `46983F64F698C765EF2C642084A1B0A7CF692E3DFE0A7CA4047738A87DA87F86` (Backup: `src/impl/pnr/nanomig_tc138k_46983f64.fs`)
- **OSD (`F12`):** funktioniert zuverlässig (`clk85 -> spi_dir = 11.594 ns`, `clk28 -> spi_dir = 11.864 ns`, `snap_data -> status_hold = 7.358 ns`, `mcu/* -> clk28 = 14.363 ns`, `0` `sysctrl/*` in Top 25).
- **Sprite Engine:** `4 px/clk` Quad-Bank Linebuffer (`8×512×32`, `BSRAM = 78/340`) + `BLEND=11 (alpha=255) 2 px/clk` Fast-Path.
- **Hardware-Messung (`SpriteRoadStorm.hdf`, `5DB9AAA7...`):** `M:009`, `MC:07181`, `MO:007` (Limit `5477` Takte/Zeile).
- **Diagnose:** `sprite_mem_adapter.v` + `top.sv` (`P2_SPR`) nutzen bereits `256`-Bit Bursts und spekulativen Prefetch. Der Flaschenhals ist die geteilte `16`-Bit-SDRAM-Bandbreite auf `p2` (und die fehlende Cache-Kapazität für `> 1024 B`-Sprites und `80` Road-Slices).
- **Ergebnis Pattern-Cache-Umbau (`32`/`64` Slots Direct-Mapped):** Spart zwar `~1500` LUTs und `~600` FFs (`1`-Takt Lookup), aber alle 5 PnR-Läufe fielen bei `clk85` auf `61.7..83.7 MHz` (`sdram/sd_addr_*` Placement-Konflikt), sodass `41179a2` die aktuelle Golden Baseline bleibt.

## Architekturprinzip (Tang + MiSTer gemeinsam)
1. **Kein `#ifdef` in `src/sprite_engine/` oder `minimig.v`:** Das Avalon-MM-Interface (`avm_address[31:0]`, `avm_burstcount[3:0]`, `avm_read`, `avm_waitrequest`, `avm_readdata[63:0]`, `avm_readdatavalid`) bleibt die einzige Speicherschnittstelle.
2. **Board-spezifische Backend-Wahl nur in `top.sv`:**
   - **Standard (`SPR_USE_DDR3` aus):** `sprite_mem_adapter.v` → `p2`-SDRAM (wie `46983F64`).
   - **Option (`` `define SPR_USE_DDR3 ``):** `sprite_ddr3_adapter.v` → Gowin DDR3-IP (dedizierter Sprite-/Texturspeicher; CPU/Kickstart/AGA bleiben im SDRAM).
3. **Getrennte Projektdateien:**
   - `src/tang/console138k/sprite_ddr3_adapter.v` (dieser Stub)
   - `src/tang/console138k/nanomig_ddr3.cst` / `.sdc` (DDR3-Pins & -Timing **nicht** in die normale `nanomig.cst` mischen!)
   - `src/build_tc138k_ddr3.tcl` / eigenes Projekt `src/nanomig_tc138k_ddr3.gprj`
4. **Software-/MiSTer-Kompatibilität (offene Abstimmung mit Toby):**
   - Wie sollen Amiga-Demos Assets in den dedizierten DDR3-Sprite-Speicher bekommen?
     - Option A: Transparentes **Write-Through-/Mirror-Fenster** (Schreibzugriffe in z. B. einen definierten Chip-/FastRAM-Bereich werden asynchron in DDR3 gespiegelt).
     - Option B: Kleines **DMA-Copy-/Upload-Register** im Custom-Space (`$DFF83x`) + Feature-Bit in `SPR_STATUS` (`DDR3 present`).
   - MiSTer kann bei Option A/B denselben `avm_*`-Bus direkt an den bestehenden DDR3-Controller anbinden.
