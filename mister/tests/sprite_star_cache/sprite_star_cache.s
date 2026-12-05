; ==============================================================================
; NanoMig 85.59MHz Sprite Engine - 640x256 Star Cache-Stress Demo
; 8 unique 16x16 CLUT8 stars (with transparency) in 16-slot Pattern Cache
; 255 moving sprites in 256-slot Descriptor Cache (double-buffered @ 50Hz)
; Auto-switches every 5s between:
;   Mode 0: 255 Stars Parallax + Sine Swarm
;   Mode 1: Scanline-Band Stresstest (~96 stars in one tight Y band + 159 below)
;   Mode 2: Scale (2x, 1/2, H_FLIP) + ADD-Glow Mix over colored Amiga bars
; Controls: RMB = Next mode immediately, LMB = Exit
; ==============================================================================

                SECTION Code,CODE

SPR_LIST_PTR_HI EQU $DFF820
SPR_LIST_PTR_LO EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_ADDR    EQU $DFF826
SPR_PAL_DATA_H  EQU $DFF828
SPR_PAL_DATA_L  EQU $DFF82A

VPOSR           EQU $DFF004
POTGOR          EQU $DFF016

; exec.library
_LVOOpenLibrary  EQU -408
_LVOCloseLibrary EQU -414

; intuition.library
_LVOOpenScreen   EQU -198
_LVOCloseScreen  EQU -66

; graphics.library
_LVOText         EQU -60
_LVOMove         EQU -240
_LVOSetRGB4      EQU -288
_LVORectFill     EQU -306
_LVOSetAPen      EQU -342
_LVOSetBPen      EQU -348

sc_ViewPort      EQU 44
sc_RastPort      EQU 84

NUM_STARS        EQU 511
MAX_STARS        EQU 2048
MODE_FRAMES      EQU 250                ; 5 seconds @ 50Hz PAL
SPAWN_FRAMES     EQU 5                  ; 0.1 seconds @ 50Hz PAL

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                ; Open intuition.library
                MOVE.L  4.W,A6
                LEA     IntName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,IntBase
                BEQ     .cleanup

                ; Open graphics.library
                MOVE.L  4.W,A6
                LEA     GfxName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,GfxBase
                BEQ     .cleanup

                ; Open 640x256 PAL Hires Non-Laced Screen (4 colors)
                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup
                MOVE.L  D0,A2

                ; Set 4-color screen palette (vivid bars for transparency/ADD test)
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #1,D1
                MOVEQ   #1,D2
                MOVEQ   #3,D3
                JSR     _LVOSetRGB4(A6)

                LEA     sc_ViewPort(A2),A0
                MOVEQ   #1,D0
                MOVEQ   #15,D1
                MOVEQ   #15,D2
                MOVEQ   #15,D3
                JSR     _LVOSetRGB4(A6)

                LEA     sc_ViewPort(A2),A0
                MOVEQ   #2,D0
                MOVEQ   #1,D1
                MOVEQ   #7,D2
                MOVEQ   #11,D3
                JSR     _LVOSetRGB4(A6)

                LEA     sc_ViewPort(A2),A0
                MOVEQ   #3,D0
                MOVEQ   #11,D1
                MOVEQ   #4,D2
                MOVEQ   #1,D3
                JSR     _LVOSetRGB4(A6)

                ; Draw colored Amiga backdrop bars (Y=16..255)
                BSR     DrawBackdrop

                ; Load 256-entry Sprite Engine Palette
                LEA     SprPalette,A0
                MOVE.W  #0,SPR_PAL_ADDR
                MOVE.W  #256-1,D7
.pal_loop:
                MOVE.L  (A0)+,D0                ; 00RRGGBB
                MOVE.W  D0,D1
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_H
                MOVE.W  D1,SPR_PAL_DATA_L
                DBF     D7,.pal_loop

                ; Align star pattern buffer (8x256B) & descriptor lists to 32-byte (256-bit) Chip-RAM boundary
                LEA     StarBufRaw,A0
                MOVE.L  A0,D0
                ADD.L   #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,A1
                LEA     Star00,A0
                MOVE.W  #511,D7                 ; 512 longs = 2048 bytes (8 * 256B)
.copy_stars:
                MOVE.L  (A0)+,(A1)+
                DBF     D7,.copy_stars

                LEA     StarPtrTable,A0
                MOVEQ   #7,D7
.fill_star_ptrs:
                MOVE.L  D0,(A0)+
                ADDI.L  #256,D0
                DBF     D7,.fill_star_ptrs

                LEA     DescListARaw,A0
                MOVE.L  A0,D0
                ADD.L   #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,DescPtrA

                LEA     DescListBRaw,A0
                MOVE.L  A0,D0
                ADD.L   #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,DescPtrB

                ; Initialize 255 star states
                BSR     InitStars

                ; Enable Sprite Engine (bit 0 = 1) + Y-sorted Ringbuffer/Early-Out (bit 3 = 1)
                MOVE.W  #$0009,SPR_CTRL

                MOVEQ   #0,D5                   ; D5 = current mode (0..3)
                MOVEQ   #0,D6                   ; D6 = active buffer toggle (0=A, 1=B)
                MOVEQ   #0,D4                   ; D4 = frame counter

.mode_setup:
                BSR     DrawHUD
                CMP.W   #3,D5
                BEQ.S   .setup_spawn_mode
                MOVE.W  #NUM_STARS,ActiveCount
                MOVE.W  #MODE_FRAMES-1,D7
                BRA.S   .frame_loop

.setup_spawn_mode:
                BSR     InitSpawnMode
                MOVE.W  #SPAWN_FRAMES,SpawnTick
                MOVE.W  #MODE_FRAMES,HoldTick
                MOVE.W  #$7FFF,D7               ; driven by HoldTick in Mode 3

.frame_loop:
                ; Mode 3: spawn 1 star every 5 frames (0.1s) up to 4096, then hold 5s
                CMP.W   #3,D5
                BNE.S   .do_build
                MOVE.W  ActiveCount,D0
                CMP.W   #MAX_STARS,D0
                BGE.S   .mode3_hold
                SUBQ.W  #1,SpawnTick
                BGT.S   .do_build
                MOVE.W  #SPAWN_FRAMES,SpawnTick
                BSR     SpawnRightStar
                BSR     DrawStarCount
                BRA.S   .do_build
.mode3_hold:
                SUBQ.W  #1,HoldTick
                BLE.S   .next_mode

.do_build:
                ; Build descriptor list into inactive buffer
                BSR     BuildDescList

                ; Wait VBlank (beam >= 300)
                BSR     WaitVBlank

                ; Swap active descriptor list pointer
                TST.B   D6
                BNE.S   .use_b
                MOVE.L  DescPtrA,A0
                BRA.S   .set_ptr
.use_b:
                MOVE.L  DescPtrB,A0
.set_ptr:
                MOVE.L  A0,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO

                EORI.B  #1,D6                   ; Toggle double-buffer
                ADDQ.W  #1,D4                   ; Global frame tick

                ; Check LMB = Exit
                BTST    #6,$BFE001
                BEQ.S   .done_demo

                ; Check RMB = Skip to next mode
                BTST    #2,POTGOR
                BEQ.S   .skip_mode

                CMP.W   #3,D5
                BEQ.S   .frame_loop
                DBF     D7,.frame_loop

.next_mode:
                ADDQ.W  #1,D5
                CMP.W   #4,D5
                BLT     .mode_setup
                MOVEQ   #0,D5
                BRA     .mode_setup

.skip_mode:
                BSR     WaitRmbRelease
                BRA.S   .next_mode

.done_demo:
                MOVE.W  #0,SPR_CTRL

.cleanup:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .no_scr
                MOVE.L  IntBase,A6
                MOVE.L  D0,A0
                JSR     _LVOCloseScreen(A6)
.no_scr:
                MOVE.L  4.W,A6
                MOVE.L  GfxBase,D0
                BEQ.S   .no_gfx
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.no_gfx:
                MOVE.L  IntBase,D0
                BEQ.S   .no_int
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.no_int:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; DrawBackdrop: Colored vertical & horizontal Amiga Playfield bars
; ------------------------------------------------------------------------------
DrawBackdrop:
                MOVEM.L D2-D5,-(SP)
                MOVE.L  GfxBase,A6

                ; Top HUD background bar (dark, color 0) already cleared
                ; Draw 8 vertical colored bars across 640px (each 80px wide, Y=16..255)
                MOVEQ   #0,D4
.bar_loop:
                MOVE.W  D4,D0
                ANDI.W  #1,D0
                BEQ.S   .col2
                MOVEQ   #3,D0                   ; Warm orange bar
                BRA.S   .set_col
.col2:
                MOVEQ   #2,D0                   ; Cyan/blue bar
.set_col:
                LEA     sc_RastPort(A2),A1
                JSR     _LVOSetAPen(A6)

                MOVE.W  D4,D0
                MULU.W  #80,D0
                ADDI.W  #8,D0                   ; X1 = bar*80 + 8
                MOVE.W  D0,D2
                ADDI.W  #52,D2                  ; X2 = X1 + 52
                MOVEQ   #18,D1                  ; Y1
                MOVE.W  #252,D3                 ; Y2
                LEA     sc_RastPort(A2),A1
                JSR     _LVORectFill(A6)

                ADDQ.W  #1,D4
                CMP.W   #8,D4
                BLT.S   .bar_loop

                ; Horizontal dark-blue stripe across middle for contrast
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVE.W  #112,D1
                MOVE.W  #639,D2
                MOVE.W  #148,D3
                JSR     _LVORectFill(A6)

                MOVEM.L (SP)+,D2-D5
                RTS

; ------------------------------------------------------------------------------
; DrawHUD: Print 1-line status bar at Y=10 for current mode D5
; ------------------------------------------------------------------------------
DrawHUD:
                MOVEM.L D2-D5/A0-A1,-(SP)
                MOVE.L  GfxBase,A6

                ; Clear top strip Y=0..14
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.W  #639,D2
                MOVEQ   #14,D3
                JSR     _LVORectFill(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #1,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetBPen(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #8,D0
                MOVEQ   #10,D1
                JSR     _LVOMove(A6)

                LEA     HudMode0,A0
                MOVE.W  #HudMode0End-HudMode0,D0
                CMP.W   #1,D5
                BNE.S   .chk_m2
                LEA     HudMode1,A0
                MOVE.W  #HudMode1End-HudMode1,D0
                BRA.S   .print_hud
.chk_m2:
                CMP.W   #2,D5
                BNE.S   .chk_m3
                LEA     HudMode2,A0
                MOVE.W  #HudMode2End-HudMode2,D0
                BRA.S   .print_hud
.chk_m3:
                LEA     HudMode3,A0
                MOVE.W  #HudMode3End-HudMode3,D0
.print_hud:
                LEA     sc_RastPort(A2),A1
                JSR     _LVOText(A6)

                CMP.W   #3,D5
                BNE.S   .hud_done
                BSR     DrawStarCount
.hud_done:
                MOVEM.L (SP)+,D2-D5/A0-A1
                RTS

; ------------------------------------------------------------------------------
; DrawStarCount: Update 4-digit star count in Mode 3 HUD at X=328, Y=10
; ------------------------------------------------------------------------------
DrawStarCount:
                MOVEM.L D0-D3/A0-A1,-(SP)
                MOVE.W  ActiveCount,D0
                LEA     CountBuf,A0
                MOVEQ   #3,D2
                ADDQ.L  #4,A0
.dec_loop:
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #10,D0
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,-(A0)
                CLR.W   D0
                SWAP    D0
                DBF     D2,.dec_loop

                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #1,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetBPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVE.W  #384,D0
                MOVEQ   #10,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     CountBuf,A0
                MOVEQ   #4,D0
                JSR     _LVOText(A6)
                MOVEM.L (SP)+,D0-D3/A0-A1
                RTS

; ------------------------------------------------------------------------------
; NextRng: Advance 32-bit PRNG state in PrngSeed -> D0.L
; ------------------------------------------------------------------------------
NextRng:
                MOVE.L  PrngSeed,D0
                MOVE.L  D0,D1
                LSL.L   #5,D1
                EOR.L   D1,D0
                MOVE.L  D0,D1
                LSR.L   #7,D1
                EOR.L   D1,D0
                ADDI.L  #$9E3779B9,D0
                MOVE.L  D0,PrngSeed
                RTS

; ------------------------------------------------------------------------------
; InitSpawnMode: Start Mode 3 with 1 spawned star at right edge
; ------------------------------------------------------------------------------
InitSpawnMode:
                CLR.W   ActiveCount
                BSR     SpawnRightStar
                BSR     DrawStarCount
                RTS

; ------------------------------------------------------------------------------
; SpawnRightStar: Append 1 star at right edge with random Y, dX (<0), dY
; ------------------------------------------------------------------------------
SpawnRightStar:
                MOVEM.L D0-D3/A0,-(SP)
                MOVE.W  ActiveCount,D2
                CMP.W   #MAX_STARS,D2
                BGE.S   .sp_done

                MOVEQ   #0,D3
                MOVE.W  D2,D3
                LSL.L   #3,D3                   ; offset = ActiveCount * 8
                LEA     StarState,A0
                ADDA.L  D3,A0

                ; X = 1420 (right edge)
                MOVE.W  #1420,(A0)+

                ; Y = 64 + (rng % 210)
                BSR     NextRng
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #210,D0
                SWAP    D0
                ADDI.W  #64,D0
                MOVE.W  D0,(A0)+

                ; VX = -(2 + (rng & 7)) -> -2..-9
                BSR     NextRng
                ANDI.W  #7,D0
                ADDQ.W  #2,D0
                NEG.W   D0
                MOVE.W  D0,(A0)+

                ; VY = (rng % 9) - 4 (if 0 -> 1)
                BSR     NextRng
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #9,D0
                SWAP    D0
                SUBQ.W  #4,D0
                BNE.S   .vy_nz
                MOVEQ   #1,D0
.vy_nz:
                MOVE.W  D0,(A0)+

                ADDQ.W  #1,ActiveCount
.sp_done:
                MOVEM.L (SP)+,D0-D3/A0
                RTS

; ------------------------------------------------------------------------------
; InitStars: Deterministic spread of 255 stars (X, Y, VX, VY)
;   X in 180..1420 (28MHz sprite coords), Y in 64..280 (PAL vpos)
; ------------------------------------------------------------------------------
InitStars:
                MOVEM.L D0-D4/A0,-(SP)
                LEA     StarState,A0
                MOVE.L  #$12345678,D1           ; PRNG seed
                MOVE.W  #NUM_STARS-1,D4
.init_loop:
                ; LCG step: D1 = D1 * 1664525 + 1013904223 (fast xor-shift)
                MOVE.L  D1,D0
                LSL.L   #5,D0
                EOR.L   D0,D1
                MOVE.L  D1,D0
                LSR.L   #7,D0
                EOR.L   D0,D1
                ADDQ.L  #1,D1

                ; X = 180 + (D1 & 1023) + ((D1>>10) & 255) -> 180..1458
                MOVE.L  D1,D0
                ANDI.W  #$03FF,D0
                MOVE.L  D1,D2
                SWAP    D2
                ANDI.W  #$00FF,D2
                ADD.W   D2,D0
                ADDI.W  #180,D0
                MOVE.W  D0,(A0)+

                ; Y = 64 + ((D1>>16) % 216)
                MOVE.L  D1,D0
                SWAP    D0
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #216,D0
                SWAP    D0
                ADDI.W  #64,D0
                MOVE.W  D0,(A0)+

                ; VX = 1 + (idx & 3) * 2 (parallax speeds 2,4,6,8)
                MOVE.W  D4,D0
                ANDI.W  #3,D0
                ADDQ.W  #1,D0
                ADD.W   D0,D0
                MOVE.W  D0,(A0)+

                ; VY = ((idx & 7) - 3)
                MOVE.W  D4,D0
                ANDI.W  #7,D0
                SUBQ.W  #3,D0
                MOVE.W  D0,(A0)+

                DBF     D4,.init_loop
                MOVEM.L (SP)+,D0-D4/A0
                RTS

; ------------------------------------------------------------------------------
; BuildDescList: Update 255 star positions and write inactive descriptor buffer
;   Inputs: D4=frame, D5=mode (0..2), D6=active buffer (0->write B, 1->write A)
; ------------------------------------------------------------------------------
BuildDescList:
                MOVEM.L D0-D7/A0-A5,-(SP)

                ; Clear 256-entry BucketHead to -1 ($FFFF)
                LEA     BucketHead,A4
                MOVE.L  #-1,D0
                MOVEQ   #128-1,D7
.clr_bkt:
                MOVE.L  D0,(A4)+
                DBF     D7,.clr_bkt

                LEA     StarState,A0
                LEA     SineTable,A3
                LEA     BucketHead,A4
                MOVEQ   #0,D7                   ; D7 = star index 0..ActiveCount-1

.star_loop:
                MOVE.W  (A0),D0                 ; X
                MOVE.W  2(A0),D1                ; Y
                MOVE.W  4(A0),D2                ; VX
                MOVE.W  6(A0),D3                ; VY

                ; Update X += VX (Mode 3 bounces off L/R edges 180..1420; Modes 0..2 wrap)
                ADD.W   D2,D0
                CMP.W   #3,D5
                BEQ.S   .x_bounce
                CMP.W   #1440,D0
                BLT.S   .x_ok
                SUBI.W  #1260,D0
                BRA.S   .x_ok
.x_bounce:
                CMP.W   #180,D0
                BGE.S   .x_chk_r
                MOVE.W  #180,D0
                NEG.W   D2
                MOVE.W  D2,4(A0)
                BRA.S   .x_ok
.x_chk_r:
                CMP.W   #1420,D0
                BLE.S   .x_ok
                MOVE.W  #1420,D0
                NEG.W   D2
                MOVE.W  D2,4(A0)
.x_ok:
                MOVE.W  D0,(A0)

                ; Update Y += VY (bounce 64..280)
                ADD.W   D3,D1
                CMP.W   #64,D1
                BGE.S   .y_hi
                MOVE.W  #64,D1
                NEG.W   D3
                BRA.S   .y_save
.y_hi:
                CMP.W   #280,D1
                BLE.S   .y_save
                MOVE.W  #280,D1
                NEG.W   D3
.y_save:
                MOVE.W  D1,2(A0)
                MOVE.W  D3,6(A0)

                ; Mode-specific Y & Ctrl overrides
                MOVEQ   #0,D3                   ; default ctrl = $0000 (1x)
                TST.W   D5
                BEQ.S   .mode0_sine
                CMP.W   #1,D5
                BEQ.S   .mode1_band
                CMP.W   #3,D5
                BEQ.S   .mode3_spawn

                ; Mode 2: Scale (2x / 4x / H_FLIP) + ADD-Glow mix
                MOVE.W  D7,D2
                ANDI.W  #3,D2
                BEQ.S   .m2_2x
                CMP.W   #1,D2
                BEQ.S   .m2_4x
                CMP.W   #2,D2
                BEQ.S   .m2_add
                MOVE.W  #$0041,D3               ; 2x + H_FLIP
                BRA.S   .emit_desc
.m2_2x:
                MOVE.W  #$0001,D3               ; 2x X-scale (square 16x16 hires)
                BRA.S   .emit_desc
.m2_4x:
                MOVE.W  #$0002,D3               ; 4x X-scale
                BRA.S   .emit_desc
.m2_add:
                MOVE.W  #$0201,D3               ; 2x + ADD-Glow blend
                BRA.S   .emit_desc

.mode0_sine:
                ; Square 16x16 hires stars (2x H-scale) + sine wave offset
                MOVE.W  #$0001,D3
                MOVE.W  D4,D2
                ADD.W   D2,D2
                ADD.W   D7,D2
                ADD.W   D7,D2
                ADD.W   D7,D2
                ANDI.W  #63,D2
                ADD.W   D2,D2
                ADD.W   0(A3,D2.W),D1
                CMP.W   #60,D1
                BGE.S   .m0_yhi
                MOVE.W  #60,D1
.m0_yhi:
                CMP.W   #284,D1
                BLE.S   .emit_desc
                MOVE.W  #284,D1
                BRA.S   .emit_desc

.mode1_band:
                ; Scanline-band stresstest: 116 stars in Y=114..129, 139 stars in Y=176..207
                CMP.W   #116,D7
                BGE.S   .m1_band2
                MOVE.W  D7,D1
                ANDI.W  #15,D1
                ADDI.W  #114,D1
                BRA.S   .emit_desc
.m1_band2:
                MOVE.W  D7,D1
                ANDI.W  #31,D1
                ADDI.W  #176,D1
                BRA.S   .emit_desc

.mode3_spawn:
                MOVE.W  #$0001,D3               ; 2x H-scale (square 16x16 hires)

.emit_desc:
                ; Pass 1: store EffY, EffCtrl and link star D7 into BucketHead[D1 - 48]
                MOVE.W  D7,D2
                ADD.W   D2,D2                   ; D2 = D7 * 2 (word offset, max 4094)
                LEA     StarEffY,A5
                MOVE.W  D1,0(A5,D2.W)
                LEA     StarEffCtrl,A5
                MOVE.W  D3,0(A5,D2.W)

                SUBI.W  #48,D1
                BGE.S   .bkt_pos
                MOVEQ   #0,D1
.bkt_pos:
                CMP.W   #255,D1
                BLE.S   .bkt_ok
                MOVE.W  #255,D1
.bkt_ok:
                ADD.W   D1,D1                   ; bucket word offset (0..510)
                MOVE.W  0(A4,D1.W),D0           ; old head
                LEA     StarNext,A5
                MOVE.W  D0,0(A5,D2.W)           ; StarNext[i] = old head
                MOVE.W  D7,0(A4,D1.W)           ; BucketHead[b] = i

                ADDQ.L  #8,A0                   ; next StarState entry
                ADDQ.W  #1,D7
                CMP.W   ActiveCount,D7
                BLT     .star_loop

                ; Pass 2: emit Y-sorted descriptors into inactive buffer
                TST.B   D6
                BNE.S   .wr_a
                MOVE.L  DescPtrB,A1
                BRA.S   .got_dst
.wr_a:
                MOVE.L  DescPtrA,A1
.got_dst:
                LEA     StarPtrTable,A2
                LEA     StarState,A0
                MOVEQ   #0,D7                   ; bucket index 0..255

.bkt_loop:
                MOVE.W  D7,D0
                ADD.W   D0,D0
                MOVE.W  0(A4,D0.W),D1           ; D1.W = star index (or -1)
                BMI.S   .next_bkt

.emit_chain:
                MOVEQ   #0,D2
                MOVE.W  D1,D2
                ADD.W   D2,D2                   ; word offset = i * 2
                MOVE.L  D2,D3
                LSL.L   #2,D3                   ; StarState offset = i * 8

                LEA     StarEffY,A5
                MOVE.W  0(A5,D2.W),(A1)+        ; y_pos
                MOVE.W  0(A0,D3.L),(A1)+        ; x_pos
                MOVE.W  D1,D0
                ANDI.W  #7,D0
                LSL.W   #2,D0
                MOVE.L  0(A2,D0.W),(A1)+        ; data_ptr
                MOVE.W  #16,(A1)+               ; height = 16
                MOVE.B  #2,(A1)+                ; width = 2 (16px CLUT8)
                MOVE.B  #7,(A1)+                ; fmt = 7 (CLUT8)
                MOVE.B  #$C0,(A1)+              ; prio = 3
                MOVE.B  #$00,(A1)+              ; alpha = 0
                LEA     StarEffCtrl,A5
                MOVE.W  0(A5,D2.W),(A1)+        ; ctrl

                LEA     StarNext,A5
                MOVE.W  0(A5,D2.W),D1
                BPL.S   .emit_chain

.next_bkt:
                ADDQ.W  #1,D7
                CMP.W   #256,D7
                BLT.S   .bkt_loop

                ; Write end-of-list sentinel (16 bytes of 0)
                CLR.L   (A1)+
                CLR.L   (A1)+
                CLR.L   (A1)+
                CLR.L   (A1)+

                MOVEM.L (SP)+,D0-D7/A0-A5
                RTS

; ------------------------------------------------------------------------------
; WaitVBlank: Wait for raster line >= 300, then < 300 on next frame
; ------------------------------------------------------------------------------
WaitVBlank:
                MOVE.L  D0,-(SP)
.wait_top:
                MOVE.L  VPOSR,D0
                LSR.L   #8,D0
                ANDI.W  #$01FF,D0
                CMP.W   #300,D0
                BLT.S   .wait_top
.wait_bot:
                MOVE.L  VPOSR,D0
                LSR.L   #8,D0
                ANDI.W  #$01FF,D0
                CMP.W   #300,D0
                BGE.S   .wait_bot
                MOVE.L  (SP)+,D0
                RTS

WaitRmbRelease:
                BTST    #2,POTGOR
                BEQ.S   WaitRmbRelease
                RTS

; ==============================================================================
                SECTION Data,DATA

IntName:        DC.B    "intuition.library",0
GfxName:        DC.B    "graphics.library",0
                EVEN

IntBase:        DC.L    0
GfxBase:        DC.L    0
ScreenPtr:      DC.L    0

NewScreenDef:
                DC.W    0,0,640,256,2           ; Left, Top, Width, Height, Depth=2
                DC.B    0,1
                DC.W    $8000                   ; V_HIRES (non-laced 640x256)
                DC.W    $010F                   ; CUSTOMSCREEN | SCREENQUIET
                DC.L    0,0,0,0

HudMode0:       DC.B    "Star Cache [1/4]: 511x 16x16 Hires Stars (8 Patterns, Parallax) [RMB=Mode LMB=Exit]"
HudMode0End:
HudMode1:       DC.B    "Star Cache [2/4]: 511x 16x16 CLUT8 (Scanline Band: 116 Stars/Line) [RMB=Mode LMB=Exit]"
HudMode1End:
HudMode2:       DC.B    "Star Cache [3/4]: 511x 16x16 CLUT8 (2x / 4x / H_FLIP / ADD-Glow) [RMB=Mode LMB=Exit]"
HudMode2End:
HudMode3:       DC.B    "Star Cache [4/4]: Spawn Test (+1/0.1s)  Stars: 0001 / 2048   [RMB=Mode LMB=Exit]"
HudMode3End:
CountBuf:       DC.B    "0001"
                EVEN

ActiveCount:    DC.W    NUM_STARS
DescPtrA:       DC.L    0
DescPtrB:       DC.L    0
SpawnTick:      DC.W    SPAWN_FRAMES
HoldTick:       DC.W    MODE_FRAMES
PrngSeed:       DC.L    $89ABCDEF

; 64-entry sine table (-16..+16)
SineTable:
                DC.W    0,2,3,5,6,8,9,10,11,12,13,14,15,15,16,16
                DC.W    16,16,16,15,15,14,13,12,11,10,9,8,6,5,3,2
                DC.W    0,-2,-3,-5,-6,-8,-9,-10,-11,-12,-13,-14,-15,-15,-16,-16
                DC.W    -16,-16,-16,-15,-15,-14,-13,-12,-11,-10,-9,-8,-6,-5,-3,-2

                CNOP    0,32
SprPalette:
                INCBIN  "bins/palette.bin"

                CNOP    0,32
Star00:         INCBIN  "bins/star_00.bin"
                CNOP    0,32
Star01:         INCBIN  "bins/star_01.bin"
                CNOP    0,32
Star02:         INCBIN  "bins/star_02.bin"
                CNOP    0,32
Star03:         INCBIN  "bins/star_03.bin"
                CNOP    0,32
Star04:         INCBIN  "bins/star_04.bin"
                CNOP    0,32
Star05:         INCBIN  "bins/star_05.bin"
                CNOP    0,32
Star06:         INCBIN  "bins/star_06.bin"
                CNOP    0,32
Star07:         INCBIN  "bins/star_07.bin"

StarPtrTable:
                DC.L    Star00,Star01,Star02,Star03,Star04,Star05,Star06,Star07

                SECTION Bss,BSS

                CNOP    0,32
StarState:      DS.B    MAX_STARS*8

                CNOP    0,4
BucketHead:     DS.W    256
StarNext:       DS.W    MAX_STARS
StarEffY:       DS.W    MAX_STARS
StarEffCtrl:    DS.W    MAX_STARS

                SECTION ChipBss,BSS_C

StarBufRaw:     DS.B    8*256+32
DescListARaw:   DS.B    (MAX_STARS+1)*16+32
DescListBRaw:   DS.B    (MAX_STARS+1)*16+32
