; ==============================================================================
; NanoMig 85.59MHz Sprite Engine v2 - Smooth 32-Step Mipmap Road Zoom Demo
; - 640x256 PAL Hires non-interlaced AmigaOS screen
; - Background: 4-phase animated perspective road (ID 22: HAM_32BIT_85865, 2x X-scale)
; - Foreground: 10 x Pine Trees & Road Signs (ID 33: HAM_Alpha_3_6464)
;               combining 4 mipmap sizes (80, 96, 112, 128) x 8 X/Y_SCALE stages
;               (1/32 -> 1/16 -> 1/8 -> 1/4 -> 1/2 -> 1x -> 2x -> 4x) = 32 steps!
; - SPR_CTRL = $0009 (engine_en=1, y_sorted_en=1), CPU Y-sorted double buffer
; - Endless loop; Exit on RMB or ESC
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
CIAA_SDR        EQU $BFEC01

; exec.library
_LVOAllocMem     EQU -198
_LVOFreeMem      EQU -210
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

sc_ViewPort      EQU 44
sc_RastPort      EQU 84

NUM_OBJS         EQU 10
TOTAL_SPRITES    EQU 12                 ; 2 BG halves + 10 roadside objects
OVERVIEW_COUNT   EQU 21                 ; 3x (1/32..1/2) + 3x 1x + 3x 2x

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

                ; Open 640x256 PAL Hires non-interlace screen (4 colors)
                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup

                ; Set 4-color screen palette
                MOVE.L  D0,A2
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
                MOVEQ   #4,D1
                MOVEQ   #13,D2
                MOVEQ   #15,D3
                JSR     _LVOSetRGB4(A6)

                LEA     sc_ViewPort(A2),A0
                MOVEQ   #3,D0
                MOVEQ   #15,D1
                MOVEQ   #8,D2
                MOVEQ   #2,D3
                JSR     _LVOSetRGB4(A6)

                ; Draw cyan header on top bar (y=0..15)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtHeader,A0
                MOVEQ   #TxtHeaderEnd-TxtHeader,D0
                JSR     _LVOText(A6)

                ; Allocate 32-byte aligned Chip-RAM for all sprites + descriptor buffers
                MOVE.L  4.W,A6
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)+32,D0
                MOVE.L  #$10001,D1              ; MEMF_ANY | MEMF_CLEAR (Fast-RAM preferred)
                JSR     _LVOAllocMem(A6)
                MOVE.L  D0,RawChipPtr
                BEQ     .cleanup
                ADDI.L  #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,ChipBase

                ; Copy SpriteBlobStart..SpriteBlobEnd to 32-byte-aligned ChipBase
                LEA     SpriteBlobStart,A0
                LEA     SpriteBlobEnd,A3
                MOVE.L  D0,A1
                MOVE.L  D0,D2
                SUB.L   A0,D2                   ; D2 = RelocOff
.copy_blob:
                MOVE.L  (A0)+,(A1)+
                CMP.L   A3,A0
                BLO.S   .copy_blob

                ; Relocate RoadPhasePtrs and 3 MipPtr tables (3 x 3 = 9 longs) by RelocOff
                LEA     RoadPhasePtrs,A0
                MOVEQ   #4-1,D1
.reloc_road:
                ADD.L   D2,(A0)+
                DBF     D1,.reloc_road

                LEA     TreeMipPtrs,A0
                MOVEQ   #9-1,D1
.reloc_mips:
                ADD.L   D2,(A0)+
                DBF     D1,.reloc_mips

                MOVE.L  #DescBufA,D0
                ADD.L   D2,D0
                MOVE.L  D0,DescPtrA
                MOVE.L  #DescBufB,D0
                ADD.L   D2,D0
                MOVE.L  D0,DescPtrB

                ; Relocate OverviewTable pointers (21 entries x 16B, ptr at +4)
                LEA     OverviewTable,A0
                MOVEQ   #OVERVIEW_COUNT-1,D1
.reloc_ov:
                ADD.L   D2,4(A0)
                LEA     16(A0),A0
                DBF     D1,.reloc_ov

                ; Draw Start Screen (Overview of all trees & signs in all sizes)
                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtOvHeader,A0
                MOVEQ   #TxtOvHeaderEnd-TxtOvHeader,D0
                JSR     _LVOText(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #1,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #24,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtOvSub,A0
                MOVEQ   #TxtOvSubEnd-TxtOvSub,D0
                JSR     _LVOText(A6)

                ; Upload 256-entry sprite palette
                LEA     PaletteData,A0
                MOVEQ   #0,D1
                MOVE.W  #256-1,D7
.pal_loop:
                MOVE.W  D1,SPR_PAL_ADDR
                MOVE.L  (A0)+,D0
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_H
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_L
                ADDQ.W  #1,D1
                DBF     D7,.pal_loop

                ; Copy OverviewTable (21 sprites + sentinel) into DescPtrA & enable
                LEA     OverviewTable,A0
                MOVE.L  DescPtrA,A1
                MOVE.W  #((OVERVIEW_COUNT+1)*4)-1,D7
.copy_ov:
                MOVE.L  (A0)+,(A1)+
                DBF     D7,.copy_ov

                MOVE.L  DescPtrA,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL

                CLR.L   FrameCnt
.ov_wait:
                BSR     WaitField
                ADDQ.L  #1,FrameCnt
                BTST    #2,POTGOR               ; RMB = Exit
                BEQ     .done_demo
                BTST    #6,$BFE001              ; LMB = Start Drive
                BEQ.S   .start_drive

                MOVE.L  FrameCnt,D0
                CMPI.L  #10,D0
                BLT.S   .ov_wait
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$45,D0                 ; ESC = Exit
                BEQ     .done_demo
                CMPI.B  #$40,D0                 ; SPACE = Start Drive
                BEQ.S   .start_drive
                CMPI.B  #$44,D0                 ; RETURN = Start Drive
                BEQ.S   .start_drive
                BRA.S   .ov_wait

.start_drive:
.w_lmb_rel:
                BTST    #6,$BFE001
                BEQ.S   .w_lmb_rel

                MOVE.W  #0,SPR_CTRL
                BSR     WaitField

                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.L  #639,D2
                MOVE.L  #255,D3
                JSR     _LVORectFill(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtHeader,A0
                MOVEQ   #TxtHeaderEnd-TxtHeader,D0
                JSR     _LVOText(A6)

                ; Clear counters
                CLR.L   FrameCnt
                CLR.W   BufToggle

; ------------------------------------------------------------------------------
; Main Endless Loop (50 Hz PAL)
; ------------------------------------------------------------------------------
.main_loop:
                ; Select inactive descriptor buffer (DescBufA or DescBufB)
                TST.W   BufToggle
                BNE.S   .use_buf_b
                MOVE.L  DescPtrA,A5
                BRA.S   .buf_ready
.use_buf_b:
                MOVE.L  DescPtrB,A5
.buf_ready:
                MOVE.L  A5,A4                   ; A4 = write cursor

                ; 1) Pick animated road BG pointer (4 phases, advance every 2 fields)
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #3,D0
                LSL.W   #2,D0
                LEA     RoadPhasePtrs,A0
                MOVE.L  (A0,D0.W),D4            ; D4 = road_bg_X ptr

                ; Descriptor 0: Left Road Half (320x256 @ 2x X-scale -> x=0..319, y=0..255)
                MOVE.W  #44,(A4)+               ; +0 vpos (y_screen = 0)
                MOVE.W  #180,(A4)+              ; +2 hpos
                MOVE.L  D4,(A4)+                ; +4 data_ptr
                MOVE.W  #256,(A4)+              ; +8 height
                MOVE.B  #32,(A4)+               ; +10 width (32 * 10 = 320 px)
                MOVE.B  #22,(A4)+               ; +11 fmt = 22 (HAM_32BIT_85865)
                MOVE.B  #$40,(A4)+              ; +12 prio = $40 (BG)
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  #$0001,(A4)+            ; +14 ctrl = 2x X-scale

                ; Descriptor 1: Right Road Half (H_FLIP @ hpos=820 -> x=320..639)
                MOVE.W  #44,(A4)+               ; +0 vpos
                MOVE.W  #820,(A4)+              ; +2 hpos
                MOVE.L  D4,(A4)+                ; +4 data_ptr
                MOVE.W  #256,(A4)+              ; +8 height
                MOVE.B  #32,(A4)+               ; +10 width
                MOVE.B  #22,(A4)+               ; +11 fmt = 22
                MOVE.B  #$40,(A4)+              ; +12 prio = $40
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  #$0041,(A4)+            ; +14 ctrl = 2x X-scale + H_FLIP

                ; 2) Build 10 roadside objects (80/96/112/128 mipmaps) & advance t
                LEA     ObjTable,A2
                LEA     PerspTableSmooth,A3
                MOVE.W  #NUM_OBJS-1,D7
.obj_loop:
                MOVEQ   #0,D0
                MOVE.W  (A2),D0                 ; D0 = t (0..255)
                MOVE.W  D0,D1
                LSL.W   #4,D1                   ; * 16 bytes per PerspTableSmooth entry
                LEA     (A3,D1.W),A1

                MOVE.W  (A1)+,D2                ; +0.W vpos (int16)
                MOVE.W  (A1)+,D3                ; +2.W x_off_ticks
                MOVE.W  (A1)+,D4                ; +4.W half_w_ticks
                MOVE.W  (A1)+,D5                ; +6.W ctrl_word
                ; A1 now points to +8.W src_height, +10.B src_width_b, +11.B size_idx

                ; Compute hpos from screen center (820) and side (0=Left, 1=Right)
                MOVE.W  #820,D6
                TST.W   2(A2)
                BNE.S   .side_right
                SUB.W   D3,D6                   ; center - x_off
                BRA.S   .center_done
.side_right:
                ADD.W   D3,D6                   ; center + x_off
.center_done:
                SUB.W   D4,D6                   ; hpos = obj_center - half_w_ticks

                ; Lookup mipmap data_ptr from size_idx (0..3)
                MOVE.L  4(A2),A0                ; A0 = mip_table_ptr
                MOVEQ   #0,D1                   ; clear before MOVE.B
                MOVE.B  3(A1),D1                ; +11.B size_idx (0..3)
                LSL.W   #2,D1                   ; * 4 bytes

                ; Write 16-byte descriptor
                MOVE.W  D2,(A4)+                ; +0 vpos
                MOVE.W  D6,(A4)+                ; +2 hpos
                MOVE.L  (A0,D1.W),(A4)+         ; +4 data_ptr (selected mipmap)
                MOVE.W  (A1)+,(A4)+             ; +8 height (80, 96, 112, 128)
                MOVE.B  (A1)+,(A4)+             ; +10 width_b (10, 12, 14, 16)
                MOVE.B  #33,(A4)+               ; +11 fmt = 33 (HAM_Alpha_3_6464)
                MOVE.B  #$C0,(A4)+              ; +12 prio = $C0 (FG)
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  D5,(A4)+                ; +14 ctrl

                ; Advance object t by 3 per field (fast, synced with road)
                ADDQ.W  #3,D0
                ANDI.W  #$00FF,D0
                MOVE.W  D0,(A2)

                ADDQ.L  #8,A2                   ; Next ObjTable entry
                DBF     D7,.obj_loop

                ; Write sentinel (height = 0) at end of list
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+

                ; 3) Bubble-sort the 12 descriptors ascending by signed vpos (+0.W)
                MOVE.W  #TOTAL_SPRITES-2,D7
.sort_outer:
                MOVE.L  A5,A0
                MOVE.W  D7,D6
                MOVEQ   #0,D5                   ; swapped flag
.sort_inner:
                MOVE.W  0(A0),D0
                MOVE.W  16(A0),D1
                CMP.W   D1,D0                   ; if d[i].vpos <= d[i+1].vpos, ok
                BLE.S   .no_swap

                MOVE.L  0(A0),D2
                MOVE.L  16(A0),0(A0)
                MOVE.L  D2,16(A0)

                MOVE.L  4(A0),D2
                MOVE.L  20(A0),4(A0)
                MOVE.L  D2,20(A0)

                MOVE.L  8(A0),D2
                MOVE.L  24(A0),8(A0)
                MOVE.L  D2,24(A0)

                MOVE.L  12(A0),D2
                MOVE.L  28(A0),12(A0)
                MOVE.L  D2,28(A0)

                MOVEQ   #1,D5
.no_swap:
                LEA     16(A0),A0
                DBF     D6,.sort_inner
                TST.W   D5
                BEQ.S   .sort_done
                DBF     D7,.sort_outer
.sort_done:

                ; 4) Publish sorted list to Sprite Engine (atomic VBlank swap)
                MOVE.L  A5,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL         ; engine_en=1 | y_sorted_en=1

                ; Toggle buffer and increment frame counter
                EORI.W  #1,BufToggle
                ADDQ.L  #1,FrameCnt

                ; Wait for next PAL field
                BSR     WaitField

                ; Check RMB exit
                BTST    #2,POTGOR
                BEQ.S   .done_demo

                ; Check ESC exit (after 10-frame startup grace)
                MOVE.L  FrameCnt,D0
                CMPI.L  #10,D0
                BLT     .main_loop

                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$45,D0                 ; Amiga rawkey $45 = ESC (down)
                BEQ.S   .done_demo

                BRA     .main_loop

; ------------------------------------------------------------------------------
; Clean Shutdown
; ------------------------------------------------------------------------------
.done_demo:
                MOVE.W  #0,SPR_CTRL
                BSR     WaitField
.cleanup:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .no_scr
                MOVE.L  D0,A0
                MOVE.L  IntBase,A6
                JSR     _LVOCloseScreen(A6)
.no_scr:
                MOVE.L  RawChipPtr,D0
                BEQ.S   .no_chip
                MOVE.L  D0,A1
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)+32,D0
                MOVE.L  4.W,A6
                JSR     _LVOFreeMem(A6)
.no_chip:
                MOVE.L  GfxBase,D0
                BEQ.S   .no_gfx
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.no_gfx:
                MOVE.L  IntBase,D0
                BEQ.S   .no_int
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.no_int:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; Wait for one PAL field (vpos entering 16..23)
WaitField:
.wf_out:
                MOVE.L  VPOSR,D0
                LSR.L   #8,D0
                ANDI.W  #$01FF,D0
                CMPI.W  #16,D0
                BLT.S   .wf_in
                CMPI.W  #24,D0
                BLT.S   .wf_out
.wf_in:
                MOVE.L  VPOSR,D0
                LSR.L   #8,D0
                ANDI.W  #$01FF,D0
                CMPI.W  #16,D0
                BLT.S   .wf_in
                CMPI.W  #24,D0
                BGE.S   .wf_in
                RTS

; ==============================================================================
                SECTION Data,DATA
; ==============================================================================

IntName:        DC.B    "intuition.library",0
GfxName:        DC.B    "graphics.library",0
TxtOvHeader:    DC.B    "Road Zoom Smooth (ID33): All Sizes [LMB/SPACE=Drive] [RMB/ESC]"
TxtOvHeaderEnd:
TxtOvSub:       DC.B    "1/32..1/2 (64/96)  1x (128x128)        2x (256x256)"
TxtOvSubEnd:
TxtHeader:      DC.B    "NanoMig Road Zoom Smooth (ID33): 64/96/128 x 1/32..2x [RMB/ESC]"
TxtHeaderEnd:
                EVEN

IntBase:        DC.L    0
GfxBase:        DC.L    0
ScreenPtr:      DC.L    0
RawChipPtr:     DC.L    0
ChipBase:       DC.L    0
DescPtrA:       DC.L    0
DescPtrB:       DC.L    0
FrameCnt:       DC.L    0
BufToggle:      DC.W    0

NewScreenDef:
                DC.W    0,0,640,256,2           ; Left, Top, Width, Height, Depth=2
                DC.B    0,1
                DC.W    $8000                   ; V_HIRES (non-interlaced)
                DC.W    $010F                   ; CUSTOMSCREEN | SCREENQUIET
                DC.L    0,0,0,0

RoadPhasePtrs:
                DC.L    SprRoad0,SprRoad1,SprRoad2,SprRoad3

TreeMipPtrs:    DC.L    SprTree64,SprTree96,SprTree128
WarnMipPtrs:    DC.L    SprWarn64,SprWarn96,SprWarn128
SpeedMipPtrs:   DC.L    SprSpeed64,SprSpeed96,SprSpeed128

; 10 roadside objects evenly spaced across t=0..255
; Each entry: t.w, side.w (0=Left, 1=Right), mip_table_ptr.l
ObjTable:
                DC.W    0,0
                DC.L    TreeMipPtrs
                DC.W    25,1
                DC.L    WarnMipPtrs
                DC.W    51,0
                DC.L    TreeMipPtrs
                DC.W    77,1
                DC.L    TreeMipPtrs
                DC.W    102,0
                DC.L    SpeedMipPtrs
                DC.W    128,1
                DC.L    TreeMipPtrs
                DC.W    154,0
                DC.L    TreeMipPtrs
                DC.W    179,1
                DC.L    WarnMipPtrs
                DC.W    205,0
                DC.L    TreeMipPtrs
                DC.W    230,1
                DC.L    SpeedMipPtrs

                EVEN
OverviewTable:
                ; 2x (vpos=44)
                DC.W    44,680
                DC.L    SprSpeed128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0709

                DC.W    44,940
                DC.L    SprTree128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0709

                DC.W    44,1200
                DC.L    SprWarn128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0709

                ; Tree 1x (vpos=66)
                DC.W    66,380
                DC.L    SprTree128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0600

                ; Tree 1/32..1/2 (64, 96 mipmaps)
                DC.W    78,196
                DC.L    SprTree64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $063F
                DC.W    78,210
                DC.L    SprTree64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $0636
                DC.W    78,228
                DC.L    SprTree64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $062D
                DC.W    78,254
                DC.L    SprTree96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $0624
                DC.W    78,296
                DC.L    SprTree96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $061B

                ; Speed 1x (vpos=115)
                DC.W    115,524
                DC.L    SprSpeed128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0600

                ; Warn 1/32..1/2 (64, 96 mipmaps)
                DC.W    148,196
                DC.L    SprWarn64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $063F
                DC.W    148,210
                DC.L    SprWarn64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $0636
                DC.W    148,228
                DC.L    SprWarn64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $062D
                DC.W    148,254
                DC.L    SprWarn96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $0624
                DC.W    148,296
                DC.L    SprWarn96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $061B

                ; Warn 1x (vpos=164)
                DC.W    164,380
                DC.L    SprWarn128
                DC.W    128
                DC.B    16,33,$C0,$FF
                DC.W    $0600

                ; Speed 1/32..1/2 (64, 96 mipmaps)
                DC.W    218,196
                DC.L    SprSpeed64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $063F
                DC.W    218,210
                DC.L    SprSpeed64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $0636
                DC.W    218,228
                DC.L    SprSpeed64
                DC.W    64
                DC.B    8,33,$C0,$FF
                DC.W    $062D
                DC.W    218,254
                DC.L    SprSpeed96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $0624
                DC.W    218,296
                DC.L    SprSpeed96
                DC.W    96
                DC.B    12,33,$C0,$FF
                DC.W    $061B

                ; Sentinel
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

PerspTableSmooth: INCBIN "bins/persp_table_smooth.bin"
PaletteData:      INCBIN "bins/palette.bin"

                CNOP    0,4
SpriteBlobStart:
DescBufA:       DS.B    (OVERVIEW_COUNT+3)*16
DescBufB:       DS.B    (OVERVIEW_COUNT+3)*16

SprRoad0:       INCBIN  "bins/road_bg_0.bin"
SprRoad1:       INCBIN  "bins/road_bg_1.bin"
SprRoad2:       INCBIN  "bins/road_bg_2.bin"
SprRoad3:       INCBIN  "bins/road_bg_3.bin"

SprTree64:      INCBIN  "bins/tree_64.bin"
SprTree96:      INCBIN  "bins/tree_96.bin"
SprTree128:     INCBIN  "bins/tree.bin"

SprWarn64:      INCBIN  "bins/sign_warn_64.bin"
SprWarn96:      INCBIN  "bins/sign_warn_96.bin"
SprWarn128:     INCBIN  "bins/sign_warn.bin"

SprSpeed64:     INCBIN  "bins/sign_speed_64.bin"
SprSpeed96:     INCBIN  "bins/sign_speed_96.bin"
SprSpeed128:    INCBIN  "bins/sign_speed.bin"
SpriteBlobEnd:

                END
