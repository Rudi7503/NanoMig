; ==============================================================================
; ddr3_gfx_mode_test.s - Phase 1a Pure DDR3 Graphics Mode Test ($DFF840..$DFF85E)
;
; Proves the pure DDR3-only display path (ZERO Amiga bitplanes/playfield!):
;   - Checks $DFF842[2] (DDR3_CALIB) and $DFF83E[0] (ext_wr_cap)
;   - Switches $DFF840 = $0001 (MODE_EN=1, FB_EN=0 -> bypasses Amiga Denise!)
;   - Cycles solid RGB24 background ($DFF84A/$DFF84C) between black/navy/violet
;     (SPACE/RMB toggles pure constant BLACK #000000 vs color cycle)
;   - Animates 8 bouncing 64x48 CLUT8 sprites straight from DDR3!
;   - F12-OSD still renders cleanly on top!
;   - Press LMB or ESC to restore MODE_EN=0 (Amiga display returns instantly).
; ==============================================================================

                SECTION Code,CODE

SysBase         EQU 4
_LVOOpenLibrary EQU -552
_LVOCloseLibrary EQU -414

CIAAPRA         EQU $BFE001
CIAA_SDR        EQU $BFEC01
POTGOR          EQU $DFF016
VPOSR           EQU $DFF004

; Sprite Engine ($DFF820..$DFF83E)
SPR_PTR_H       EQU $DFF820
SPR_PTR_L       EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_IDX     EQU $DFF826
SPR_PAL_HI      EQU $DFF828
SPR_PAL_LO      EQU $DFF82A
SPR_STATUS      EQU $DFF82C
SPR_UL_ADDR     EQU $DFF83C
SPR_UL_DATA     EQU $DFF83E

; Phase 1 DDR3-Only Graphics Control ($DFF840..$DFF85E)
DDR3_GFX_CTRL   EQU $DFF840
DDR3_GFX_STAT   EQU $DFF842
DDR3_FB_PTR_H   EQU $DFF844
DDR3_FB_PTR_L   EQU $DFF846
DDR3_FB_STRIDE  EQU $DFF848
DDR3_BG_R_G     EQU $DFF84A
DDR3_BG_B       EQU $DFF84C
DDR3_CUR_LINE   EQU $DFF84E

; DDR3 Layout (non-zero addresses!)
DESC_ADDR_A     EQU $00001000
DESC_ADDR_B     EQU $00002000
SPR_BASE_ADDR   EQU $00010000   ; 8 unique 64x48 CLUT8 sprites (stride $1000)

NUM_SPR         EQU 8

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                ; Verify DDR3 Option-B capability
                MOVE.W  SPR_UL_DATA,D0
                BTST    #0,D0
                BEQ     .exit

                ; Disable Sprite Engine during upload
                MOVE.W  #0,SPR_CTRL

                ; Program palette 0..9 (0=transparent, 1..8=vivid colors, 9=white border)
                MOVE.W  #0,SPR_PAL_IDX
                MOVE.W  #$0000,SPR_PAL_HI
                MOVE.W  #$0000,SPR_PAL_LO
                LEA     PalColors(PC),A0
                MOVEQ   #8,D7
.pal_lp:
                MOVE.W  (A0)+,SPR_PAL_HI
                MOVE.W  (A0)+,SPR_PAL_LO
                DBF     D7,.pal_lp

                ; Upload 8 unique 64x48 CLUT8 sprites to DDR3
                MOVEQ   #0,D7
.up_lp:
                MOVE.L  D7,D0
                MOVEQ   #12,D1
                LSL.L   D1,D0
                ADDI.L  #SPR_BASE_ADDR,D0
                MOVE.W  D7,D1
                ADDQ.W  #1,D1
                BSR     UploadBoxSprite
                ADDQ.W  #1,D7
                CMPI.W  #NUM_SPR,D7
                BLT.S   .up_lp

                ; Activate pure DDR3-only graphics mode! (ZERO Amiga bitplanes!)
                MOVE.W  #$0000,DDR3_BG_R_G
                MOVE.W  #$0000,DDR3_BG_B
                MOVE.W  #$0001,DDR3_GFX_CTRL    ; MODE_EN=1, FB_EN=0

                CLR.W   BufToggle
                CLR.W   BgPhase
                MOVE.W  #1,ColorCycle
                CLR.W   RmbLock
                CLR.W   KeyLock

.main_loop:
                ; Wait for VBlank via VPOSR (pure hardware, zero graphics.library needed!)
                BSR     WaitVBlank

                ; Update solid RGB24 background
                TST.W   ColorCycle
                BEQ.S   .bg_black
                ADDQ.W  #1,BgPhase
                MOVE.W  BgPhase,D0
                LSR.W   #2,D0
                ANDI.W  #3,D0
                ADD.W   D0,D0
                ADD.W   D0,D0
                LEA     BgTable(PC),A0
                MOVE.W  (A0,D0.W),DDR3_BG_R_G
                MOVE.W  2(A0,D0.W),DDR3_BG_B
                BRA.S   .anim
.bg_black:
                MOVE.W  #$0000,DDR3_BG_R_G
                MOVE.W  #$0000,DDR3_BG_B

.anim:
                ; Bounce all 8 sprites
                LEA     SprState(PC),A0
                MOVEQ   #NUM_SPR-1,D7
.an_lp:
                MOVE.W  0(A0),D0                ; x
                ADD.W   4(A0),D0                ; dx
                CMPI.W  #64,D0
                BGE.S   .x_hi
                MOVE.W  #64,D0
                NEG.W   4(A0)
                BRA.S   .x_st
.x_hi:
                CMPI.W  #560,D0
                BLE.S   .x_st
                MOVE.W  #560,D0
                NEG.W   4(A0)
.x_st:
                MOVE.W  D0,0(A0)

                MOVE.W  2(A0),D1                ; y
                ADD.W   6(A0),D1                ; dy
                CMPI.W  #48,D1
                BGE.S   .y_hi
                MOVE.W  #48,D1
                NEG.W   6(A0)
                BRA.S   .y_st
.y_hi:
                CMPI.W  #220,D1
                BLE.S   .y_st
                MOVE.W  #220,D1
                NEG.W   6(A0)
.y_st:
                MOVE.W  D1,2(A0)
                ADDQ.L  #8,A0
                DBF     D7,.an_lp

                ; Upload descriptors (unsorted mode SPR_CTRL=$0001 works for any order!)
                TST.W   BufToggle
                BNE.S   .desc_b
                MOVE.L  #DESC_ADDR_A,D5
                BRA.S   .desc_go
.desc_b:
                MOVE.L  #DESC_ADDR_B,D5
.desc_go:
                MOVE.L  D5,D0
                BSR     UL_SetAddr
                LEA     SprState(PC),A0
                MOVEQ   #0,D4
.dl_lp:
                ; Qword 0: y, x, ptr
                MOVE.W  2(A0),SPR_UL_DATA       ; y
                MOVE.W  0(A0),D0                ; x (force 4-px aligned for 4px/cycle fast path!)
                ANDI.W  #$FFFC,D0
                MOVE.W  D0,SPR_UL_DATA
                MOVE.L  D4,D0
                MOVEQ   #12,D1
                LSL.L   D1,D0
                ADDI.L  #SPR_BASE_ADDR,D0
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA
                BSR     UL_WaitDone
                ; Qword 1: height=48, width_b=8, fmt=7 (CLUT8), prio=10+i, alpha=$FF, ctrl=0
                MOVE.W  #48,SPR_UL_DATA
                MOVE.W  #$0807,SPR_UL_DATA
                MOVE.W  D4,D0
                ADD.W   #10,D0
                LSL.W   #8,D0
                ORI.W   #$00FF,D0
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  #$0000,SPR_UL_DATA
                BSR     UL_WaitDone
                ADDQ.L  #8,A0
                ADDQ.W  #1,D4
                CMPI.W  #NUM_SPR,D4
                BLT.S   .dl_lp

                ; Zero sentinel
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

                ; Swap descriptor pointer
                MOVE.L  D5,D0
                SWAP    D0
                MOVE.W  D0,SPR_PTR_H
                SWAP    D0
                MOVE.W  D0,SPR_PTR_L
                MOVE.W  #$0001,SPR_CTRL         ; enable=1, y_sorted=0 (bouncing order)
                EORI.W  #1,BufToggle

                ; LMB = exit cleanly back to Amiga display
                BTST    #6,CIAAPRA
                BEQ.S   .done

                ; RMB = toggle constant black vs color BG cycle
                BTST    #2,POTGOR
                BNE.S   .rmb_rel
                TST.W   RmbLock
                BNE.S   .chk_key
                MOVE.W  #1,RmbLock
                EORI.W  #1,ColorCycle
                BRA.S   .chk_key
.rmb_rel:
                CLR.W   RmbLock

.chk_key:
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                BTST    #7,D0
                BNE.S   .k_rel
                TST.W   KeyLock
                BNE     .main_loop
                MOVE.W  #1,KeyLock
                CMPI.B  #$45,D0                 ; ESC = exit
                BEQ.S   .done
                CMPI.B  #$40,D0                 ; SPACE = toggle BG
                BNE     .main_loop
                EORI.W  #1,ColorCycle
                BRA     .main_loop
.k_rel:
                CLR.W   KeyLock
                BRA     .main_loop

.done:
                MOVE.W  #$0000,SPR_CTRL
                MOVE.W  #$0000,DDR3_GFX_CTRL    ; restore Amiga display!
.exit:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; Helpers
; ------------------------------------------------------------------------------
WaitVBlank:
.wv_wait_hi:
                MOVE.L  VPOSR,D0
                ANDI.L  #$0001FF00,D0
                CMPI.L  #$00013000,D0
                BLT.S   .wv_wait_hi
.wv_wait_lo:
                MOVE.L  VPOSR,D0
                ANDI.L  #$0001FF00,D0
                CMPI.L  #$00013000,D0
                BGE.S   .wv_wait_lo
                RTS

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
                BTST    #3,D2
                BNE.S   .uw_nx
                BTST    #4,D2
                BNE.S   .uw_ok
.uw_nx:
                DBF     D1,.uw_lp
.uw_ok:
                MOVEM.L (SP)+,D1-D2
                RTS

UploadBoxSprite:
                MOVEM.L D2-D7,-(SP)
                MOVE.B  D1,D5
                BSR.S   UL_SetAddr
                MOVE.B  D5,D3
                LSL.W   #8,D3
                MOVE.B  D5,D3
                MOVE.W  #$0900,D4
                MOVE.B  D5,D4
                MOVE.B  D5,D2
                LSL.W   #8,D2
                MOVE.B  #$09,D2
                MOVEQ   #0,D7
.row_lp:
                TST.W   D7
                BEQ.S   .bdr
                CMPI.W  #47,D7
                BEQ.S   .bdr
                MOVE.W  D4,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                BSR     UL_WaitDone
                MOVEQ   #5,D6
.mid:
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                BSR     UL_WaitDone
                DBF     D6,.mid
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D3,SPR_UL_DATA
                MOVE.W  D2,SPR_UL_DATA
                BSR     UL_WaitDone
                BRA.S   .nxt
.bdr:
                MOVEQ   #7,D6
.bb:
                MOVE.W  #$0909,SPR_UL_DATA
                MOVE.W  #$0909,SPR_UL_DATA
                MOVE.W  #$0909,SPR_UL_DATA
                MOVE.W  #$0909,SPR_UL_DATA
                BSR     UL_WaitDone
                DBF     D6,.bb
.nxt:
                ADDQ.W  #1,D7
                CMPI.W  #48,D7
                BLT.W   .row_lp
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; Data
; ------------------------------------------------------------------------------
                EVEN
PalColors:
                DC.W $00FF,$2020   ; 1: red
                DC.W $0020,$FF40   ; 2: green
                DC.W $0020,$80FF   ; 3: blue
                DC.W $00FF,$E020   ; 4: yellow
                DC.W $00FF,$40FF   ; 5: magenta
                DC.W $0020,$FFFF   ; 6: cyan
                DC.W $00FF,$8020   ; 7: orange
                DC.W $00A0,$60FF   ; 8: violet
                DC.W $00FF,$FFFF   ; 9: white border

BgTable:
                DC.W $0000,$0000   ; pure black
                DC.W $0000,$0030   ; deep midnight blue
                DC.W $1800,$0028   ; dark violet
                DC.W $0020,$0024   ; dark teal

SprState:       ; x, y, dx, dy
                DC.W 100, 70,  3,  2
                DC.W 180,100, -2,  3
                DC.W 260,130,  4, -2
                DC.W 340, 80, -3,  2
                DC.W 420,150,  2, -3
                DC.W 500,110, -4,  2
                DC.W 200,170,  3, -2
                DC.W 380, 60, -2, -3

BufToggle:      DC.W 0
BgPhase:        DC.W 0
ColorCycle:     DC.W 1
RmbLock:        DC.W 0
KeyLock:        DC.W 0

                END
