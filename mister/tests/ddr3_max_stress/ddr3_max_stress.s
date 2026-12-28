; ==============================================================================
; ddr3_max_stress.s - Tang Console 138K DDR3 Sprite Engine Max Stress Test
;
; Pushes the real 1 GB 32-bit DDR3 sprite backend to its absolute scanline limit:
;   - Uploads 64 UNIQUE 4096-byte CLUT8 sprites to DDR3 ($00010000..$0004FFFF)
;     Each sprite is >1024 B (bypasses the 1 KB pattern cache -> 100% real DDR3!).
;   - Stacks N overlapping sprites (N = 1..64) on the EXACT SAME scanlines!
;   - 3 Bandwidth Modes (cycle with [TAB] / [W] / [M] / RMB):
;       * 64px  (64x64,  64 B/row, Y=64..127)  -- balanced overlap + bandwidth
;       * 128px (128x32, 128 B/row, Y=80..111) -- max raw DDR3 bandwidth MB/s!
;       * 32px  (32x64,  32 B/row, Y=64..127)  -- max sprites/line (descriptor/pipeline)!
;   - Auto-Ramp [A] starts at N=8, increases N+1 every ~1.2s, records MAX N with
;     MO=000 (zero overruns vs 5,478 cycles/line @ 85.59 MHz).
;   - Controls:
;       UP/DOWN   = N +1 / -1   (Manual)
;       RIGHT/LEFT= N +4 / -4   (Manual)
;       A / SPACE = Toggle AUTO / MANUAL ramp
;       W / M / TAB / RMB = Cycle 64px / 128px / 32px mode
;       R         = Reset N=8, peaks, MAX
;       ESC / LMB = Clean exit
; ==============================================================================

                SECTION Code,CODE

SPR_LIST_PTR_HI EQU $DFF820
SPR_LIST_PTR_LO EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_ADDR    EQU $DFF826
SPR_PAL_DATA_H  EQU $DFF828
SPR_PAL_DATA_L  EQU $DFF82A
SPR_STATUS      EQU $DFF82C
SPR_PERF_SPR    EQU $DFF82E
SPR_PERF_CYC    EQU $DFF830
SPR_UL_ADDR     EQU $DFF83C
SPR_UL_DATA     EQU $DFF83E

CIAAPRA         EQU $BFE001
CIAA_SDR        EQU $BFEC01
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
_LVOWaitTOF      EQU -270
_LVOSetRGB4      EQU -288
_LVORectFill     EQU -306
_LVOSetAPen      EQU -342

sc_ViewPort      EQU 44
sc_RastPort      EQU 84

; DDR3 Memory Layout (non-zero addresses, 4 KB aligned!)
DESC_ADDR_A      EQU $00001000   ; 65 * 16 = 1040 bytes
DESC_ADDR_B      EQU $00002000   ; double-buffered in DDR3
SPR_BASE_ADDR    EQU $00010000   ; 64 unique sprites * 4096 bytes = 256 KB
SPR_STRIDE       EQU $00001000
MAX_N            EQU 128
RAMP_FRAMES      EQU 15          ; 0.3s (15 full frames) per +1 step @ 50 Hz PAL

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                MOVE.L  4.W,A6
                LEA     IntName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,IntBase
                BEQ     .cleanup

                MOVE.L  4.W,A6
                LEA     GfxName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,GfxBase
                BEQ     .cleanup

                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup

                MOVE.L  D0,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVEQ   #0,D2
                MOVEQ   #2,D3                   ; dark navy background
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #1,D0
                MOVEQ   #15,D1
                MOVEQ   #15,D2
                MOVEQ   #15,D3                  ; white text
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #2,D0
                MOVEQ   #15,D1
                MOVEQ   #3,D2
                MOVEQ   #3,D3                   ; red warning
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #3,D0
                MOVEQ   #3,D1
                MOVEQ   #14,D2
                MOVEQ   #4,D3                   ; green pass
                JSR     _LVOSetRGB4(A6)

                ; Check DDR3 Option-B capability
                MOVE.W  SPR_UL_DATA,D0
                BTST    #0,D0
                BEQ     .no_ddr3

                ; Disable engine during startup upload
                MOVE.W  #0,SPR_CTRL

                ; Program 256-color palette (1..64 vivid gradient, 65 = white border)
                MOVE.W  #0,SPR_PAL_ADDR
                MOVE.W  #$0000,SPR_PAL_DATA_H
                MOVE.W  #$0000,SPR_PAL_DATA_L
                LEA     PalTable,A0
                MOVEQ   #63,D7
.pal_lp:
                MOVE.W  (A0)+,SPR_PAL_DATA_H
                MOVE.W  (A0)+,SPR_PAL_DATA_L
                DBF     D7,.pal_lp
                MOVE.W  #$00FF,SPR_PAL_DATA_H   ; idx 65: white border
                MOVE.W  #$FFFF,SPR_PAL_DATA_L

                ; Upload 128 unique 4096-byte CLUT8 sprites directly into DDR3!
                ; Each sprite has a solid color ((i&63)+1) with a crisp white (65) 1px border
                ; on top/bottom/left/right rows (in 64x64 layout).
                BSR     UploadAllSprites

                ; Initial state
                MOVE.W  #16,CurN
                MOVE.W  #2,CurMode              ; start in 032p -> cycle 032p/064p/128p with TAB
                MOVE.W  #1,AutoRamp
                CLR.W   BufToggle
                CLR.W   PeakCyc
                CLR.W   PeakOvr
                CLR.W   PassMax
                CLR.W   HitOverrun
                CLR.W   RampCnt
                CLR.W   FrameDiv
                CLR.W   KeyLock
                CLR.W   RmbLock
                CLR.W   ULTimeouts

                ; Upload initial descriptor list & enable sprite engine
                BSR     UploadDescList
                BSR     WaitField
                BSR     SwapDescPtr
                BSR     DrawHUD

; ------------------------------------------------------------------------------
; Main 50 Hz PAL Loop
; ------------------------------------------------------------------------------
.main_loop:
                BSR     WaitField

                ; Update HUD & sample perf counters every 4 frames (~12.5 Hz)
                ADDQ.W  #1,FrameDiv
                CMPI.W  #4,FrameDiv
                BLT.S   .chk_ramp
                CLR.W   FrameDiv
                BSR     SamplePerfAndDrawHUD

.chk_ramp:
                TST.W   AutoRamp
                BEQ.S   .chk_input
                ADDQ.W  #1,RampCnt
                CMPI.W  #RAMP_FRAMES,RampCnt
                BLT.S   .chk_input
                CLR.W   RampCnt
                ; Check if current N passed with MO == 0
                TST.W   HitOverrun
                BNE.S   .ramp_stop              ; stop immediately on first red overrun (MO > 0)!
                MOVE.W  CurN,D0
                CMP.W   PassMax,D0
                BLE.S   .ramp_next
                MOVE.W  D0,PassMax
.ramp_next:
                MOVE.W  CurN,D0
                CMPI.W  #MAX_N,D0
                BGE.S   .ramp_stop
                ADDQ.W  #1,D0                   ; +1 step for exact MAX: count!
                MOVE.W  D0,CurN
                BSR     ResetFrameStats
                BSR     UploadDescList
                BSR     WaitField
                BSR     SwapDescPtr
                BRA.S   .chk_input
.ramp_stop:
                CLR.W   AutoRamp

.chk_input:
                ; LMB = exit
                BTST    #6,CIAAPRA
                BEQ     .done_demo

                ; RMB = cycle width mode
                BTST    #2,POTGOR
                BNE.S   .rmb_rel
                TST.W   RmbLock
                BNE.S   .chk_key
                MOVE.W  #1,RmbLock
                BSR     CycleMode
                BRA.S   .chk_key
.rmb_rel:
                CLR.W   RmbLock

.chk_key:
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                BTST    #7,D0                   ; key up?
                BNE.S   .key_rel
                TST.W   KeyLock
                BNE     .main_loop
                MOVE.W  #1,KeyLock

                CMPI.B  #$45,D0                 ; ESC = exit
                BEQ     .done_demo
                CMPI.B  #$4C,D0                 ; UP = N+1
                BEQ.S   .k_up
                CMPI.B  #$4D,D0                 ; DOWN = N-1
                BEQ.S   .k_down
                CMPI.B  #$4E,D0                 ; RIGHT = N+4
                BEQ.S   .k_right
                CMPI.B  #$4F,D0                 ; LEFT = N-4
                BEQ.S   .k_left
                CMPI.B  #$20,D0                 ; A = toggle Auto
                BEQ.W   .k_auto
                CMPI.B  #$40,D0                 ; SPACE = toggle Auto
                BEQ.W   .k_auto
                CMPI.B  #$11,D0                 ; W = mode
                BEQ.W   .k_mode
                CMPI.B  #$37,D0                 ; M = mode
                BEQ.W   .k_mode
                CMPI.B  #$42,D0                 ; TAB = mode
                BEQ.W   .k_mode
                CMPI.B  #$13,D0                 ; R = reset
                BEQ.W   .k_reset
                BRA     .main_loop

.key_rel:
                CLR.W   KeyLock
                BRA     .main_loop

.k_up:
                CLR.W   AutoRamp
                ADDQ.W  #1,CurN
                BSR     ClampAndApply
                BRA     .main_loop
.k_down:
                CLR.W   AutoRamp
                SUBQ.W  #1,CurN
                BSR     ClampAndApply
                BRA     .main_loop
.k_right:
                CLR.W   AutoRamp
                ADDQ.W  #4,CurN
                BSR     ClampAndApply
                BRA     .main_loop
.k_left:
                CLR.W   AutoRamp
                SUBQ.W  #4,CurN
                BSR     ClampAndApply
                BRA     .main_loop
.k_auto:
                EORI.W  #1,AutoRamp
                CLR.W   RampCnt
                BRA     .main_loop
.k_mode:
                BSR     CycleMode
                BRA     .main_loop
.k_reset:
                MOVE.W  #16,CurN
                MOVE.W  #1,AutoRamp
                CLR.W   PassMax
                CLR.W   RampCnt
                BSR     ResetFrameStats
                BSR     UploadDescList
                BSR     WaitField
                BSR     SwapDescPtr
                BRA     .main_loop

.no_ddr3:
                ; Show error banner and wait for LMB/ESC
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #20,D0
                MOVEQ   #40,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtNoDDR3,A0
                MOVEQ   #(TxtNoDDR3End-TxtNoDDR3),D0
                JSR     _LVOText(A6)
.wait_err:
                BSR     WaitField
                BTST    #6,CIAAPRA
                BNE.S   .wait_err

.done_demo:
                MOVE.W  #0,SPR_CTRL

.cleanup:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .c_gfx
                MOVE.L  IntBase,A6
                MOVE.L  D0,A0
                JSR     _LVOCloseScreen(A6)
.c_gfx:
                MOVE.L  GfxBase,D0
                BEQ.S   .c_int
                MOVE.L  4.W,A6
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.c_int:
                MOVE.L  IntBase,D0
                BEQ.S   .c_end
                MOVE.L  4.W,A6
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.c_end:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; Helpers
; ------------------------------------------------------------------------------
CycleMode:
                ADDQ.W  #1,CurMode
                CMPI.W  #3,CurMode
                BLT.S   .cm_ok
                CLR.W   CurMode
.cm_ok:
                MOVE.W  #16,CurN                ; restart cleanly at N=16 on mode switch!
                MOVE.W  #1,AutoRamp
                CLR.W   PassMax
                CLR.W   RampCnt
                BSR     ResetFrameStats
                BSR     UploadDescList
                BSR     WaitField
                BSR     SwapDescPtr
                RTS

ClampAndApply:
                MOVE.W  CurN,D0
                CMPI.W  #1,D0
                BGE.S   .ca_hi
                MOVEQ   #1,D0
.ca_hi:
                CMPI.W  #MAX_N,D0
                BLE.S   .ca_ok
                MOVE.W  #MAX_N,D0
.ca_ok:
                MOVE.W  D0,CurN
                BSR     ResetFrameStats
                BSR     UploadDescList
                BSR     WaitField
                BSR     SwapDescPtr
                RTS

ResetFrameStats:
                CLR.W   PeakCyc
                CLR.W   PeakOvr
                CLR.W   HitOverrun
                RTS

SwapDescPtr:
                TST.W   BufToggle
                BNE.S   .sw_b
                MOVE.L  #DESC_ADDR_A,D0
                BRA.S   .sw_go
.sw_b:
                MOVE.L  #DESC_ADDR_B,D0
.sw_go:
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL         ; enable=1, y_sorted=1
                EORI.W  #1,BufToggle
                RTS

; ------------------------------------------------------------------------------
; UploadAllSprites: writes 64 unique 4096B CLUT8 sprites (64x64) to DDR3
; Each sprite uses color (i+1) with white (65) 1px border.
; ------------------------------------------------------------------------------
UploadAllSprites:
                MOVEM.L D0-D7,-(SP)
                MOVE.L  #SPR_BASE_ADDR,D0
                BSR     UL_SetAddr
                MOVEQ   #0,D7                   ; sprite index 0..127
.us_spr:
                MOVE.W  D7,D5
                ANDI.W  #$003F,D5               ; wrap colors 1..64 (keep 65=white border!)
                ADDQ.W  #1,D5                   ; color 1..64
                MOVE.W  D5,D3
                LSL.W   #8,D3
                OR.W    D5,D3                   ; (C, C)
                MOVE.W  #$4100,D4
                OR.W    D5,D4                   ; (W=65, C)
                MOVE.W  D5,D2
                LSL.W   #8,D2
                ORI.W   #$0041,D2               ; (C, W=65)

                MOVEQ   #0,D6                   ; row 0..63
.us_row:
                TST.W   D6
                BEQ.S   .us_bdr
                CMPI.W  #63,D6
                BEQ.S   .us_bdr
                ; Interior row: 8 qwords = 64 bytes
                MOVE.W  D4,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                BSR     UL_WaitDone
                MOVEQ   #5,D0
.us_mid:
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                BSR     UL_WaitDone
                DBF     D0,.us_mid
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D2,SPR_UL_DATA
                BSR     UL_WaitDone
                BRA.S   .us_nr
.us_bdr:
                MOVEQ   #7,D0
.us_bb:
                MOVE.W  #$4141,SPR_UL_DATA
                MOVE.W  #$4141,SPR_UL_DATA
                MOVE.W  #$4141,SPR_UL_DATA
                MOVE.W  #$4141,SPR_UL_DATA
                BSR     UL_WaitDone
                DBF     D0,.us_bb
.us_nr:
                ADDQ.W  #1,D6
                CMPI.W  #64,D6
                BLT.W   .us_row

                ADDQ.W  #1,D7
                CMPI.W  #MAX_N,D7
                BLT.W   .us_spr
                MOVEM.L (SP)+,D0-D7
                RTS

; ------------------------------------------------------------------------------
; UploadDescList: uploads CurN overlapping sprites + zero sentinel to inactive buf
; ------------------------------------------------------------------------------
UploadDescList:
                MOVEM.L D0-D7,-(SP)
                TST.W   BufToggle
                BNE.S   .ud_b
                MOVE.L  #DESC_ADDR_A,D0
                BRA.S   .ud_set
.ud_b:
                MOVE.L  #DESC_ADDR_B,D0
.ud_set:
                BSR     UL_SetAddr

                ; Mode parameters (10 lines lower, shifted slightly right):
                ;   0 = 64px  (height=64, width_b=8,  y=74)
                ;   1 = 128px (height=32, width_b=16, y=90)
                ;   2 = 32px  (height=64, width_b=4,  y=74)
                MOVE.W  CurMode,D0
                CMPI.W  #1,D0
                BEQ.S   .m_128
                CMPI.W  #2,D0
                BEQ.S   .m_32
                ; Mode 0: 64px
                MOVE.W  #74,D5                  ; y (+10 lines down)
                MOVE.W  #64,D6                  ; height
                MOVE.W  #$0807,D7               ; width_b=8, fmt=7 (CLUT8)
                BRA.S   .ud_start
.m_128:
                MOVE.W  #90,D5                  ; y (+10 lines down)
                MOVE.W  #32,D6                  ; height
                MOVE.W  #$1007,D7               ; width_b=16, fmt=7 (CLUT8)
                BRA.S   .ud_start
.m_32:
                MOVE.W  #74,D5                  ; y (+10 lines down)
                MOVE.W  #64,D6                  ; height
                MOVE.W  #$0407,D7               ; width_b=4, fmt=7 (CLUT8)

.ud_start:
                MOVE.W  CurN,D3
                SUBQ.W  #1,D3
                MOVEQ   #0,D4                   ; sprite index 0..CurN-1
                MOVE.W  #72,D2                  ; starting x (shifted right)
.ud_lp:
                ; Qword 0: y(16), x(16), ptr(32)
                MOVE.W  D5,SPR_UL_DATA          ; y (identical for ALL sprites!)
                MOVE.W  D2,SPR_UL_DATA          ; x staggered by +8 px (mod 480)
                MOVE.L  D4,D0
                MOVEQ   #12,D1
                LSL.L   D1,D0                   ; i * 4096 ($1000)
                ADDI.L  #SPR_BASE_ADDR,D0
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA          ; ptr hi
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA          ; ptr lo
                BSR     UL_WaitDone

                ; Qword 1: height(16), width_b/fmt(16), prio/alpha(16), ctrl(16)
                MOVE.W  D6,SPR_UL_DATA          ; height
                MOVE.W  D7,SPR_UL_DATA          ; width_b / fmt=7
                MOVE.W  D4,D0
                LSL.W   #8,D0
                ORI.W   #$00FF,D0               ; prio=i, alpha=$FF (opaque)
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  #$0000,SPR_UL_DATA      ; ctrl = 1x scale, no flip
                BSR     UL_WaitDone

                ADDQ.W  #8,D2
                CMPI.W  #532,D2
                BLT.S   .x_ok
                MOVE.W  #72,D2
.x_ok:
                ADDQ.W  #1,D4
                DBF     D3,.ud_lp

                ; 16-byte zero sentinel
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                BSR     UL_WaitDone
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                CLR.W   SPR_UL_DATA
                BSR     UL_WaitDone

                MOVEM.L (SP)+,D0-D7
                RTS

; ------------------------------------------------------------------------------
; Option-B Upload Helpers
; ------------------------------------------------------------------------------
UL_SetAddr:
                TST.W   SPR_UL_ADDR
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR
                RTS

UL_WaitDone:
                MOVEM.L D1-D2,-(SP)
                MOVE.W  #4095,D1
.uw_lp:
                MOVE.W  SPR_STATUS,D2
                BTST    #3,D2                   ; ul_busy?
                BNE.S   .uw_nx
                BTST    #4,D2                   ; ul_done?
                BNE.S   .uw_ok
.uw_nx:
                DBF     D1,.uw_lp
                ADDQ.W  #1,ULTimeouts
.uw_ok:
                MOVEM.L (SP)+,D1-D2
                RTS

; ------------------------------------------------------------------------------
; HUD & Perf Counters
; ------------------------------------------------------------------------------
SamplePerfAndDrawHUD:
                MOVE.W  CurN,D0
                LEA     HudN,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_SPR,D0
                ANDI.W  #$03FF,D0
                LEA     HudM,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_CYC,D0
                CMP.W   PeakCyc,D0
                BLS.S   .no_pc
                MOVE.W  D0,PeakCyc
.no_pc:
                LEA     HudC,A0
                BSR     FmtDec5

                MOVE.W  PeakCyc,D0
                LEA     HudMC,A0
                BSR     FmtDec5

                MOVE.W  SPR_STATUS,D0
                LSR.W   #8,D0
                ANDI.W  #$00FF,D0
                TST.W   D0
                BEQ.S   .no_ov_flag
                MOVE.W  #1,HitOverrun
.no_ov_flag:
                CMP.W   PeakOvr,D0
                BLS.S   .no_po
                MOVE.W  D0,PeakOvr
.no_po:
                LEA     HudO,A0
                BSR     FmtDec3

                MOVE.W  PeakOvr,D0
                LEA     HudMO,A0
                BSR     FmtDec3

                TST.W   HitOverrun
                BNE.S   .no_pm_upd
                MOVE.W  CurN,D0
                CMP.W   PassMax,D0
                BLE.S   .no_pm_upd
                MOVE.W  D0,PassMax
.no_pm_upd:
                MOVE.W  PassMax,D0
                LEA     HudMax,A0
                BSR     FmtDec3

                LEA     HudMode,A0
                MOVE.W  CurMode,D0
                CMPI.W  #1,D0
                BEQ.S   .hm_128
                CMPI.W  #2,D0
                BEQ.S   .hm_32
                MOVE.B  #'0',(A0)+
                MOVE.B  #'6',(A0)+
                MOVE.B  #'4',(A0)+
                BRA.S   .hm_auto
.hm_128:
                MOVE.B  #'1',(A0)+
                MOVE.B  #'2',(A0)+
                MOVE.B  #'8',(A0)+
                BRA.S   .hm_auto
.hm_32:
                MOVE.B  #'0',(A0)+
                MOVE.B  #'3',(A0)+
                MOVE.B  #'2',(A0)+
.hm_auto:
                LEA     HudAuto,A0
                TST.W   AutoRamp
                BEQ.S   .ha_man
                MOVE.B  #'A',(A0)+
                MOVE.B  #'U',(A0)+
                MOVE.B  #'T',(A0)+
                MOVE.B  #'O',(A0)+
                BRA.S   DrawHUD
.ha_man:
                MOVE.B  #'M',(A0)+
                MOVE.B  #'A',(A0)+
                MOVE.B  #'N',(A0)+
                MOVE.B  #' ',(A0)+

DrawHUD:
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.L  #639,D2
                MOVEQ   #18,D3
                JSR     _LVORectFill(A6)

                ; Green if MO==0, Red if MO>0!
                MOVEQ   #3,D0
                TST.W   PeakOvr
                BEQ.S   .pen_ok
                MOVEQ   #2,D0
.pen_ok:
                LEA     sc_RastPort(A2),A1
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #4,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     HudBuf,A0
                MOVEQ   #(HudBufEnd-HudBuf),D0
                JSR     _LVOText(A6)
                RTS

FmtDec3:
                ANDI.L  #$FFFF,D0
                DIVU.W  #100,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$FFFF,D0
                DIVU.W  #10,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                RTS

FmtDec5:
                ANDI.L  #$FFFF,D0
                DIVU.W  #10000,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$FFFF,D0
                DIVU.W  #1000,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$FFFF,D0
                DIVU.W  #100,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$FFFF,D0
                DIVU.W  #10,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                RTS

WaitField:
                MOVE.L  A6,-(SP)
                MOVE.L  GfxBase,A6
                JSR     _LVOWaitTOF(A6)
                MOVE.L  (SP)+,A6
                RTS

; ==============================================================================
                SECTION Data,DATA
; ==============================================================================

IntName:        DC.B    "intuition.library",0
GfxName:        DC.B    "graphics.library",0
TxtNoDDR3:      DC.B    "ERROR: ext_wr_cap=0 (not a DDR3 bitstream!)"
TxtNoDDR3End:   EVEN

HudBuf:         DC.B    "DDR3 "
HudMode:        DC.B    "064p N:"
HudN:           DC.B    "008 M:"
HudM:           DC.B    "000 C:"
HudC:           DC.B    "00000 MC:"
HudMC:          DC.B    "00000 O:"
HudO:           DC.B    "000 MO:"
HudMO:          DC.B    "000 MAX:"
HudMax:         DC.B    "000 "
HudAuto:        DC.B    "AUTO"
HudBufEnd:      EVEN

NewScreenDef:
                DC.W    0,0,640,256,2
                DC.B    0,1
                DC.W    $8000
                DC.W    $000F
                DC.L    0,0,0,0

; 64 vivid RGB palette entries (0x00RR, 0xGGBB)
PalTable:
                DC.W $00F0,$2020, $00F0,$5020, $00F0,$8020, $00F0,$B020
                DC.W $00F0,$E020, $00C0,$F020, $0090,$F020, $0060,$F020
                DC.W $0030,$F020, $0020,$F050, $0020,$F080, $0020,$F0B0
                DC.W $0020,$F0E0, $0020,$C0F0, $0020,$90F0, $0020,$60F0
                DC.W $0020,$30F0, $0050,$20F0, $0080,$20F0, $00B0,$20F0
                DC.W $00E0,$20F0, $00F0,$20C0, $00F0,$2090, $00F0,$2060
                DC.W $00FF,$4040, $00FF,$8040, $00FF,$C040, $00FF,$FF40
                DC.W $00C0,$FF40, $0080,$FF40, $0040,$FF40, $0040,$FF80
                DC.W $0040,$FFC0, $0040,$FFFF, $0040,$C0FF, $0040,$80FF
                DC.W $0040,$40FF, $0080,$40FF, $00C0,$40FF, $00FF,$40FF
                DC.W $00FF,$40C0, $00FF,$4080, $00C0,$2020, $00C0,$6020
                DC.W $00C0,$A020, $00A0,$C020, $0060,$C020, $0020,$C020
                DC.W $0020,$C060, $0020,$C0A0, $0020,$A0C0, $0020,$60C0
                DC.W $0020,$20C0, $0060,$20C0, $00A0,$20C0, $00C0,$20A0
                DC.W $00C0,$2060, $00E0,$7070, $00E0,$A070, $00E0,$E070
                DC.W $0070,$E070, $0070,$E0E0, $0070,$70E0, $00E0,$70E0

IntBase:        DC.L    0
GfxBase:        DC.L    0
ScreenPtr:      DC.L    0
CurN:           DC.W    8
CurMode:        DC.W    0
AutoRamp:       DC.W    1
BufToggle:      DC.W    0
PeakCyc:        DC.W    0
PeakOvr:        DC.W    0
PassMax:        DC.W    0
HitOverrun:     DC.W    0
RampCnt:        DC.W    0
FrameDiv:       DC.W    0
KeyLock:        DC.W    0
RmbLock:        DC.W    0
ULTimeouts:     DC.W    0

                END
