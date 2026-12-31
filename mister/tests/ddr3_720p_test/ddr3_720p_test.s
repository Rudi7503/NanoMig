; ==============================================================================
; ddr3_720p_test.s - Phase 1b Native 1280x720p @ 50/60 Hz DDR3-Only Test
;
; Proves full native 1280x720p HDMI scanout (ZERO Amiga bitplanes/Amber!):
;   - Switches $DFF840 = $0011 (MODE_EN=1, FB_EN=0, HZ60=1 -> 1280x720p60)
;   - 4 corner markers at (0,0), (1248,0), (0,688), (1248,688) prove exact 1280x720 edges
;   - 12 bouncing 96x64 CLUT8 sprites across the entire 1280x720 screen!
;   - Waits on real 720p VBlank via $DFF842[0] (DDR3_GFX_STAT)
;   - Default BG = pure BLACK #000000; SPACE/RMB toggles smooth 24-bit RGB cycle
;   - F1 toggles 60 Hz ($0011) <-> 50 Hz ($0001) live!
;   - F12 opens BL616 OSD cleanly centered over 1280x720p
;   - LMB or ESC restores MODE_EN=0 (returns cleanly to Amiga display)
; ==============================================================================

                SECTION Code,CODE

CIAAPRA         EQU $BFE001
CIAA_SDR        EQU $BFEC01
POTGOR          EQU $DFF016

; Sprite Engine ($DFF820..$DFF83E)
SPR_PTR_H       EQU $DFF820
SPR_PTR_L       EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_IDX     EQU $DFF826
SPR_PAL_HI      EQU $DFF828
SPR_PAL_LO      EQU $DFF82A
SPR_UL_ADDR     EQU $DFF83C
SPR_UL_DATA     EQU $DFF83E

; Phase 1b DDR3-Only 720p Control ($DFF840..$DFF85E)
DDR3_GFX_CTRL   EQU $DFF840
DDR3_GFX_STAT   EQU $DFF842
DDR3_BG_R_G     EQU $DFF84A
DDR3_BG_B       EQU $DFF84C
DDR3_CUR_LINE   EQU $DFF84E

; DDR3 Layout (non-zero addresses!)
DESC_ADDR_A     EQU $00001000
DESC_ADDR_B     EQU $00002000
CORNER_ADDR     EQU $00008000   ; 32x32 CLUT8 corner marker (1024 bytes)
SPR_BASE_ADDR   EQU $00010000   ; 12 x 96x64 CLUT8 sprites (stride $2000 = 8192 B)

NUM_BOUNCE      EQU 12
TOTAL_SPR       EQU 16          ; 4 corners + 12 bouncing

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                ; Verify DDR3 Option-B capability
                MOVE.W  SPR_UL_DATA,D0
                BTST    #0,D0
                BEQ     .exit

                MOVE.W  #0,SPR_CTRL

                ; Program palette 0..15 (0=transparent, 1..12=vivid colors, 13=white, 14=yellow, 15=dark)
                MOVE.W  #0,SPR_PAL_IDX
                LEA     PalColors(PC),A0
                MOVEQ   #15,D7
.pal_lp:
                MOVE.W  (A0)+,SPR_PAL_HI
                MOVE.W  (A0)+,SPR_PAL_LO
                DBF     D7,.pal_lp

                ; Upload 32x32 corner marker sprite
                MOVE.L  #CORNER_ADDR,D0
                BSR     UploadCornerSprite

                ; Upload 12 unique 96x64 CLUT8 sprites to DDR3
                MOVEQ   #0,D7
.up_lp:
                MOVE.L  D7,D0
                MOVEQ   #13,D1
                LSL.L   D1,D0                   ; * $2000 (8192 B)
                ADDI.L  #SPR_BASE_ADDR,D0
                MOVE.W  D7,D1
                ADDQ.W  #1,D1                   ; color index 1..12
                BSR     UploadBoxSprite96x64
                ADDQ.W  #1,D7
                CMPI.W  #NUM_BOUNCE,D7
                BLT.S   .up_lp

                ; Activate Native 1280x720p60 DDR3-only mode! (BG = pure black #000000)
                MOVE.W  #$0000,DDR3_BG_R_G
                MOVE.W  #$0000,DDR3_BG_B
                MOVE.W  #$0011,DDR3_GFX_CTRL    ; MODE_EN=1, FB_EN=0, HZ60=1 (720p60)
                MOVE.W  #$0011,GfxModeWord

                CLR.W   BufToggle
                CLR.W   BgPhase
                CLR.W   ColorCycle              ; Default = pure BLACK #000000
                CLR.W   RmbLock
                CLR.W   KeyLock

.main_loop:
                BSR     WaitVBlank720p

                ; Update solid RGB24 background (0 = pure #000000, 1 = smooth 24-bit RGB sine-like ramp)
                TST.W   ColorCycle
                BEQ.S   .bg_black
                ADDQ.W  #1,BgPhase
                MOVE.W  BgPhase,D0
                ; Smooth 24-bit R/G/B triangle ramps (proves full 8-bit/ch RGB888!)
                MOVE.W  D0,D1
                ANDI.W  #$007F,D1
                BTST    #7,D0
                BEQ.S   .r_ok
                EORI.W  #$007F,D1
.r_ok:          LSR.W   #1,D1                   ; R = 0..63
                MOVE.W  D0,D2
                ADDI.W  #85,D2
                ANDI.W  #$007F,D2
                BTST    #7,D0
                BNE.S   .g_ok
                EORI.W  #$007F,D2
.g_ok:          LSR.W   #1,D2                   ; G = 0..63
                MOVE.W  D0,D3
                ADDI.W  #170,D3
                ANDI.W  #$007F,D3
                LSR.W   #1,D3                   ; B = 0..63
                LSL.W   #8,D1
                OR.W    D2,D1
                MOVE.W  D1,DDR3_BG_R_G
                MOVE.W  D3,DDR3_BG_B
                BRA.S   .anim
.bg_black:
                MOVE.W  #$0000,DDR3_BG_R_G
                MOVE.W  #$0000,DDR3_BG_B

.anim:
                ; Bounce all 12 sprites across the ENTIRE 1280x720 canvas!
                LEA     SprState(PC),A0
                MOVEQ   #NUM_BOUNCE-1,D7
.an_lp:
                MOVE.W  0(A0),D0                ; x
                ADD.W   4(A0),D0                ; dx
                TST.W   D0
                BGE.S   .x_hi
                MOVEQ   #0,D0
                NEG.W   4(A0)
                BRA.S   .x_st
.x_hi:
                CMPI.W  #1184,D0                ; 1280 - 96 = 1184
                BLE.S   .x_st
                MOVE.W  #1184,D0
                NEG.W   4(A0)
.x_st:
                MOVE.W  D0,0(A0)

                MOVE.W  2(A0),D1                ; y
                ADD.W   6(A0),D1                ; dy
                TST.W   D1
                BGE.S   .y_hi
                MOVEQ   #0,D1
                NEG.W   6(A0)
                BRA.S   .y_st
.y_hi:
                CMPI.W  #656,D1                 ; 720 - 64 = 656
                BLE.S   .y_st
                MOVE.W  #656,D1
                NEG.W   6(A0)
.y_st:
                MOVE.W  D1,2(A0)
                ADDQ.L  #8,A0
                DBF     D7,.an_lp

                ; Upload descriptors to ping-pong DDR3 buffer (unsorted SPR_CTRL=$0001)
                TST.W   BufToggle
                BNE.S   .desc_b
                MOVE.L  #DESC_ADDR_A,D6
                BRA.S   .desc_go
.desc_b:        MOVE.L  #DESC_ADDR_B,D6
.desc_go:
                BSR     SetUlAddr

                ; 4 exact 1280x720 corner markers: (0,0), (1248,0), (0,688), (1248,688)
                ; Rev.4 Descriptor (16 B, Big-Endian):
                ;   Qword 0: y_pos.w, x_pos.w, data_ptr.l
                ;   Qword 1: height.w, {width_words.b, fmt.b}, {prio.b, alpha.b}, ctrl.w
                LEA     CornerPos(PC),A2
                MOVEQ   #3,D7
.cn_lp:
                ; Qword 0: y, x, CORNER_ADDR
                MOVE.W  2(A2),SPR_UL_DATA       ; y
                MOVE.W  0(A2),SPR_UL_DATA       ; x (4-px aligned)
                MOVE.L  #CORNER_ADDR,D2
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                BSR     WaitUlDone
                ; Qword 1: H=32, width_words=4 (32px/8), fmt=7 (CLUT8), prio=$FF, alpha=$FF, ctrl=$0000
                MOVE.W  #$0020,SPR_UL_DATA      ; height = 32
                MOVE.W  #$0407,SPR_UL_DATA      ; width_b = 4 (32px), fmt = 7 (CLUT8)
                MOVE.W  #$FFFF,SPR_UL_DATA      ; prio = $FF (topmost), alpha = $FF
                MOVE.W  #$0000,SPR_UL_DATA      ; ctrl = 0 (1.0x scale, opaque)
                BSR     WaitUlDone
                ADDQ.L  #4,A2
                DBF     D7,.cn_lp

                ; 12 bouncing 96x64 sprites
                LEA     SprState(PC),A2
                MOVEQ   #0,D7
.dl_lp:
                ; Qword 0: y, x (4-px aligned for 4px/clk fast path), data_ptr
                MOVE.W  2(A2),SPR_UL_DATA       ; y
                MOVE.W  0(A2),D1
                ANDI.W  #$FFFC,D1               ; 4-px aligned
                MOVE.W  D1,SPR_UL_DATA          ; x
                MOVE.L  D7,D2
                MOVEQ   #13,D3
                LSL.L   D3,D2
                ADDI.L  #SPR_BASE_ADDR,D2
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                BSR     WaitUlDone
                ; Qword 1: H=64, width_words=12 (96px/8), fmt=7 (CLUT8), prio=$C0+i, alpha=$FF, ctrl=$0000
                MOVE.W  #$0040,SPR_UL_DATA      ; height = 64
                MOVE.W  #$0C07,SPR_UL_DATA      ; width_b = 12 (96px), fmt = 7 (CLUT8)
                MOVE.W  D7,D0
                ADDI.W  #$00C0,D0
                LSL.W   #8,D0
                ORI.W   #$00FF,D0               ; prio = $C0+i, alpha = $FF
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  #$0000,SPR_UL_DATA      ; ctrl = 0 (1.0x scale, opaque)
                BSR     WaitUlDone

                ADDQ.L  #8,A2
                ADDQ.W  #1,D7
                CMPI.W  #NUM_BOUNCE,D7
                BLT.S   .dl_lp

                ; End-of-list sentinel (16 zero bytes)
                MOVEQ   #3,D5
.z1:            MOVE.W  #0,SPR_UL_DATA
                DBF     D5,.z1
                BSR     WaitUlDone
                MOVEQ   #3,D5
.z2:            MOVE.W  #0,SPR_UL_DATA
                DBF     D5,.z2
                BSR     WaitUlDone

                ; Point Sprite Engine to freshly written descriptor buffer
                MOVE.L  D6,D0
                SWAP    D0
                MOVE.W  D0,SPR_PTR_H
                SWAP    D0
                MOVE.W  D0,SPR_PTR_L
                MOVE.W  #$0001,SPR_CTRL         ; Engine ON, unsorted
                EORI.W  #1,BufToggle

                ; Check RMB -> toggle pure black vs 24-bit RGB cycle
                BTST    #2,POTGOR
                BNE.S   .rmb_up
                TST.W   RmbLock
                BNE.S   .chk_kbd
                MOVE.W  #1,RmbLock
                EORI.W  #1,ColorCycle
                BRA.S   .chk_kbd
.rmb_up:        CLR.W   RmbLock

.chk_kbd:
                MOVEQ   #0,D0
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                BTST    #7,D0
                BNE.S   .key_up
                CMPI.B  #$45,D0                 ; ESC -> exit
                BEQ.S   .restore
                CMPI.B  #$40,D0                 ; SPACE -> toggle BG black/cycle
                BEQ.S   .do_space
                CMPI.B  #$50,D0                 ; F1 -> toggle 50Hz / 60Hz
                BEQ.S   .do_f1
                BRA.S   .chk_lmb
.do_space:
                TST.W   KeyLock
                BNE.S   .chk_lmb
                MOVE.W  #1,KeyLock
                EORI.W  #1,ColorCycle
                BRA.S   .chk_lmb
.do_f1:
                TST.W   KeyLock
                BNE.S   .chk_lmb
                MOVE.W  #1,KeyLock
                EORI.W  #$0010,GfxModeWord
                MOVE.W  GfxModeWord,DDR3_GFX_CTRL
                BRA.S   .chk_lmb
.key_up:        CLR.W   KeyLock

.chk_lmb:
                BTST    #6,CIAAPRA
                BNE     .main_loop

.restore:
                MOVE.W  #0,SPR_CTRL
                MOVE.W  #0,DDR3_GFX_CTRL        ; MODE_EN=0 -> restore Amiga display!
.exit:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; WaitVBlank720p: waits for rising edge of $DFF842[0] (native 720p VBlank!)
; ------------------------------------------------------------------------------
WaitVBlank720p:
.w0:            MOVE.W  DDR3_GFX_STAT,D0
                BTST    #0,D0
                BNE.S   .w0
.w1:            MOVE.W  DDR3_GFX_STAT,D0
                BTST    #0,D0
                BEQ.S   .w1
                RTS

; ------------------------------------------------------------------------------
; SetUlAddr: D6 = 30-bit DDR3 byte address (8-byte aligned)
; ------------------------------------------------------------------------------
SetUlAddr:
                TST.W   SPR_UL_ADDR             ; reset ul_phase = 0
                MOVE.L  D6,D0
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR          ; high word
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR          ; low word
                RTS

; ------------------------------------------------------------------------------
; WaitUlDone: polls SPR_UL_DATA bit 1 (ul_busy == 0) & bit 2 (ul_done == 1)
; ------------------------------------------------------------------------------
WaitUlDone:
                MOVE.W  #4095,D4
.wp:            MOVE.W  SPR_UL_DATA,D0
                BTST    #1,D0
                BNE.S   .wn
                BTST    #2,D0
                BNE.S   .wd
.wn:            DBF     D4,.wp
.wd:            RTS

; ------------------------------------------------------------------------------
; UploadCornerSprite: uploads 32x32 CLUT8 bright yellow/white corner square
;   D0 = DDR3 base address
; ------------------------------------------------------------------------------
UploadCornerSprite:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  D0,D6
                BSR     SetUlAddr
                MOVEQ   #0,D5                   ; y = 0..31
.cy:
                MOVEQ   #0,D2                   ; q = 0..3 (4 quads * 8 px = 32 px)
.cq:
                MOVEQ   #0,D3                   ; w = 0..3 (4 words = 8 px)
.cw:
                ; Outer 2px border = white (13), inner = yellow (14), center crosshair = red (1)
                MOVE.W  D2,D0
                LSL.W   #3,D0
                ADD.W   D3,D0
                ADD.W   D3,D0                   ; x = 0,2..30
                MOVEQ   #14,D1                  ; yellow fill
                CMPI.W  #2,D5
                BLT.S   .cbdr
                CMPI.W  #30,D5
                BGE.S   .cbdr
                CMPI.W  #2,D0
                BLT.S   .cbdr
                CMPI.W  #30,D0
                BGE.S   .cbdr
                CMPI.W  #14,D5
                BLT.S   .cpk
                CMPI.W  #18,D5
                BGE.S   .cpk
                CMPI.W  #14,D0
                BLT.S   .cpk
                CMPI.W  #18,D0
                BGE.S   .cpk
                MOVEQ   #1,D1                   ; center red dot
                BRA.S   .cpk
.cbdr:          MOVEQ   #13,D1                  ; white border
.cpk:           MOVE.W  D1,D0
                LSL.W   #8,D0
                OR.W    D1,D0
                MOVE.W  D0,SPR_UL_DATA
                ADDQ.W  #1,D3
                CMPI.W  #4,D3
                BLT.S   .cw
                BSR     WaitUlDone
                ADDQ.W  #1,D2
                CMPI.W  #4,D2
                BLT.S   .cq
                ADDQ.W  #1,D5
                CMPI.W  #32,D5
                BLT.S   .cy
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; UploadBoxSprite96x64: uploads 96x64 CLUT8 sprite with 2px white border + stripe
;   D0 = DDR3 base address, D1 = fill color index (1..12)
; ------------------------------------------------------------------------------
UploadBoxSprite96x64:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  D0,D6
                MOVE.W  D1,D7                   ; base color
                BSR     SetUlAddr
                MOVEQ   #0,D5                   ; y = 0..63
.ylp:
                MOVEQ   #0,D2                   ; q = 0..11 (12 quads * 8 px = 96 px)
.qlp:
                MOVEQ   #0,D3                   ; w = 0..3 (4 words = 8 px)
.wlp:
                MOVE.W  D2,D0
                LSL.W   #3,D0
                ADD.W   D3,D0
                ADD.W   D3,D0                   ; x = 0,2..94
                CMPI.W  #2,D5
                BLT.S   .bdr
                CMPI.W  #62,D5
                BGE.S   .bdr
                CMPI.W  #2,D0
                BLT.S   .bdr
                CMPI.W  #94,D0
                BGE.S   .bdr
                ; Diagonal dark stripe pattern inside box
                MOVE.W  D0,D1
                ADD.W   D5,D1
                BTST    #4,D1
                BNE.S   .fill
                MOVEQ   #15,D1                  ; dark accent stripe
                BRA.S   .pack
.fill:          MOVE.W  D7,D1
                BRA.S   .pack
.bdr:           MOVEQ   #13,D1                  ; bright white border
.pack:          MOVE.W  D1,D0
                LSL.W   #8,D0
                OR.W    D1,D0
                MOVE.W  D0,SPR_UL_DATA
                ADDQ.W  #1,D3
                CMPI.W  #4,D3
                BLT.S   .wlp
                BSR     WaitUlDone
                ADDQ.W  #1,D2
                CMPI.W  #12,D2
                BLT.S   .qlp
                ADDQ.W  #1,D5
                CMPI.W  #64,D5
                BLT.S   .ylp
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; Data Tables
; ------------------------------------------------------------------------------
PalColors:
                DC.W    $0000,$0000             ; 0: transparent
                DC.W    $00FF,$3030             ; 1: crimson red
                DC.W    $0030,$FF40             ; 2: emerald green
                DC.W    $0030,$90FF             ; 3: sky blue
                DC.W    $00FF,$D020             ; 4: gold yellow
                DC.W    $00FF,$40E0             ; 5: magenta
                DC.W    $0020,$F0F0             ; 6: cyan
                DC.W    $00FF,$8020             ; 7: orange
                DC.W    $00A0,$60FF             ; 8: violet
                DC.W    $0080,$FF80             ; 9: mint
                DC.W    $00FF,$7090             ; 10: coral pink
                DC.W    $0060,$D0FF             ; 11: ice blue
                DC.W    $00D0,$FF30             ; 12: lime
                DC.W    $00FF,$FFFF             ; 13: pure white
                DC.W    $00FF,$EE00             ; 14: bright yellow
                DC.W    $0028,$2C38             ; 15: dark slate accent

CornerPos:
                DC.W    0,    0
                DC.W    1248, 0
                DC.W    0,    688
                DC.W    1248, 688

; 12 bouncing sprites across full 1280x720: (x, y, dx, dy)
SprState:
                DC.W    80,   60,   4,  3
                DC.W    240,  120, -5,  3
                DC.W    420,  200,  3, -4
                DC.W    600,  280, -4, -3
                DC.W    780,  360,  6,  2
                DC.W    940,  440, -3,  5
                DC.W    1080, 520,  4, -5
                DC.W    160,  580, -6, -2
                DC.W    340,  400,  5,  4
                DC.W    520,  160, -4,  4
                DC.W    700,  500,  3, -3
                DC.W    880,  240, -5, -4

GfxModeWord:    DC.W    $0011
BufToggle:      DC.W    0
BgPhase:        DC.W    0
ColorCycle:     DC.W    0
RmbLock:        DC.W    0
KeyLock:        DC.W    0

                END
