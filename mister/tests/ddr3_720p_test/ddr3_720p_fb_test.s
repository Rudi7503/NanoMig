; ==============================================================================
; ddr3_720p_fb_test.s - Phase 2 Native 1280x720p DDR3 Framebuffer + Sprites Test
;
; Proves full Phase 2 DDR3-Only 720p pipeline:
;   - Uploads 3 full 1280x720 framebuffers into 1 GB DDR3 via Option-B (~0.6 s):
;       1) CLUT8  @ $00100000 (1280 B/line, color bars + 1px border + transparent window)
;       2) RGB565 @ $00400000 (2560 B/line, smooth 16-bit R/G/B gradient + 1px white border)
;       3) ARGB32 @ $00800000 (5120 B/line, smooth 24-bit RGB888 gradient + A=0 transparent hole)
;   - Renders 12 bouncing 96x64 CLUT8 sprites simultaneously ON TOP of the active FB!
;   - Controls (close OSD with F12 first):
;       1 / 2 / 3 : Switch live between CLUT8 / RGB565 / ARGB32 framebuffer
;       0         : Disable FB (FB_EN=0 -> solid BG + sprites only)
;       SPACE/RMB : Toggle solid BG pure BLACK #000000 <-> smooth 24-bit RGB cycle
;                   (visible through transparent regions of CLUT8 & ARGB32!)
;       F1        : Toggle live 1280x720p @ 60 Hz <-> 50 Hz
;       F12       : Open/close BL616 OSD centered on 720p
;       ESC / LMB : Return cleanly & pixel-centered to Amiga 720x576@50Hz!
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

; Phase 1/2 DDR3-Only 720p Control ($DFF840..$DFF85E)
DDR3_GFX_CTRL   EQU $DFF840
DDR3_GFX_STAT   EQU $DFF842
DDR3_FB_PTR_H   EQU $DFF844
DDR3_FB_PTR_L   EQU $DFF846
DDR3_FB_STRIDE  EQU $DFF848
DDR3_BG_R_G     EQU $DFF84A
DDR3_BG_B       EQU $DFF84C
DDR3_CUR_LINE   EQU $DFF84E

; DDR3 Layout (non-zero, 32-byte aligned)
DESC_ADDR_A     EQU $00001000
DESC_ADDR_B     EQU $00002000
SPR_BASE_ADDR   EQU $00010000   ; 12 x 96x64 CLUT8 sprites (stride $2000)
FB_CLUT8_ADDR   EQU $00100000   ; 1280 x 720 x 1 = 921,600 B
FB_RGB565_ADDR  EQU $00400000   ; 1280 x 720 x 2 = 1,843,200 B
FB_ARGB32_ADDR  EQU $00800000   ; 1280 x 720 x 4 = 3,686,400 B

NUM_BOUNCE      EQU 12

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                ; Verify DDR3 Option-B capability
                MOVE.W  SPR_UL_DATA,D0
                BTST    #0,D0
                BEQ     .exit

                MOVE.W  #0,SPR_CTRL

                ; Program 256-entry palette (auto-mirrored into FB CLUT8 palette!)
                ; 0..15 from PalColors table, 16..255 smooth color ramp
                MOVE.W  #0,SPR_PAL_IDX
                LEA     PalColors(PC),A0
                MOVEQ   #15,D7
.pal0:
                MOVE.W  (A0)+,SPR_PAL_HI
                MOVE.W  (A0)+,SPR_PAL_LO
                DBF     D7,.pal0

                ; Entries 16..255: 240-step smooth cyan/blue/purple/gold gradient for CLUT8 FB
                MOVEQ   #16,D6
.pal1:
                MOVE.W  D6,D0
                SUBI.W  #16,D0                  ; 0..239
                ; R = D0
                MOVE.W  D0,SPR_PAL_HI
                ; G = (239 - D0), B = (D0 << 1) & $FF
                MOVE.W  #239,D1
                SUB.W   D0,D1
                LSL.W   #8,D1
                MOVE.W  D0,D2
                ADD.W   D2,D2
                ANDI.W  #$00FF,D2
                OR.W    D2,D1
                MOVE.W  D1,SPR_PAL_LO
                ADDQ.W  #1,D6
                CMPI.W  #256,D6
                BLT.S   .pal1

                ; Upload 12 bouncing 96x64 CLUT8 sprites
                MOVEQ   #0,D7
.up_spr:
                MOVE.L  D7,D0
                MOVEQ   #13,D1
                LSL.L   D1,D0
                ADDI.L  #SPR_BASE_ADDR,D0
                MOVE.W  D7,D1
                ADDQ.W  #1,D1
                BSR     UploadBoxSprite96x64
                ADDQ.W  #1,D7
                CMPI.W  #NUM_BOUNCE,D7
                BLT.S   .up_spr

                ; Upload all 3 full 1280x720 framebuffers into DDR3!
                BSR     UploadFB_CLUT8
                BSR     UploadFB_RGB565
                BSR     UploadFB_ARGB32

                ; Activate 1280x720p60 with RGB565 Framebuffer ON (default so TrueColor is immediately visible!)
                MOVE.W  #$0810,DDR3_BG_R_G      ; Deep midnight blue BG (visible in transparent windows)
                MOVE.W  #$0028,DDR3_BG_B
                MOVE.W  #1,CurFbMode            ; 1 = RGB565 (press 1=CLUT8, 2=RGB565, 3=ARGB32, 0=Off)
                MOVE.W  #$0010,Hz60Bit          ; 60 Hz default
                BSR     ApplyFbMode

                CLR.W   BufToggle
                CLR.W   BgPhase
                MOVE.W  #1,ColorCycle           ; Smooth BG cycle on by default to show transparency!
                CLR.W   RmbLock
                CLR.W   KeyLock

.main_loop:
                BSR     WaitVBlank720p

                ; Update solid RGB24 background (visible through CLUT8 idx0 & ARGB32 A=0 holes!)
                TST.W   ColorCycle
                BEQ.S   .bg_black
                ADDQ.W  #1,BgPhase
                MOVE.W  BgPhase,D0
                MOVE.W  D0,D1
                ANDI.W  #$007F,D1
                BTST    #7,D0
                BEQ.S   .r_ok
                EORI.W  #$007F,D1
.r_ok:          LSL.W   #1,D1                   ; R = 0..254
                MOVE.W  D0,D2
                ADDI.W  #85,D2
                ANDI.W  #$007F,D2
                BTST    #7,D0
                BNE.S   .g_ok
                EORI.W  #$007F,D2
.g_ok:          LSL.W   #1,D2
                MOVE.W  D0,D3
                ADDI.W  #170,D3
                ANDI.W  #$007F,D3
                LSL.W   #1,D3
                LSL.W   #8,D1
                OR.W    D2,D1
                MOVE.W  D1,DDR3_BG_R_G
                MOVE.W  D3,DDR3_BG_B
                BRA.S   .anim
.bg_black:
                MOVE.W  #$0000,DDR3_BG_R_G
                MOVE.W  #$0000,DDR3_BG_B

.anim:
                ; Animate 12 bouncing 96x64 sprites across full 1280x720
                LEA     SprState(PC),A0
                MOVEQ   #NUM_BOUNCE-1,D7
.an_lp:
                MOVE.W  0(A0),D0
                ADD.W   4(A0),D0
                TST.W   D0
                BGE.S   .x_hi
                MOVEQ   #0,D0
                NEG.W   4(A0)
                BRA.S   .x_st
.x_hi:          CMPI.W  #1184,D0
                BLE.S   .x_st
                MOVE.W  #1184,D0
                NEG.W   4(A0)
.x_st:          MOVE.W  D0,0(A0)

                MOVE.W  2(A0),D1
                ADD.W   6(A0),D1
                TST.W   D1
                BGE.S   .y_hi
                MOVEQ   #0,D1
                NEG.W   6(A0)
                BRA.S   .y_st
.y_hi:          CMPI.W  #656,D1
                BLE.S   .y_st
                MOVE.W  #656,D1
                NEG.W   6(A0)
.y_st:          MOVE.W  D1,2(A0)
                ADDQ.L  #8,A0
                DBF     D7,.an_lp

                ; Upload Rev.4 sprite descriptors
                TST.W   BufToggle
                BNE.S   .desc_b
                MOVE.L  #DESC_ADDR_A,D6
                BRA.S   .desc_go
.desc_b:        MOVE.L  #DESC_ADDR_B,D6
.desc_go:
                BSR     SetUlAddr
                LEA     SprState(PC),A2
                MOVEQ   #0,D7
.dl_lp:
                MOVE.W  2(A2),SPR_UL_DATA       ; y
                MOVE.W  0(A2),D1
                ANDI.W  #$FFFC,D1
                MOVE.W  D1,SPR_UL_DATA          ; x (4-px aligned)
                MOVE.L  D7,D2
                MOVEQ   #13,D3
                LSL.L   D3,D2
                ADDI.L  #SPR_BASE_ADDR,D2
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                SWAP    D2
                MOVE.W  D2,SPR_UL_DATA
                BSR     WaitUlDone
                MOVE.W  #$0040,SPR_UL_DATA      ; H=64
                MOVE.W  #$0C07,SPR_UL_DATA      ; width_b=12 (96px), fmt=7 (CLUT8)
                MOVE.W  D7,D0
                ADDI.W  #$00C0,D0
                LSL.W   #8,D0
                ORI.W   #$00FF,D0
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  #$0000,SPR_UL_DATA      ; ctrl=0 (1.0x)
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

                MOVE.L  D6,D0
                SWAP    D0
                MOVE.W  D0,SPR_PTR_H
                SWAP    D0
                MOVE.W  D0,SPR_PTR_L
                MOVE.W  #$0001,SPR_CTRL
                EORI.W  #1,BufToggle

                ; Check RMB -> toggle BG black/cycle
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
                BNE     .key_up
                CMPI.B  #$45,D0                 ; ESC -> exit
                BEQ     .restore
                TST.W   KeyLock
                BNE     .chk_lmb
                CMPI.B  #$40,D0                 ; SPACE
                BEQ.S   .k_space
                CMPI.B  #$50,D0                 ; F1
                BEQ.S   .k_f1
                CMPI.B  #$01,D0                 ; '1' -> CLUT8
                BEQ.S   .k_m1
                CMPI.B  #$02,D0                 ; '2' -> RGB565
                BEQ.S   .k_m2
                CMPI.B  #$03,D0                 ; '3' -> ARGB32
                BEQ.S   .k_m3
                CMPI.B  #$0A,D0                 ; '0' -> FB OFF
                BEQ.S   .k_m0
                BRA     .chk_lmb
.k_space:       MOVE.W  #1,KeyLock
                EORI.W  #1,ColorCycle
                BRA.S   .chk_lmb
.k_f1:          MOVE.W  #1,KeyLock
                EORI.W  #$0010,Hz60Bit
                BSR     ApplyFbMode
                BRA.S   .chk_lmb
.k_m0:          MOVE.W  #1,KeyLock
                MOVE.W  #3,CurFbMode            ; 3 = FB OFF
                BSR     ApplyFbMode
                BRA.S   .chk_lmb
.k_m1:          MOVE.W  #1,KeyLock
                MOVE.W  #0,CurFbMode            ; 0 = CLUT8
                BSR     ApplyFbMode
                BRA.S   .chk_lmb
.k_m2:          MOVE.W  #1,KeyLock
                MOVE.W  #1,CurFbMode            ; 1 = RGB565
                BSR     ApplyFbMode
                BRA.S   .chk_lmb
.k_m3:          MOVE.W  #1,KeyLock
                MOVE.W  #2,CurFbMode            ; 2 = ARGB32
                BSR     ApplyFbMode
                BRA.S   .chk_lmb
.key_up:        CLR.W   KeyLock

.chk_lmb:
                BTST    #6,CIAAPRA
                BNE     .main_loop

.restore:
                MOVE.W  #0,SPR_CTRL
                MOVE.W  #0,DDR3_GFX_CTRL        ; MODE_EN=0 -> pixel-centered return to 576p50!
.exit:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; ApplyFbMode: programs FB_PTR, FB_STRIDE, DDR3_GFX_CTRL from CurFbMode & Hz60Bit
;   CurFbMode: 0=CLUT8, 1=RGB565, 2=ARGB32, 3=FB_OFF
; ------------------------------------------------------------------------------
ApplyFbMode:
                MOVE.W  CurFbMode,D0
                CMPI.W  #0,D0
                BEQ.S   .m_clut8
                CMPI.W  #1,D0
                BEQ.S   .m_rgb565
                CMPI.W  #2,D0
                BEQ.S   .m_argb32
                ; FB OFF
                MOVE.W  Hz60Bit,D1
                ORI.W   #$0001,D1               ; MODE_EN=1, FB_EN=0
                MOVE.W  D1,DDR3_GFX_CTRL
                RTS
.m_clut8:
                MOVE.L  #FB_CLUT8_ADDR,D0
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_H
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_L
                MOVE.W  #1280,DDR3_FB_STRIDE
                MOVE.W  Hz60Bit,D1
                ORI.W   #$0003,D1               ; MODE_EN=1, FB_EN=1, FMT=00 (CLUT8)
                MOVE.W  D1,DDR3_GFX_CTRL
                RTS
.m_rgb565:
                MOVE.L  #FB_RGB565_ADDR,D0
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_H
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_L
                MOVE.W  #2560,DDR3_FB_STRIDE
                MOVE.W  Hz60Bit,D1
                ORI.W   #$0007,D1               ; MODE_EN=1, FB_EN=1, FMT=01 (RGB565)
                MOVE.W  D1,DDR3_GFX_CTRL
                RTS
.m_argb32:
                MOVE.L  #FB_ARGB32_ADDR,D0
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_H
                SWAP    D0
                MOVE.W  D0,DDR3_FB_PTR_L
                MOVE.W  #5120,DDR3_FB_STRIDE
                MOVE.W  Hz60Bit,D1
                ORI.W   #$000B,D1               ; MODE_EN=1, FB_EN=1, FMT=10 (ARGB32)
                MOVE.W  D1,DDR3_GFX_CTRL
                RTS

; ------------------------------------------------------------------------------
; UploadFB_CLUT8: 1280x720 CLUT8 (1280 B/line = 160 Qwords/line)
;   White 2px outer border, center transparent window (idx 0 -> shows BG!),
;   smooth 240-color palette gradient + crisp vertical color bars
; ------------------------------------------------------------------------------
UploadFB_CLUT8:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  #FB_CLUT8_ADDR,D6
                BSR     SetUlAddr
                MOVEQ   #0,D5                   ; y = 0..719
.cy:
                MOVEQ   #0,D2                   ; q = 0..159 (8 px each = 1280 px)
.cq:
                ; Determine color index for this 8-px block
                CMPI.W  #2,D5
                BLT.S   .c_white
                CMPI.W  #718,D5
                BGE.S   .c_white
                TST.W   D2
                BEQ.S   .c_white
                CMPI.W  #159,D2
                BEQ.S   .c_white
                ; Center transparent window (x in [448..831] -> q in [56..103], y in [220..499])
                CMPI.W  #220,D5
                BLT.S   .c_grad
                CMPI.W  #500,D5
                BGE.S   .c_grad
                CMPI.W  #56,D2
                BLT.S   .c_grad
                CMPI.W  #104,D2
                BGE.S   .c_grad
                MOVEQ   #0,D1                   ; transparent -> shows live RGB24 solid BG!
                BRA.S   .c_emit
.c_white:       MOVEQ   #13,D1                  ; pure white border
                BRA.S   .c_emit
.c_grad:
                ; Diagonal 240-entry palette ramp (16..255)
                MOVE.W  D2,D1
                MOVE.W  D5,D0
                LSR.W   #2,D0
                ADD.W   D0,D1
                ANDI.W  #$007F,D1
                ADD.W   D1,D1
                ADDI.W  #16,D1
                CMPI.W  #255,D1
                BLE.S   .c_emit
                MOVE.W  #255,D1
.c_emit:
                MOVE.W  D1,D0
                LSL.W   #8,D0
                OR.W    D1,D0
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                BSR     WaitUlDone
                ADDQ.W  #1,D2
                CMPI.W  #160,D2
                BLT     .cq
                ADDQ.W  #1,D5
                CMPI.W  #720,D5
                BLT     .cy
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; UploadFB_RGB565: 1280x720 RGB565 (2560 B/line = 320 Qwords/line, 4 px/Qword)
;   2px white outer frame + smooth 16-bit R(x) x G(y) x B(x^y) TrueColor gradient!
; ------------------------------------------------------------------------------
UploadFB_RGB565:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  #FB_RGB565_ADDR,D6
                BSR     SetUlAddr
                MOVEQ   #0,D5                   ; y = 0..719
.ry:
                ; Precompute G6 = (y * 63 / 720) ~ (y >> 4) + (y >> 5) clamped 0..63
                MOVE.W  D5,D7
                LSR.W   #4,D7                   ; 0..44
                MOVE.W  D5,D0
                LSR.W   #5,D0                   ; 0..22
                ADD.W   D0,D7
                CMPI.W  #63,D7
                BLE.S   .rg_ok
                MOVEQ   #63,D7
.rg_ok:         LSL.W   #5,D7                   ; G6 in bits [10:5]

                MOVEQ   #0,D2                   ; q = 0..319 (4 px each = 1280 px)
.rq:
                CMPI.W  #2,D5
                BLT.S   .r_white
                CMPI.W  #718,D5
                BGE.S   .r_white
                TST.W   D2
                BEQ.S   .r_white
                CMPI.W  #319,D2
                BEQ.S   .r_white
                ; R5 = q / 10 ~ (q >> 3) - (q >> 5) (0..30)
                MOVE.W  D2,D0
                LSR.W   #3,D0
                MOVE.W  D2,D1
                LSR.W   #5,D1
                SUB.W   D1,D0
                CMPI.W  #31,D0
                BLE.S   .rr_ok
                MOVEQ   #31,D0
.rr_ok:         LSL.W   #8,D0
                LSL.W   #3,D0                   ; R5 in bits [15:11]
                ; B5 = ((319 - q) >> 4) + ((719 - y) >> 6) clamped 0..31
                MOVE.W  #319,D1
                SUB.W   D2,D1
                LSR.W   #4,D1                   ; 0..19
                MOVE.W  #719,D3
                SUB.W   D5,D3
                LSR.W   #6,D3                   ; 0..11
                ADD.W   D3,D1
                CMPI.W  #31,D1
                BLE.S   .rb_ok
                MOVEQ   #31,D1
.rb_ok:         OR.W    D7,D0
                OR.W    D1,D0
                BRA.S   .r_emit
.r_white:       MOVE.W  #$FFFF,D0
.r_emit:
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                MOVE.W  D0,SPR_UL_DATA
                BSR     WaitUlDone
                ADDQ.W  #1,D2
                CMPI.W  #320,D2
                BLT     .rq
                ADDQ.W  #1,D5
                CMPI.W  #720,D5
                BLT     .ry
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; UploadFB_ARGB32: 1280x720 ARGB32 (5120 B/line = 640 Qwords/line, 2 px/Qword)
;   2px bright gold outer frame + smooth 24-bit RGB888 gradient + A=0 center hole!
; ------------------------------------------------------------------------------
UploadFB_ARGB32:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  #FB_ARGB32_ADDR,D6
                BSR     SetUlAddr
                MOVEQ   #0,D5                   ; y = 0..719
.ay:
                ; G8 = (y >> 2) + (y >> 4) (0..224)
                MOVE.W  D5,D7
                LSR.W   #2,D7
                MOVE.W  D5,D0
                LSR.W   #4,D0
                ADD.W   D0,D7
                LSL.W   #8,D7                   ; G8 in high byte of low word

                MOVEQ   #0,D2                   ; q = 0..639 (2 px each = 1280 px)
.aq:
                CMPI.W  #2,D5
                BLT.S   .a_gold
                CMPI.W  #718,D5
                BGE.S   .a_gold
                TST.W   D2
                BEQ.S   .a_gold
                CMPI.W  #639,D2
                BEQ.S   .a_gold
                ; Center A=0 transparent window (q in [224..415], y in [220..499])
                CMPI.W  #220,D5
                BLT.S   .a_grad
                CMPI.W  #500,D5
                BGE.S   .a_grad
                CMPI.W  #224,D2
                BLT.S   .a_grad
                CMPI.W  #416,D2
                BGE.S   .a_grad
                ; Transparent ARGB32 (A=00)
                MOVE.W  #$0000,D0
                MOVE.W  #$0000,D1
                BRA.S   .a_emit
.a_gold:
                MOVE.W  #$FFFF,D0               ; A=FF, R=FF
                MOVE.W  #$D820,D1               ; G=D8, B=20
                BRA.S   .a_emit
.a_grad:
                ; R8 = (q >> 2) + (q >> 3) (0..239), B8 = 255 - R8
                MOVE.W  D2,D0
                LSR.W   #2,D0
                MOVE.W  D2,D1
                LSR.W   #3,D1
                ADD.W   D1,D0
                CMPI.W  #255,D0
                BLE.S   .ar_ok
                MOVE.W  #255,D0
.ar_ok:         MOVE.W  #255,D1
                SUB.W   D0,D1                   ; B8 = 255 - R8
                OR.W    D7,D1                   ; {G8, B8}
                ORI.W   #$FF00,D0               ; {A=FF, R8}
.a_emit:
                MOVE.W  D0,SPR_UL_DATA          ; px0: {A, R}
                MOVE.W  D1,SPR_UL_DATA          ; px0: {G, B}
                MOVE.W  D0,SPR_UL_DATA          ; px1: {A, R}
                MOVE.W  D1,SPR_UL_DATA          ; px1: {G, B}
                BSR     WaitUlDone
                ADDQ.W  #1,D2
                CMPI.W  #640,D2
                BLT     .aq
                ADDQ.W  #1,D5
                CMPI.W  #720,D5
                BLT     .ay
                MOVEM.L (SP)+,D2-D7
                RTS

; ------------------------------------------------------------------------------
; Helpers
; ------------------------------------------------------------------------------
WaitVBlank720p:
.w0:            MOVE.W  DDR3_GFX_STAT,D0
                BTST    #0,D0
                BNE.S   .w0
.w1:            MOVE.W  DDR3_GFX_STAT,D0
                BTST    #0,D0
                BEQ.S   .w1
                RTS

SetUlAddr:
                TST.W   SPR_UL_ADDR
                MOVE.L  D6,D0
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR
                RTS

WaitUlDone:
                MOVE.W  #4095,D4
.wp:            MOVE.W  SPR_UL_DATA,D0
                BTST    #1,D0
                BNE.S   .wn
                BTST    #2,D0
                BNE.S   .wd
.wn:            DBF     D4,.wp
.wd:            RTS

UploadBoxSprite96x64:
                MOVEM.L D2-D7,-(SP)
                MOVE.L  D0,D6
                MOVE.W  D1,D7
                BSR     SetUlAddr
                MOVEQ   #0,D5
.ylp:           MOVEQ   #0,D2
.qlp:           MOVEQ   #0,D3
.wlp:           MOVE.W  D2,D0
                LSL.W   #3,D0
                ADD.W   D3,D0
                ADD.W   D3,D0
                CMPI.W  #2,D5
                BLT.S   .bdr
                CMPI.W  #62,D5
                BGE.S   .bdr
                CMPI.W  #2,D0
                BLT.S   .bdr
                CMPI.W  #94,D0
                BGE.S   .bdr
                MOVE.W  D0,D1
                ADD.W   D5,D1
                BTST    #4,D1
                BNE.S   .fill
                MOVEQ   #15,D1
                BRA.S   .pack
.fill:          MOVE.W  D7,D1
                BRA.S   .pack
.bdr:           MOVEQ   #13,D1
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

CurFbMode:      DC.W    1
Hz60Bit:        DC.W    $0010
BufToggle:      DC.W    0
BgPhase:        DC.W    0
ColorCycle:     DC.W    1
RmbLock:        DC.W    0
KeyLock:        DC.W    0

                END
