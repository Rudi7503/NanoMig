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


CUSTOM_BASE     EQU $DFF000
DMACON          EQU $096
AUDIO_EXT_BASE  EQU $DFF400
VOICE_STRIDE    EQU $20
AUD_PTRH        EQU $00
AUD_PTRL        EQU $02
AUD_LENH        EQU $04
AUD_LENL        EQU $06
AUD_VOL         EQU $08
AUD_PER         EQU $0A
AUD_CTRL        EQU $0C
AUD_BQ_B0       EQU $10
AUD_BQ_B1       EQU $12
AUD_BQ_B2       EQU $14
AUD_BQ_A1       EQU $16
AUD_BQ_A2       EQU $18
AUD_CMD         EQU $1A
AUD_DELAY       EQU $1C
SPR_STATUS      EQU $DFF82C
SPR_PERF_SPR    EQU $DFF82E
SPR_PERF_CYC    EQU $DFF830
MAX_SPRITES     EQU 128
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

                MOVE.L  #Saw64_16,D0
                ADD.L   D2,D0
                MOVE.L  D0,SawPtr
                MOVE.L  #Sine64_16,D0
                ADD.L   D2,D0
                MOVE.L  D0,SinePtr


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

                CLR.W   StressStage
                CLR.W   TabLock
                BSR     Init_Road_Audio
                BSR     Draw_Top_Bar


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
                ADDI.L  #4096,D4                ; Skip top 16 lines (y=0..15 status bar)

                ; Descriptor 0: Left Road Half (320x240 @ 2x X-scale -> x=0..319, y=16..255)
                MOVE.W  #60,(A4)+               ; +0 vpos (y_screen = 16)
                MOVE.W  #180,(A4)+              ; +2 hpos
                MOVE.L  D4,(A4)+                ; +4 data_ptr
                MOVE.W  #240,(A4)+              ; +8 height
                MOVE.B  #32,(A4)+               ; +10 width (32 * 10 = 320 px)
                MOVE.B  #22,(A4)+               ; +11 fmt = 22 (HAM_32BIT_85865)
                MOVE.B  #$40,(A4)+              ; +12 prio = $40 (BG)
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  #$0001,(A4)+            ; +14 ctrl = 2x X-scale

                ; Descriptor 1: Right Road Half (H_FLIP @ hpos=820 -> x=320..639, y=16..255)
                MOVE.W  #60,(A4)+               ; +0 vpos
                MOVE.W  #820,(A4)+              ; +2 hpos
                MOVE.L  D4,(A4)+                ; +4 data_ptr
                MOVE.W  #240,(A4)+              ; +8 height
                MOVE.B  #32,(A4)+               ; +10 width
                MOVE.B  #22,(A4)+               ; +11 fmt = 22
                MOVE.B  #$40,(A4)+              ; +12 prio = $40
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  #$0041,(A4)+            ; +14 ctrl = 2x X-scale + H_FLIP

                ; Update 32ch Audio Biquad LFO & live Top-Bar telemetry every 8 frames
                BSR     Update_Road_Audio
                MOVE.L  FrameCnt,D0
                ANDI.W  #7,D0
                BNE.S   .skip_hud
                BSR     Draw_Top_Bar
.skip_hud:

                ; 2) Stage 0: 10 full mipmap objects (12 spr)
                ;    Stage 1/2/3: 8/16/31 objects split into 4 x (64x16 = 1024B) Pattern-Cache tiles (34/66/126 spr)
                LEA     ObjTable,A2
                LEA     PerspTableSmooth,A3
                MOVEQ   #0,D0
                MOVE.W  StressStage,D0
                ANDI.W  #3,D0
                ADD.W   D0,D0
                LEA     StageObjCounts,A0
                MOVE.W  (A0,D0.W),D7            ; 10, 8, 16, 31 objects
                LEA     StageSprCounts,A0
                MOVE.W  (A0,D0.W),CurTotalSpr   ; 12, 34, 66, 126 total sprites
                SUBQ.W  #1,D7
.obj_loop:
                CMPA.L  #ObjTableEnd,A2
                BLO.S   .obj_ptr_ok
                LEA     ObjTable,A2
.obj_ptr_ok:
                MOVEQ   #0,D0
                MOVE.W  (A2),D0                 ; D0 = t (0..255)
                TST.W   StressStage
                BEQ.S   .t_ready
                MOVE.W  D7,D1
                MULU.W  #29,D1
                ADD.W   D1,D0
                ANDI.W  #$00FF,D0
.t_ready:
                MOVE.W  D0,D1
                LSL.W   #4,D1                   ; * 16 bytes per PerspTableSmooth entry
                LEA     (A3,D1.W),A1

                MOVE.W  (A1)+,D2                ; +0.W vpos (int16)
                MOVE.W  (A1)+,D3                ; +2.W x_off_ticks
                MOVE.W  (A1)+,D4                ; +4.W half_w_ticks
                MOVE.W  (A1)+,D5                ; +6.W ctrl_word

                ; Compute hpos from screen center (820) and side (0=Left, 1=Right)
                MOVE.W  #820,D6
                TST.W   2(A2)
                BNE.S   .side_right
                SUB.W   D3,D6
                BRA.S   .center_done
.side_right:
                ADD.W   D3,D6
.center_done:
                SUB.W   D4,D6

                MOVE.L  4(A2),A0                ; A0 = mip_table_ptr
                TST.W   StressStage
                BNE.S   .emit_cached_tiles

                ; Stage 0: Full mipmap descriptor
                MOVEQ   #0,D1
                MOVE.B  3(A1),D1                ; +11.B size_idx (0..3)
                LSL.W   #2,D1
                MOVE.W  D2,(A4)+                ; +0 vpos
                MOVE.W  D6,(A4)+                ; +2 hpos
                MOVE.L  (A0,D1.W),(A4)+         ; +4 data_ptr
                MOVE.W  (A1)+,(A4)+             ; +8 height
                MOVE.B  (A1)+,(A4)+             ; +10 width_b
                MOVE.B  #33,(A4)+               ; +11 fmt = 33
                MOVE.B  #$C0,(A4)+              ; +12 prio = $C0
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  D5,(A4)+                ; +14 ctrl
                BRA.S   .obj_next

.emit_cached_tiles:
                ; Split 64x64 sprite into 4 x (64x16 = 1024B) Pattern-Cache tiles!
                MOVE.L  (A0),D3                 ; D3 = base ptr to 64x64 sprite (slot 0)
                MOVE.W  D5,D1
                LSR.W   #3,D1
                ANDI.W  #7,D1
                ADD.W   D1,D1
                LEA     StripStepYTab,A0
                MOVE.W  (A0,D1.W),D4            ; D4 = screen Y step per 16-line strip

                MOVEQ   #3,D1                   ; 4 strips (16 lines x 8 words = 1024B each)
.strip_loop:
                MOVE.W  D2,(A4)+                ; +0 vpos
                MOVE.W  D6,(A4)+                ; +2 hpos
                MOVE.L  D3,(A4)+                ; +4 data_ptr
                MOVE.W  #16,(A4)+               ; +8 height = 16 (16*8 = 128 words <= 128!)
                MOVE.B  #8,(A4)+                ; +10 width_b = 8 (64 px)
                MOVE.B  #33,(A4)+               ; +11 fmt = 33
                MOVE.B  #$C0,(A4)+              ; +12 prio = $C0
                MOVE.B  #$FF,(A4)+              ; +13 alpha = $FF
                MOVE.W  D5,(A4)+                ; +14 ctrl
                ADD.W   D4,D2                   ; next strip vpos
                ADDI.L  #1024,D3                ; next strip data (+1024 bytes)
                DBF     D1,.strip_loop

.obj_next:
                ; Advance object t by 3 per field (only once per ObjTable entry)
                TST.W   StressStage
                BEQ.S   .adv_t
                CMPI.W  #NUM_OBJS,D7
                BGE.S   .skip_adv
.adv_t:
                ADDQ.W  #3,D0
                ANDI.W  #$00FF,D0
                MOVE.W  D0,(A2)
.skip_adv:
                ADDQ.L  #8,A2
                DBF     D7,.obj_loop

                ; Write sentinel (height = 0) at end of list
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+

                ; 3) Comb-sort CurTotalSpr descriptors ascending by signed vpos (+0.W)
                MOVE.W  CurTotalSpr,D4          ; D4 = gap
                MOVEQ   #1,D5                   ; D5 = swapped flag
.comb_outer:
                CMPI.W  #1,D4
                BEQ.S   .comb_gap_ready
                MULU.W  #10,D4
                DIVU.W  #13,D4
                TST.W   D4
                BNE.S   .comb_gap_ready
                MOVEQ   #1,D4
.comb_gap_ready:
                MOVEQ   #0,D5
                MOVE.W  CurTotalSpr,D6
                SUB.W   D4,D6
                SUBQ.W  #1,D6
                BLT.S   .sort_done
                MOVE.W  D4,D3
                LSL.W   #4,D3                   ; gap * 16 bytes
                MOVE.L  A5,A0
                LEA     (A5,D3.W),A1
.comb_inner:
                MOVE.W  (A0),D0
                MOVE.W  (A1),D1
                CMP.W   D1,D0
                BLE.S   .comb_no_swap

                MOVE.L  (A0),D2
                MOVE.L  (A1),(A0)
                MOVE.L  D2,(A1)

                MOVE.L  4(A0),D2
                MOVE.L  4(A1),4(A0)
                MOVE.L  D2,4(A1)

                MOVE.L  8(A0),D2
                MOVE.L  8(A1),8(A0)
                MOVE.L  D2,8(A1)

                MOVE.L  12(A0),D2
                MOVE.L  12(A1),12(A0)
                MOVE.L  D2,12(A1)

                MOVEQ   #1,D5
.comb_no_swap:
                LEA     16(A0),A0
                LEA     16(A1),A1
                DBF     D6,.comb_inner
                CMPI.W  #1,D4
                BNE.S   .comb_outer
                TST.W   D5
                BNE.S   .comb_outer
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
                CMPI.B  #$42,D0                 ; Amiga rawkey $42 = TAB (down)
                BNE.S   .tab_rel
                TST.W   TabLock
                BNE     .main_loop
                MOVE.W  #1,TabLock
                MOVE.W  StressStage,D1
                ADDQ.W  #1,D1
                ANDI.W  #3,D1
                MOVE.W  D1,StressStage
                BSR     Draw_Top_Bar
                BRA     .main_loop
.tab_rel:
                CLR.W   TabLock
                BRA     .main_loop

; ------------------------------------------------------------------------------
; Clean Shutdown
; ------------------------------------------------------------------------------
.done_demo:
                MOVE.W  #0,SPR_CTRL
                BSR     Silence_All_Voices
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


; ==============================================================================
; Top Status Bar Update (live hardware telemetry from $DFF82C..$DFF830)
; ==============================================================================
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

Draw_Top_Bar:
                MOVEM.L D2-D3/A2/A6,-(SP)
                MOVE.L  ScreenPtr,D0
                BEQ     .dtb_done

                ; Format live counters into StatusBuf
                LEA     StatusBuf+4,A0
                MOVE.W  CurTotalSpr,D0
                BSR.S   FmtDec3                 ; "SPR:xxx"

                LEA     StatusBuf+13,A0
                MOVE.W  SPR_PERF_SPR,D0
                ANDI.W  #$03FF,D0
                BSR.S   FmtDec3                 ; "MAX:xxx"

                LEA     StatusBuf+21,A0
                MOVE.W  SPR_PERF_CYC,D0
                BSR     FmtDec5                 ; "CYC:xxxxx"

                LEA     StatusBuf+31,A0
                MOVE.W  SPR_STATUS,D0
                LSR.W   #8,D0
                ANDI.W  #$00FF,D0
                BSR.S   FmtDec3                 ; "OVR:xxx"

                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6

                ; Clear top bar (0,0)-(639,15)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.L  #639,D2
                MOVEQ   #15,D3
                JSR     _LVORectFill(A6)

                ; Draw live telemetry string
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)

                LEA     StatusBuf,A0
                LEA     sc_RastPort(A2),A1
                MOVEQ   #StatusBufEnd-StatusBuf,D0
                JSR     _LVOText(A6)
.dtb_done:
                MOVEM.L (SP)+,D2-D3/A2/A6
                RTS

; ==============================================================================
; 32-Channel Hardware Audio Subroutines ($DFF400)
; ==============================================================================
Silence_All_Voices:
                LEA     AUDIO_EXT_BASE,A0
                MOVEQ   #31,D0
.sav_loop:
                MOVE.W  #$0002,AUD_CMD(A0)
                MOVE.W  #$0000,AUD_VOL(A0)
                MOVE.W  #$0000,AUD_CTRL(A0)
                MOVE.W  #$0000,AUD_DELAY(A0)
                LEA     VOICE_STRIDE(A0),A0
                DBF     D0,.sav_loop
                RTS

Init_Road_Audio:
                MOVE.W  #$000F,CUSTOM_BASE+DMACON ; Mute Paula DMA
                BSR     Silence_All_Voices
                LEA     AUDIO_EXT_BASE,A0
                LEA     VoiceInitTab,A1
                MOVEQ   #31,D7
.ira_loop:
                MOVE.W  (A1)+,D0                ; wave type: 0=Saw, 1=Sine
                TST.W   D0
                BNE.S   .use_sine
                MOVE.L  SawPtr,D1
                BRA.S   .set_ptr
.use_sine:
                MOVE.L  SinePtr,D1
.set_ptr:
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #128,AUD_LENL(A0)       ; 64 x 16-bit samples = 128 bytes
                MOVE.W  (A1)+,AUD_PER(A0)
                MOVE.W  (A1)+,AUD_VOL(A0)
                MOVE.W  (A1)+,AUD_CTRL(A0)
                MOVE.W  #0,AUD_DELAY(A0)
                MOVE.W  #$0001,AUD_CMD(A0)
                LEA     VOICE_STRIDE(A0),A0
                DBF     D7,.ira_loop
                RTS

Update_Road_Audio:
                ; Triangle LFO over AcidLP1 (64 steps) -> Stereo Biquad on Voices 0..7
                MOVE.L  FrameCnt,D0
                ANDI.W  #$007F,D0
                CMPI.W  #64,D0
                BLT.S   .lfo_ok
                MOVE.W  #127,D1
                SUB.W   D0,D1
                MOVE.W  D1,D0
.lfo_ok:
                MULU.W  #10,D0
                LEA     AcidLP1,A1
                LEA     (A1,D0.W),A1
                MOVE.W  (A1)+,D1                ; b0
                MOVE.W  (A1)+,D2                ; b1
                MOVE.W  (A1)+,D3                ; b2
                MOVE.W  (A1)+,D4                ; a1
                MOVE.W  (A1)+,D5                ; a2

                LEA     AUDIO_EXT_BASE,A0
                MOVEQ   #7,D7                   ; Voices 0..7
.bq_loop:
                MOVE.W  D1,AUD_BQ_B0(A0)
                MOVE.W  D2,AUD_BQ_B1(A0)
                MOVE.W  D3,AUD_BQ_B2(A0)
                MOVE.W  D4,AUD_BQ_A1(A0)
                MOVE.W  D5,AUD_BQ_A2(A0)
                LEA     VOICE_STRIDE(A0),A0
                DBF     D7,.bq_loop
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
TxtOvHeader:    DC.B    "Road + 32ch Audio: [LMB/SPACE=Drive] [TAB=12/34/66/126] [RMB/ESC]"
TxtOvHeaderEnd:
TxtOvSub:       DC.B    "1/32..1/2 (64/96)  1x (128x128)        2x (256x256)"
TxtOvSubEnd:
TxtHeader:      DC.B    "Sprites:  12 (Mipmap) | 32ch Audio | [TAB=Cache] [RMB/ESC]     "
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


SawPtr:         DC.L    0
SinePtr:        DC.L    0
StressStage:    DC.W    0
TabLock:        DC.W    0
CurTotalSpr:    DC.W    TOTAL_SPRITES

StageObjCounts: DC.W    10,8,16,31
StageSprCounts: DC.W    12,34,66,126
; Screen Y step for a 16-line strip per y_scale (ctrl[5:3] = 0..7)
StripStepYTab:  DC.W    16,32,64,8,4,2,1,1
StatusBuf:      DC.B    "SPR:012  MAX:000 CYC:00000 OVR:000  | 32ch Audio [TAB] [ESC]"
StatusBufEnd:
                EVEN

; 32 voices: wave(0=Saw,1=Sine), period, vol(L/R), ctrl
VoiceInitTab:
                ; Voices 0..7: Detuned Moog Bass/Engine Sawtooth (Biquad Stereo $0181)
                DC.W    0,3551,$1A10,$0181
                DC.W    0,3539,$101A,$0181
                DC.W    0,2986,$1812,$0181
                DC.W    0,2976,$1218,$0181
                DC.W    0,2370,$1610,$0181
                DC.W    0,2362,$1016,$0181
                DC.W    0,1776,$1414,$0181
                DC.W    0,7102,$1C1C,$0181
                ; Voices 8..15: Stereo Pad (Sine, $0001)
                DC.W    1,1493,$120C,$0001
                DC.W    1,1488,$0C12,$0001
                DC.W    1,1185,$100A,$0001
                DC.W    1,1181,$0A10,$0001
                DC.W    1,997,$0E08,$0001
                DC.W    1,994,$080E,$0001
                DC.W    1,747,$0C0C,$0001
                DC.W    1,1993,$1010,$0001
                ; Voices 16..23: 4x AM Shimmer Pairs (modulator $2001, carrier $0801)
                DC.W    1,36000,$0000,$2001
                DC.W    1,997,$120A,$0801
                DC.W    1,41000,$0000,$2001
                DC.W    1,1185,$0A12,$0801
                DC.W    1,31000,$0000,$2001
                DC.W    1,1493,$1010,$0801
                DC.W    1,47000,$0000,$2001
                DC.W    1,747,$0E0E,$0801
                ; Voices 24..31: Warm Sub & Harmonic Chorus (Saw/Sine $0001)
                DC.W    0,5320,$100C,$0001
                DC.W    0,5305,$0C10,$0001
                DC.W    1,2660,$0E0E,$0001
                DC.W    1,1776,$0C08,$0001
                DC.W    1,1771,$080C,$0001
                DC.W    1,1330,$0A0A,$0001
                DC.W    0,3986,$0E0A,$0001
                DC.W    0,3975,$0A0E,$0001

AcidLP1:
    DC.W    $0010,$0020,$0010,$8123,$3F1D
    DC.W    $0012,$0023,$0012,$8135,$3F12
    DC.W    $0013,$0027,$0013,$8147,$3F07
    DC.W    $0015,$002B,$0015,$815B,$3EFA
    DC.W    $0017,$002F,$0017,$8170,$3EEE
    DC.W    $001A,$0034,$001A,$8186,$3EE1
    DC.W    $001C,$0039,$001C,$819E,$3ED3
    DC.W    $001F,$003E,$001F,$81B8,$3EC4
    DC.W    $0022,$0044,$0022,$81D4,$3EB5
    DC.W    $0026,$004B,$0026,$81F1,$3EA5
    DC.W    $0029,$0053,$0029,$8211,$3E95
    DC.W    $002D,$005B,$002D,$8233,$3E83
    DC.W    $0032,$0064,$0032,$8257,$3E71
    DC.W    $0037,$006E,$0037,$827E,$3E5E
    DC.W    $003C,$0079,$003C,$82A7,$3E4A
    DC.W    $0042,$0085,$0042,$82D4,$3E35
    DC.W    $0049,$0092,$0049,$8304,$3E1F
    DC.W    $0050,$00A0,$0050,$8338,$3E08
    DC.W    $0058,$00B0,$0058,$8370,$3DF0
    DC.W    $0061,$00C1,$0061,$83AB,$3DD7
    DC.W    $006A,$00D4,$006A,$83EC,$3DBD
    DC.W    $0075,$00E9,$0075,$8431,$3DA1
    DC.W    $0080,$0100,$0080,$847C,$3D85
    DC.W    $008D,$011A,$008D,$84CC,$3D67
    DC.W    $009B,$0135,$009B,$8523,$3D48
    DC.W    $00AA,$0154,$00AA,$8580,$3D27
    DC.W    $00BA,$0175,$00BA,$85E5,$3D05
    DC.W    $00CD,$019A,$00CD,$8652,$3CE1
    DC.W    $00E1,$01C2,$00E1,$86C8,$3CBC
    DC.W    $00F7,$01EE,$00F7,$8747,$3C95
    DC.W    $010F,$021E,$010F,$87D0,$3C6D
    DC.W    $012A,$0253,$012A,$8864,$3C42
    DC.W    $0147,$028D,$0147,$8904,$3C16
    DC.W    $0166,$02CD,$0166,$89B1,$3BE8
    DC.W    $0189,$0312,$0189,$8A6C,$3BB9
    DC.W    $01AF,$035F,$01AF,$8B36,$3B87
    DC.W    $01D9,$03B2,$01D9,$8C11,$3B54
    DC.W    $0207,$040E,$0207,$8CFE,$3B1E
    DC.W    $0239,$0472,$0239,$8DFE,$3AE6
    DC.W    $0270,$04E0,$0270,$8F14,$3AAD
    DC.W    $02AC,$0558,$02AC,$9040,$3A71
    DC.W    $02EE,$05DC,$02EE,$9184,$3A33
    DC.W    $0336,$066B,$0336,$92E3,$39F3
    DC.W    $0384,$0708,$0384,$945F,$39B1
    DC.W    $03DA,$07B3,$03DA,$95FA,$396D
    DC.W    $0437,$086E,$0437,$97B7,$3926
    DC.W    $049D,$093B,$049D,$9997,$38DE
    DC.W    $050D,$0A19,$050D,$9B9F,$3894
    DC.W    $0586,$0B0C,$0586,$9DD0,$3848
    DC.W    $060A,$0C15,$060A,$A02F,$37FA
    DC.W    $069A,$0D35,$069A,$A2BE,$37AB
    DC.W    $0737,$0E6E,$0737,$A581,$375A
    DC.W    $07E1,$0FC2,$07E1,$A87C,$3709
    DC.W    $089A,$1134,$089A,$ABB2,$36B7
    DC.W    $0963,$12C6,$0963,$AF28,$3664
    DC.W    $0A3D,$1479,$0A3D,$B2E1,$3611
    DC.W    $0B28,$1651,$0B28,$B6E3,$35BF
    DC.W    $0C28,$184F,$0C28,$BB31,$356D
    DC.W    $0D3B,$1A77,$0D3B,$BFD0,$351E
    DC.W    $0E65,$1CCA,$0E65,$C4C3,$34D0
    DC.W    $0FA6,$1F4B,$0FA6,$CA11,$3486
    DC.W    $10FF,$21FE,$10FF,$CFBC,$3440
    DC.W    $1272,$24E4,$1272,$D5C8,$33FF
    DC.W    $1400,$27FF,$1400,$DC3A,$33C4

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

ObjTableEnd:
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
DescBufA:       DS.B    (MAX_SPRITES+2)*16
DescBufB:       DS.B    (MAX_SPRITES+2)*16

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
Saw64_16:
                DC.W    $5DC0,$5AD2,$57E4,$54F6,$5208,$4F1A,$4C2C,$493E
                DC.W    $4650,$4362,$4074,$3D86,$3A98,$37AA,$34BC,$31CE
                DC.W    $2EE0,$2BF2,$2904,$2616,$2328,$203A,$1D4C,$1A5E
                DC.W    $1770,$1482,$1194,$0EA6,$0BB8,$08CA,$05DC,$02EE
                DC.W    $0000,$FD12,$FA24,$F736,$F448,$F15A,$EE6C,$EB7E
                DC.W    $E890,$E5A2,$E2B4,$DFC6,$DCD8,$D9EA,$D6FC,$D40E
                DC.W    $D120,$CE32,$CB44,$C856,$C568,$C27A,$BF8C,$BC9E
                DC.W    $B9B0,$B6C2,$B3D4,$B0E6,$ADF8,$AB0A,$A81C,$A52E
Sine64_16:
                DC.W    $0000,$0930,$124A,$1B37,$23E0,$2C32,$3416,$3B79
                DC.W    $424B,$4878,$4DF3,$52AE,$569D,$59B7,$5BF3,$5D4C
                DC.W    $5DC0,$5D4C,$5BF3,$59B7,$569D,$52AE,$4DF3,$4878
                DC.W    $424B,$3B79,$3416,$2C32,$23E0,$1B37,$124A,$0930
                DC.W    $0000,$F6D0,$EDB6,$E4C9,$DC20,$D3CE,$CBEA,$C487
                DC.W    $BDB5,$B788,$B20D,$AD52,$A963,$A649,$A40D,$A2B4
                DC.W    $A240,$A2B4,$A40D,$A649,$A963,$AD52,$B20D,$B788
                DC.W    $BDB5,$C487,$CBEA,$D3CE,$DC20,$E4C9,$EDB6,$F6D0
SpriteBlobEnd:

                END
