; ==============================================================================
; NanoMig 85.59MHz Sprite Engine - 1..128 Sprites/Row Step-Test (up to 4096)
; Steps automatically every 3s (150 frames @ 50Hz):
;   Step 0..7: 1, 2, 4, 8, 16, 32, 64, 128 sprites per row (x 32 rows = 32..4096)
;   X positions distributed evenly across 0..635
; Controls: RMB = Next step immediately, LMB = Exit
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
CIAAPRA         EQU $BFE001

; exec.library
_LVOOpenLibrary  EQU -408
_LVOCloseLibrary EQU -414

; intuition.library
_LVOOpenScreen   EQU -198
_LVOCloseScreen  EQU -66

; graphics.library
_LVOSetRGB4      EQU -288

sc_ViewPort      EQU 44

NUM_ROWS         EQU 32
MAX_COLS         EQU 128
MAX_SPRITES      EQU 4096
STEP_FRAMES      EQU 150                ; 3 seconds @ 50Hz PAL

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

                ; Open 640x256 PAL Hires Non-Laced Screen (2 colors, dark blue bg)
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
                MOVEQ   #1,D2
                MOVEQ   #4,D3
                JSR     _LVOSetRGB4(A6)

                ; Upload 256-entry CLUT8 palette to Sprite Engine
                MOVE.W  #0,SPR_PAL_ADDR
                LEA     SprPalette,A0
                MOVE.W  #255,D7
.pal_loop:
                MOVE.W  (A0)+,SPR_PAL_DATA_H
                MOVE.W  (A0)+,SPR_PAL_DATA_L
                DBF     D7,.pal_loop

                ; Align pattern buffer (16x64B) & descriptor lists to 32-byte (256-bit) boundary
                LEA     PatBufRaw,A0
                MOVE.L  A0,D0
                ADD.L   #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,A1                   ; A1 = 32-byte aligned PatBuf
                LEA     Pat00,A0
                MOVE.W  #255,D7                 ; 256 longs = 1024 bytes (16 * 64B)
.copy_pats:
                MOVE.L  (A0)+,(A1)+
                DBF     D7,.copy_pats

                LEA     PatPtrTable,A0
                MOVEQ   #15,D7
.fill_ptrs:
                MOVE.L  D0,(A0)+
                ADDI.L  #64,D0
                DBF     D7,.fill_ptrs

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

                ; Build Step 0 (1 sprite/row) in DescPtrA and enable engine
                MOVEQ   #0,D5                   ; D5 = step_idx (0..7)
                MOVE.L  DescPtrA,A0
                MOVE.W  D5,D0
                BSR     BuildStepDescList

                MOVE.L  DescPtrA,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL         ; engine_en = 1, y_sorted_en = 1 (bit 3)

                MOVEQ   #0,D4                   ; D4 = cur_buf (0=A, 1=B)
                MOVE.W  #STEP_FRAMES,HoldTick

.main_loop:
                BSR     WaitVBlank

                ; LMB exit?
                BTST    #6,CIAAPRA
                BEQ     .exit_loop

                ; RMB immediate next step?
                BTST    #2,POTGOR
                BNE.S   .no_rmb
                BSR     WaitRmbRelease
                BRA.S   .next_step
.no_rmb:
                SUBQ.W  #1,HoldTick
                BNE.S   .main_loop

.next_step:
                MOVE.W  #STEP_FRAMES,HoldTick
                ADDQ.W  #1,D5
                ANDI.W  #7,D5                   ; wrap 0..7 (1,2,4,8,16,32,64,128)

                ; Select backbuffer
                TST.W   D4
                BNE.S   .use_a
                MOVE.L  DescPtrB,A0
                BRA.S   .buf_ok
.use_a:
                MOVE.L  DescPtrA,A0
.buf_ok:
                MOVE.L  A0,A3
                MOVE.W  D5,D0
                BSR     BuildStepDescList

                BSR     WaitVBlank
                MOVE.L  A3,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO

                EORI.W  #1,D4
                BRA.S   .main_loop

.exit_loop:
                MOVE.W  #0,SPR_CTRL

.cleanup:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .no_scr
                MOVE.L  IntBase,A6
                MOVE.L  D0,A0
                JSR     _LVOCloseScreen(A6)
.no_scr:
                MOVE.L  GfxBase,D0
                BEQ.S   .no_gfx
                MOVE.L  4.W,A6
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.no_gfx:
                MOVE.L  IntBase,D0
                BEQ.S   .no_int
                MOVE.L  4.W,A6
                MOVE.L  D0,A1
                JSR     _LVOCloseLibrary(A6)
.no_int:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ------------------------------------------------------------------------------
; BuildStepDescList(A0 = dest, D0.W = step_idx 0..7)
; Writes 32 rows * CountTable[step_idx] Y-sorted 8x8 CLUT8 descriptors + 16B sentinel
; ------------------------------------------------------------------------------
BuildStepDescList:
                MOVEM.L D2-D7/A1-A2,-(SP)
                LEA     PatPtrTable,A1

                ADD.W   D0,D0                   ; word offset
                LEA     CountTable,A2
                MOVE.W  0(A2,D0.W),D7           ; D7 = cols_per_row (1..128)
                LEA     StepTable,A2
                MOVE.W  0(A2,D0.W),D6           ; D6 = x_step (640,320,160,80,40,20,10,5)
                LEA     OffsetTable,A2
                MOVE.W  0(A2,D0.W),D1           ; D1 = x_offset (316,156,76,36,16,6,1,0)

                MOVEQ   #0,D2                   ; D2 = row (0..31)
.row_loop:
                MOVE.W  D2,D4
                LSL.W   #3,D4
                ADDI.W  #44,D4                  ; D4 = y_pos = 44 + row * 8 (PAL vpos)
                MOVEQ   #0,D3                   ; D3 = col (0..D7-1)
.col_loop:
                ; x_pos = col * x_step + x_offset
                MOVE.W  D3,D5
                MULU.W  D6,D5
                ADD.W   D1,D5

                ; Pattern index = ((row + col) & 15) * 4
                MOVE.W  D2,D0
                ADD.W   D3,D0
                ANDI.W  #15,D0
                LSL.W   #2,D0

                MOVE.W  D4,(A0)+                ; +$00: y_pos
                MOVE.W  D5,(A0)+                ; +$02: x_pos
                MOVE.L  0(A1,D0.W),(A0)+        ; +$04: data_ptr
                MOVE.W  #8,(A0)+                ; +$08: height = 8
                MOVE.B  #1,(A0)+                ; +$0A: width = 1 word (8 px)
                MOVE.B  #7,(A0)+                ; +$0B: format = 7 (CLUT8)
                MOVE.B  #$C0,(A0)+              ; +$0C: prio = $C0
                MOVE.B  #$FF,(A0)+              ; +$0D: alpha = $FF
                MOVE.W  #0,(A0)+                ; +$0E: ctrl = 1x scale

                ADDQ.W  #1,D3
                CMP.W   D7,D3
                BLT.S   .col_loop

                ADDQ.W  #1,D2
                CMPI.W  #NUM_ROWS,D2
                BLT.S   .row_loop

                ; 16-byte terminator (height = 0)
                CLR.L   (A0)+
                CLR.L   (A0)+
                CLR.L   (A0)+
                CLR.L   (A0)+

                MOVEM.L (SP)+,D2-D7/A1-A2
                RTS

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
DescPtrA:       DC.L    0
DescPtrB:       DC.L    0
HoldTick:       DC.W    STEP_FRAMES

CountTable:     DC.W    1,2,4,8,16,32,64,128
StepTable:      DC.W    1280,640,320,160,80,40,20,10
OffsetTable:    DC.W    812,492,332,252,212,192,182,180

NewScreenDef:
                DC.W    0,0,640,256,1           ; 640x256, 2 colors (non-laced)
                DC.B    0,1
                DC.W    $8000                   ; V_HIRES
                DC.W    $010F                   ; CUSTOMSCREEN | SCREENQUIET
                DC.L    0,0,0,0

; ==============================================================================
                SECTION ChipData,DATA_C

                CNOP    0,32
SprPalette:     INCBIN  "bins/palette.bin"

                CNOP    0,32
Pat00:          INCBIN  "bins/pat_00.bin"
                CNOP    0,32
Pat01:          INCBIN  "bins/pat_01.bin"
                CNOP    0,32
Pat02:          INCBIN  "bins/pat_02.bin"
                CNOP    0,32
Pat03:          INCBIN  "bins/pat_03.bin"
                CNOP    0,32
Pat04:          INCBIN  "bins/pat_04.bin"
                CNOP    0,32
Pat05:          INCBIN  "bins/pat_05.bin"
                CNOP    0,32
Pat06:          INCBIN  "bins/pat_06.bin"
                CNOP    0,32
Pat07:          INCBIN  "bins/pat_07.bin"
                CNOP    0,32
Pat08:          INCBIN  "bins/pat_08.bin"
                CNOP    0,32
Pat09:          INCBIN  "bins/pat_09.bin"
                CNOP    0,32
Pat10:          INCBIN  "bins/pat_10.bin"
                CNOP    0,32
Pat11:          INCBIN  "bins/pat_11.bin"
                CNOP    0,32
Pat12:          INCBIN  "bins/pat_12.bin"
                CNOP    0,32
Pat13:          INCBIN  "bins/pat_13.bin"
                CNOP    0,32
Pat14:          INCBIN  "bins/pat_14.bin"
                CNOP    0,32
Pat15:          INCBIN  "bins/pat_15.bin"

PatPtrTable:
                DC.L    Pat00,Pat01,Pat02,Pat03,Pat04,Pat05,Pat06,Pat07
                DC.L    Pat08,Pat09,Pat10,Pat11,Pat12,Pat13,Pat14,Pat15

                SECTION ChipBss,BSS_C

PatBufRaw:      DS.B    16*64+32
DescListARaw:   DS.B    (MAX_SPRITES+1)*16+32
DescListBRaw:   DS.B    (MAX_SPRITES+1)*16+32
