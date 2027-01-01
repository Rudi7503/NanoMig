; ==============================================================================
; NanoMig 85.59MHz Sprite Engine - 640x512 PAL Hires Interlace All-Modes Demo
; 1) 10 seconds: 640x512 All-Modes Overview (20 formats + scales + flips + blends)
; 2) 20 x 5 seconds: Full 640x512 Interlace (Even/Odd Field Swap) in ALL 20 formats
;    loaded dynamically from HDF into Fast-RAM!
; Controls: LMB = Exit immediately, RMB = Skip to next format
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
_LVOAllocMem     EQU -198
_LVOFreeMem      EQU -210
_LVOOpenLibrary  EQU -408
_LVOCloseLibrary EQU -414

; dos.library
_LVOOpen         EQU -30
_LVOClose        EQU -36
_LVORead         EQU -42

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

BUF_SIZE         EQU 1280000
MODE_OLDFILE     EQU 1005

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

                ; Open dos.library
                MOVE.L  4.W,A6
                LEA     DosName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,DosBase
                BEQ     .cleanup

                ; Allocate reusable 1.25 MiB buffer (32-byte aligned)
                MOVE.L  4.W,A6
                MOVE.L  #BUF_SIZE+32,D0
                MOVE.L  #$10001,D1
                JSR     _LVOAllocMem(A6)
                MOVE.L  D0,RawBufPtr
                BEQ     .cleanup
                ADDI.L  #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,BufPtr

                ; Open 640x512 PAL Hires Interlace Screen (4 colors)
                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup

                ; Set 4-color screen palette via graphics.library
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

                ; Draw Amiga Playfield backdrop bar behind Add, 50/50, 8bAlpha, BG-Prio
                LEA     sc_RastPort(A2),A1
                MOVEQ   #3,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVE.L  #220,D0
                MOVE.L  #182,D1
                MOVE.L  #488,D2
                MOVE.L  #216,D3
                JSR     _LVORectFill(A6)

                ; Draw cyan header & white labels
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #16,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtTitle,A0
                MOVEQ   #TxtTitleEnd-TxtTitle,D0
                JSR     _LVOText(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #1,D0
                JSR     _LVOSetAPen(A6)

                LEA     LabelTable,A3
.lbl_loop:
                MOVE.W  (A3)+,D0
                BMI.S   .lbl_done
                MOVE.W  (A3)+,D1
                MOVE.W  (A3)+,D4
                MOVE.L  (A3)+,A4
                EXT.L   D0
                EXT.L   D1
                LEA     sc_RastPort(A2),A1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                MOVE.L  A4,A0
                MOVEQ   #0,D0
                MOVE.W  D4,D0
                JSR     _LVOText(A6)
                BRA.S   .lbl_loop
.lbl_done:

                ; Load 256-entry Sprite Engine Palette
                MOVE.W  #0,SPR_PAL_ADDR
                LEA     SprPalette,A0
                MOVE.W  #256-1,D7
.pal_loop:
                MOVE.L  (A0)+,D0
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_H
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_L
                DBF     D7,.pal_loop

                ; --- PHASE 1: 10 Seconds (500 PAL fields) All-Modes Overview ---
                LEA     AllDescriptors,A0
                MOVE.L  A0,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0001,SPR_CTRL

                MOVE.W  #500-1,D7
.wait_10s:
                BSR     WaitField
                BTST    #6,$BFE001              ; LMB = Exit
                BEQ     .done_demo
                BTST    #2,$DFF016              ; RMB (active low bit 10 of POTGOR -> bit 2 of $DFF016)
                BEQ.S   .start_alpha
                DBF     D7,.wait_10s

                ; --- PHASE 1.5: 10 Seconds (500 PAL fields) Alpha & Blend Overview ---
.start_alpha:
                BSR     WaitRmbRelease
                MOVE.W  #0,SPR_CTRL

                ; Clear screen area (0,0..639,255 -> pen 0)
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

                ; Draw cyan header & white labels for Alpha Overview
                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #14,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtAlphaTitle,A0
                MOVEQ   #TxtAlphaTitleEnd-TxtAlphaTitle,D0
                JSR     _LVOText(A6)

                MOVEQ   #1,D0
                LEA     sc_RastPort(A2),A1
                JSR     _LVOSetAPen(A6)

                LEA     AlphaLabelTable,A3
.albl_loop:
                MOVE.W  (A3)+,D0
                BMI.S   .albl_done
                MOVE.W  (A3)+,D1
                MOVE.W  (A3)+,D4
                MOVE.L  (A3)+,A4
                EXT.L   D0
                EXT.L   D1
                LEA     sc_RastPort(A2),A1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                MOVE.L  A4,A0
                MOVEQ   #0,D0
                MOVE.W  D4,D0
                JSR     _LVOText(A6)
                BRA.S   .albl_loop
.albl_done:

                LEA     AlphaDescriptors,A0
                MOVE.L  A0,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0001,SPR_CTRL

                MOVE.W  #500-1,D7
.wait_alpha_10s:
                BSR     WaitField
                BTST    #6,$BFE001              ; LMB = Exit
                BEQ     .done_demo
                BTST    #2,$DFF016              ; RMB = Skip to Format 00
                BEQ.S   .start_phase2
                DBF     D7,.wait_alpha_10s

                ; --- PHASE 2: 20 x 5 Seconds Full 640x512 Interlace Formats ---
.start_phase2:
                BSR     WaitRmbRelease

                ; Clear screen area below header once (0,20..639,255 -> pen 0)
                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #20,D1
                MOVE.L  #639,D2
                MOVE.L  #255,D3
                JSR     _LVORectFill(A6)

                MOVEQ   #0,D5                   ; D5 = format table index (0..21)
.fmt_loop:
                CMPI.W  #22,D5
                BGE     .done_demo

                ; Disable sprite engine while loading next file into BufPtr (prevents mid-load garbage!)
                MOVE.W  #0,SPR_CTRL

                ; Update top banner with current format name
                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.L  #639,D2
                MOVEQ   #19,D3
                JSR     _LVORectFill(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #16,D0
                MOVEQ   #14,D1
                JSR     _LVOMove(A6)

                LEA     FmtNameTable,A3
                MOVE.W  D5,D0
                LSL.W   #3,D0                   ; * 8 bytes per entry (L ptr + W len + W bursts)
                MOVE.L  0(A3,D0.W),A0           ; string ptr
                MOVE.W  4(A3,D0.W),D4           ; string len
                MOVE.W  6(A3,D0.W),D6           ; D6 = bursts per half
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVE.W  D4,D0
                JSR     _LVOText(A6)

                ; Look up hardware format ID -> CurFmtId
                LEA     FmtIdTable,A0
                MOVEQ   #0,D3
                MOVE.B  0(A0,D5.W),D3
                MOVE.W  D3,CurFmtId

                ; Build filename "full_bins/full_XX.bin"
                LEA     FmtFileName+15,A0
                MOVEQ   #0,D0
                MOVE.W  D3,D0
                DIVU.W  #10,D0
                ADD.B   #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADD.B   #'0',D0
                MOVE.B  D0,(A0)

                ; Open, Read, Close via dos.library (A6 = DosBase)
                MOVE.L  DosBase,A6
                LEA     FmtFileName,A0
                MOVE.L  A0,D1
                MOVE.L  #MODE_OLDFILE,D2
                JSR     _LVOOpen(A6)
                MOVE.L  D0,FileHandle
                BEQ     .next_fmt

                MOVE.L  D0,D1
                MOVE.L  BufPtr,D2
                MOVE.L  #BUF_SIZE,D3
                JSR     _LVORead(A6)
                MOVE.L  D0,D4                   ; D4 = bytes read

                MOVE.L  FileHandle,D1
                JSR     _LVOClose(A6)

                TST.L   D4
                BLE     .next_fmt

                ; QuarterSize = D4 >> 2
                LSR.L   #2,D4
                MOVE.L  BufPtr,A0
                LEA     0(A0,D4.L),A1           ; EvenRight
                LEA     0(A1,D4.L),A3           ; OddLeft
                LEA     0(A3,D4.L),A4           ; OddRight

                ; Patch EvenDescriptors & OddDescriptors
                MOVE.W  CurFmtId,D3
                LEA     EvenDescLeft,A5
                MOVE.L  A0,4(A5)
                MOVE.B  D6,10(A5)
                MOVE.B  D3,11(A5)

                LEA     EvenDescRight,A5
                MOVE.W  #54,(A5)
                MOVE.W  #820,2(A5)
                MOVE.L  A1,4(A5)
                MOVE.W  #246,8(A5)
                MOVE.B  D6,10(A5)
                MOVE.B  D3,11(A5)
                MOVE.B  #$C0,12(A5)
                MOVE.W  #$0001,14(A5)

                LEA     OddDescLeft,A5
                MOVE.L  A3,4(A5)
                MOVE.B  D6,10(A5)
                MOVE.B  D3,11(A5)

                LEA     OddDescRight,A5
                MOVE.W  #54,(A5)
                MOVE.W  #820,2(A5)
                MOVE.L  A4,4(A5)
                MOVE.W  #246,8(A5)
                MOVE.B  D6,10(A5)
                MOVE.B  D3,11(A5)
                MOVE.B  #$C0,12(A5)
                MOVE.W  #$0001,14(A5)
                BRA.S   .patched

.single_640:
                ; HalfSize = D4 >> 1 (EvenFull, OddFull)
                LSR.L   #1,D4
                MOVE.L  BufPtr,A0
                LEA     0(A0,D4.L),A3           ; OddFull
                MOVE.W  D6,D0
                ADD.W   D0,D0                   ; width = 80 (640 px)

                LEA     EvenDescLeft,A5
                MOVE.L  A0,4(A5)
                MOVE.B  D0,10(A5)
                MOVE.B  D5,11(A5)

                LEA     EvenDescRight,A5
                CLR.L   (A5)
                CLR.L   4(A5)
                CLR.L   8(A5)
                CLR.L   12(A5)

                LEA     OddDescLeft,A5
                MOVE.L  A3,4(A5)
                MOVE.B  D0,10(A5)
                MOVE.B  D5,11(A5)

                LEA     OddDescRight,A5
                CLR.L   (A5)
                CLR.L   4(A5)
                CLR.L   8(A5)
                CLR.L   12(A5)

.patched:
                BSR     WaitField
                MOVE.W  #$0001,SPR_CTRL

                ; Display for 5 seconds (250 PAL fields) in 640x256 non-interlace
                LEA     EvenDescLeft,A0
                MOVE.L  A0,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO

                MOVE.W  #250-1,D7
.wait_5s:
                BSR     WaitField
                BTST    #6,$BFE001              ; LMB = Exit
                BEQ.S   .done_demo
                BTST    #2,$DFF016              ; RMB = Skip to next format
                BEQ.S   .skip_fmt
                DBF     D7,.wait_5s
                BRA.S   .next_fmt

.skip_fmt:
                BSR     WaitRmbRelease
.next_fmt:
                ADDQ.W  #1,D5
                BRA     .fmt_loop

.done_demo:
                MOVE.W  #0,SPR_CTRL

.cleanup:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .no_scr
                MOVE.L  D0,A0
                MOVE.L  IntBase,A6
                JSR     _LVOCloseScreen(A6)
.no_scr:
                MOVE.L  RawBufPtr,D0
                BEQ.S   .no_buf
                MOVE.L  D0,A1
                MOVE.L  #BUF_SIZE+32,D0
                MOVE.L  4.W,A6
                JSR     _LVOFreeMem(A6)
.no_buf:
                MOVE.L  DosBase,D0
                BEQ.S   .no_dos
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.no_dos:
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

WaitRmbRelease:
.wrr:
                BTST    #2,$DFF016
                BEQ.S   .wrr
                RTS

; ==============================================================================
                SECTION Data,DATA_C
; ==============================================================================

IntName:        DC.B    "intuition.library",0
GfxName:        DC.B    "graphics.library",0
DosName:        DC.B    "dos.library",0
FmtFileName:    DC.B    "full_bins/full_00.bin",0
                EVEN
IntBase:        DC.L    0
GfxBase:        DC.L    0
DosBase:        DC.L    0
ScreenPtr:      DC.L    0
RawBufPtr:      DC.L    0
BufPtr:         DC.L    0
FileHandle:     DC.L    0
CurFmtId:       DC.W    0

NewScreenDef:
                DC.W    0,0,640,256,2           ; Left, Top, Width, Height, Depth=2
                DC.B    0,1
                DC.W    $8000                   ; V_HIRES (no V_LACE)
                DC.W    $010F                   ; CUSTOMSCREEN | SCREENQUIET
                DC.L    0,0,0,0

TxtTitle:       DC.B    "NanoMig Sprite Engine 640x512 All-Modes (10s) [RMB/LMB]"
TxtTitleEnd:
TxtR1:          DC.B    "C1(0)   C2(1)   C3(2)   C4(3)   C5(4)   C6(5)   C7(6)   C8(7)"
TxtR1End:
TxtR2:          DC.B    "HAM04   HAM06   HAM08   H12_686 H12_5555 H16_12x4 H16_DIR"
TxtR2End:
TxtR3:          DC.B    "RGB16   ARGB32  H12_5D  H12_686D H08_D"
TxtR3End:
TxtR4:          DC.B    "1x    2x       4x      1/2  1/4 2xSmooth"
TxtR4End:
TxtR5:          DC.B    "H_FLIP  V_FLIP  HV_FLIP ADD     50/50   8bAlpha BG-Prio"
TxtR5End:
TxtHero:        DC.B    "HERO 128x128"
TxtHeroEnd:

TxtAlphaTitle:  DC.B    "NanoMig Sprite Engine 640x256 - Alpha & Blend (10s) [RMB/LMB]"
TxtAlphaTitleEnd:
TxtAR1:         DC.B    "HA2_63535 HA3_6464  HA4_6343  HA4_5353  HA4_866"
TxtAR1End:
TxtAR2:         DC.B    "HA4_12_12 HA4_16_8d ARGB32    ARGB g127 R565 Key"
TxtAR2End:
TxtAR3:         DC.B    "CLUT8 A=0 CLUT8 128 CLUT8 255 CLUT8 50  CLUT8 ADD"
TxtAR3End:
TxtAR4:         DC.B    "Left->Right: Alpha 0..255 over Checkerboard (prio=$40/$C0)"
TxtAR4End:
                EVEN

FN00:           DC.B    "Fmt 00: CLUT1 (1bpp) - 640x256 [RMB=Next LMB=Exit]"
FN00E:
FN01:           DC.B    "Fmt 01: CLUT2 (2bpp) - 640x256 [RMB=Next LMB=Exit]"
FN01E:
FN02:           DC.B    "Fmt 02: CLUT3 (3bpp) - 640x256 [RMB=Next LMB=Exit]"
FN02E:
FN03:           DC.B    "Fmt 03: CLUT4 (4bpp) - 640x256 [RMB=Next LMB=Exit]"
FN03E:
FN04:           DC.B    "Fmt 04: CLUT5 (5bpp) - 640x256 [RMB=Next LMB=Exit]"
FN04E:
FN05:           DC.B    "Fmt 05: CLUT6 (6bpp) - 640x256 [RMB=Next LMB=Exit]"
FN05E:
FN06:           DC.B    "Fmt 06: CLUT7 (7bpp) - 640x256 [RMB=Next LMB=Exit]"
FN06E:
FN07:           DC.B    "Fmt 07: CLUT8 (8bpp) - 640x256 [RMB=Next LMB=Exit]"
FN07E:
FN08:           DC.B    "Fmt 08: RGB565 (0xF81F key) - 640x256 [RMB=Next]"
FN08E:
FN09:           DC.B    "Fmt 09: ARGB32 (TrueColor) - 640x256 [RMB=Next]"
FN09E:
FN10:           DC.B    "Fmt 16: HAM_32BIT_53535353 - 640x256 [RMB=Next]"
FN10E:
FN11:           DC.B    "Fmt 17: HAM_32BIT_63436343 - 640x256 [RMB=Next]"
FN11E:
FN12:           DC.B    "Fmt 18: HAM_32BIT_5454545 - 640x256 [RMB=Next]"
FN12E:
FN13:           DC.B    "Fmt 19: HAM_32BIT_6454544 - 640x256 [RMB=Next]"
FN13E:
FN14:           DC.B    "Fmt 20: HAM_32BIT_655655 - 640x256 [RMB=Next]"
FN14E:
FN15:           DC.B    "Fmt 21: HAM_32BIT_646565 - 640x256 [RMB=Next]"
FN15E:
FN16:           DC.B    "Fmt 22: HAM_32BIT_85865 - 640x256 [RMB=Next]"
FN16E:
FN17:           DC.B    "Fmt 23: HAM_32BIT_86666 - 640x256 [RMB=Next]"
FN17E:
FN18:           DC.B    "Fmt 24: HAM08 (8bpp) - 640x256 [RMB=Next]"
FN18E:
FN19:           DC.B    "Fmt 25: HAM_32BIT_12686_D - 640x256 [RMB=Next]"
FN19E:
FN20:           DC.B    "Fmt 26: HAM_64BIT_1612121212 - 640x256 [RMB=Next]"
FN20E:
FN21:           DC.B    "Fmt 27: HAM_32BIT_1616 (5-5-4x2) - 640x256 [RMB=Next]"
FN21E:
                EVEN

FmtNameTable:
                DC.L    FN00
                DC.W    FN00E-FN00,5
                DC.L    FN01
                DC.W    FN01E-FN01,10
                DC.L    FN02
                DC.W    FN02E-FN02,16
                DC.L    FN03
                DC.W    FN03E-FN03,20
                DC.L    FN04
                DC.W    FN04E-FN04,27
                DC.L    FN05
                DC.W    FN05E-FN05,32
                DC.L    FN06
                DC.W    FN06E-FN06,36
                DC.L    FN07
                DC.W    FN07E-FN07,40
                DC.L    FN08
                DC.W    FN08E-FN08,80
                DC.L    FN09
                DC.W    FN09E-FN09,160
                DC.L    FN10
                DC.W    FN10E-FN10,20
                DC.L    FN11
                DC.W    FN11E-FN11,20
                DC.L    FN12
                DC.W    FN12E-FN12,23
                DC.L    FN13
                DC.W    FN13E-FN13,23
                DC.L    FN14
                DC.W    FN14E-FN14,27
                DC.L    FN15
                DC.W    FN15E-FN15,27
                DC.L    FN16
                DC.W    FN16E-FN16,32
                DC.L    FN17
                DC.W    FN17E-FN17,32
                DC.L    FN18
                DC.W    FN18E-FN18,40
                DC.L    FN19
                DC.W    FN19E-FN19,40
                DC.L    FN20
                DC.W    FN20E-FN20,64
                DC.L    FN21
                DC.W    FN21E-FN21,80

FmtIdTable:     DC.B    0,1,2,3,4,5,6,7,8,9,16,17,18,19,20,21,22,23,24,25,26,27
                EVEN

LabelTable:
                DC.W    16,24,TxtR1End-TxtR1
                DC.L    TxtR1
                DC.W    16,58,TxtR2End-TxtR2
                DC.L    TxtR2
                DC.W    16,98,TxtR3End-TxtR3
                DC.L    TxtR3
                DC.W    16,138,TxtR4End-TxtR4
                DC.L    TxtR4
                DC.W    16,178,TxtR5End-TxtR5
                DC.L    TxtR5
                DC.W    496,98,TxtHeroEnd-TxtHero
                DC.L    TxtHero
                DC.W    -1

AlphaLabelTable:
                DC.W    16,30,TxtAR1End-TxtAR1
                DC.L    TxtAR1
                DC.W    16,88,TxtAR2End-TxtAR2
                DC.L    TxtAR2
                DC.W    16,146,TxtAR3End-TxtAR3
                DC.L    TxtAR3
                DC.W    16,212,TxtAR4End-TxtAR4
                DC.L    TxtAR4
                DC.W    -1

                CNOP    0,32
SprPalette:
                INCBIN  "bins/palette.bin"

                CNOP    0,32
EvenDescLeft:
                DC.W    54,180
                DC.L    0
                DC.W    246
                DC.B    40,16,$C0,$00
                DC.W    $0001
EvenDescRight:
                DC.W    54,820
                DC.L    0
                DC.W    246
                DC.B    40,16,$C0,$00
                DC.W    $0001
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

                CNOP    0,32
OddDescLeft:
                DC.W    54,180
                DC.L    0
                DC.W    246
                DC.B    40,16,$C0,$00
                DC.W    $0001
OddDescRight:
                DC.W    54,820
                DC.L    0
                DC.W    246
                DC.B    40,16,$C0,$00
                DC.W    $0001
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

                CNOP    0,32
AllDescriptors:
                ; --- Row 1 (vpos=64): CLUT1..CLUT8 (0..7) ---
                DC.W    64,212
                DC.L    BinFmt00
                DC.W    30
                DC.B    2,0,$C0,$00
                DC.W    $0000

                DC.W    64,360
                DC.L    BinFmt01
                DC.W    30
                DC.B    3,1,$C0,$00
                DC.W    $0000

                DC.W    64,508
                DC.L    BinFmt02
                DC.W    30
                DC.B    5,2,$C0,$00
                DC.W    $0000

                DC.W    64,656
                DC.L    BinFmt03
                DC.W    30
                DC.B    6,3,$C0,$00
                DC.W    $0000

                DC.W    64,804
                DC.L    BinFmt04
                DC.W    30
                DC.B    8,4,$C0,$00
                DC.W    $0000

                DC.W    64,952
                DC.L    BinFmt05
                DC.W    30
                DC.B    10,5,$C0,$00
                DC.W    $0000

                DC.W    64,1100
                DC.L    BinFmt06
                DC.W    30
                DC.B    11,6,$C0,$00
                DC.W    $0000

                DC.W    64,1248
                DC.L    BinFmt07
                DC.W    30
                DC.B    12,7,$C0,$00
                DC.W    $0000

                ; --- Row 2 (vpos=104): HAM_32BIT 16..22 ---
                DC.W    104,212
                DC.L    BinFmt16
                DC.W    30
                DC.B    6,16,$C0,$FF
                DC.W    $0000

                DC.W    104,376
                DC.L    BinFmt17
                DC.W    30
                DC.B    6,17,$C0,$FF
                DC.W    $0000

                DC.W    104,540
                DC.L    BinFmt18
                DC.W    30
                DC.B    7,18,$C0,$FF
                DC.W    $0000

                DC.W    104,704
                DC.L    BinFmt19
                DC.W    30
                DC.B    7,19,$C0,$FF
                DC.W    $0000

                DC.W    104,868
                DC.L    BinFmt20
                DC.W    30
                DC.B    8,20,$C0,$FF
                DC.W    $0000

                DC.W    104,1032
                DC.L    BinFmt21
                DC.W    30
                DC.B    8,21,$C0,$FF
                DC.W    $0000

                DC.W    104,1196
                DC.L    BinFmt22
                DC.W    30
                DC.B    10,22,$C0,$FF
                DC.W    $0000

                ; --- Row 3 (vpos=144): RGB565(8), ARGB32(9), 86666(23), HAM08(24), 12686_D(25) ---
                DC.W    144,212
                DC.L    BinFmt08
                DC.W    30
                DC.B    24,8,$C0,$FF
                DC.W    $0000

                DC.W    144,376
                DC.L    BinFmt09
                DC.W    30
                DC.B    48,9,$C0,$FF
                DC.W    $0000

                DC.W    144,540
                DC.L    BinFmt23
                DC.W    30
                DC.B    10,23,$C0,$FF
                DC.W    $0000

                DC.W    144,704
                DC.L    BinFmt24
                DC.W    30
                DC.B    12,24,$C0,$FF
                DC.W    $0000

                DC.W    144,868
                DC.L    BinFmt25
                DC.W    30
                DC.B    12,25,$C0,$FF
                DC.W    $0000

                ; --- Right Hero Portrait (128x128 RGB565 @ 2x X-scale, 1/2 Y-scale) ---
                DC.W    144,1172
                DC.L    BinHero128
                DC.W    128
                DC.B    32,8,$C0,$FF
                DC.W    $0019

                ; --- Row 4 (vpos=184): 1x, 2x, 4x, 1/2, 1/4, 2x+Smooth (RGB565 = fmt 8) ---
                DC.W    184,212
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0000

                DC.W    184,330
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0001

                DC.W    184,480
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0002

                DC.W    184,650
                DC.L    BinFmt08
                DC.W    30
                DC.B    24,8,$C0,$FF
                DC.W    $001B

                DC.W    184,740
                DC.L    BinFmt08
                DC.W    30
                DC.B    24,8,$C0,$FF
                DC.W    $0024

                DC.W    184,810
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0101

                ; --- Row 5 (vpos=228): H_FLIP, V_FLIP, HV_FLIP, ADD, 50/50, 8bAlpha, BG-Prio ---
                DC.W    228,212
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0040

                DC.W    228,350
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0080

                DC.W    228,488
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $00C0

                DC.W    224,616
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$80,$FF
                DC.W    $0000

                DC.W    228,626
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0200

                DC.W    224,754
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$80,$FF
                DC.W    $0000

                DC.W    228,764
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$C0,$FF
                DC.W    $0400

                DC.W    228,902
                DC.L    BinArgbAlpha
                DC.W    30
                DC.B    48,9,$C0,$FF
                DC.W    $0600

                DC.W    228,1040
                DC.L    BinSmall16
                DC.W    30
                DC.B    16,8,$10,$FF
                DC.W    $0000

                ; Sentinel
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

                CNOP    0,32
AlphaDescriptors:
                ; --- Row 1 (vpos=78, y=34..73): Checkerboard BG ($40) + HAM-Alpha 32..36 ---
                DC.W    78,180
                DC.L    BinBgChecker
                DC.W    40
                DC.B    40,7,$40,$FF
                DC.W    $0001

                DC.W    78,820
                DC.L    BinBgCheckerR
                DC.W    40
                DC.B    24,7,$40,$FF
                DC.W    $0001

                DC.W    78,212
                DC.L    BinHA32
                DC.W    40
                DC.B    8,32,$C0,$FF
                DC.W    $0601

                DC.W    78,404
                DC.L    BinHA33
                DC.W    40
                DC.B    10,33,$C0,$FF
                DC.W    $0601

                DC.W    78,596
                DC.L    BinHA34
                DC.W    40
                DC.B    10,34,$C0,$FF
                DC.W    $0601

                DC.W    78,788
                DC.L    BinHA35
                DC.W    40
                DC.B    10,35,$C0,$FF
                DC.W    $0601

                DC.W    78,980
                DC.L    BinHA36
                DC.W    40
                DC.B    14,36,$C0,$FF
                DC.W    $0601

                ; --- Row 2 (vpos=136, y=92..131): Checkerboard BG ($40) + HA37/38 + ARGB32(255/127) + RGB565 Key ---
                DC.W    136,180
                DC.L    BinBgChecker
                DC.W    40
                DC.B    40,7,$40,$FF
                DC.W    $0001

                DC.W    136,820
                DC.L    BinBgCheckerR
                DC.W    40
                DC.B    24,7,$40,$FF
                DC.W    $0001

                DC.W    136,212
                DC.L    BinHA37
                DC.W    40
                DC.B    20,37,$C0,$FF
                DC.W    $0601

                DC.W    136,404
                DC.L    BinHA38
                DC.W    40
                DC.B    20,38,$C0,$FF
                DC.W    $0601

                DC.W    136,596
                DC.L    BinArgbAlpha80
                DC.W    40
                DC.B    40,9,$C0,$FF
                DC.W    $0601

                DC.W    136,788
                DC.L    BinArgbAlpha80
                DC.W    40
                DC.B    40,9,$C0,$7F
                DC.W    $0601

                DC.W    136,980
                DC.L    BinRgb16Alpha80
                DC.W    40
                DC.B    20,8,$C0,$FF
                DC.W    $0001

                ; --- Row 3 (vpos=194, y=150..189): Checkerboard BG ($40) + CLUT8 Global Alpha / 50-50 / ADD ---
                DC.W    194,180
                DC.L    BinBgChecker
                DC.W    40
                DC.B    40,7,$40,$FF
                DC.W    $0001

                DC.W    194,820
                DC.L    BinBgCheckerR
                DC.W    40
                DC.B    24,7,$40,$FF
                DC.W    $0001

                DC.W    194,212
                DC.L    BinClut8Alpha80
                DC.W    40
                DC.B    10,7,$C0,$00
                DC.W    $0601

                DC.W    194,404
                DC.L    BinClut8Alpha80
                DC.W    40
                DC.B    10,7,$C0,$80
                DC.W    $0601

                DC.W    194,596
                DC.L    BinClut8Alpha80
                DC.W    40
                DC.B    10,7,$C0,$FF
                DC.W    $0601

                DC.W    194,788
                DC.L    BinClut8Alpha80
                DC.W    40
                DC.B    10,7,$C0,$FF
                DC.W    $0401

                DC.W    194,980
                DC.L    BinClut8Alpha80
                DC.W    40
                DC.B    10,7,$C0,$FF
                DC.W    $0201

                ; Sentinel
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

                CNOP    0,32
BinFmt00:       INCBIN  "bins/fmt_00.bin"
                CNOP    0,32
BinFmt01:       INCBIN  "bins/fmt_01.bin"
                CNOP    0,32
BinFmt02:       INCBIN  "bins/fmt_02.bin"
                CNOP    0,32
BinFmt03:       INCBIN  "bins/fmt_03.bin"
                CNOP    0,32
BinFmt04:       INCBIN  "bins/fmt_04.bin"
                CNOP    0,32
BinFmt05:       INCBIN  "bins/fmt_05.bin"
                CNOP    0,32
BinFmt06:       INCBIN  "bins/fmt_06.bin"
                CNOP    0,32
BinFmt07:       INCBIN  "bins/fmt_07.bin"
                CNOP    0,32
BinFmt08:       INCBIN  "bins/fmt_08.bin"
                CNOP    0,32
BinFmt09:       INCBIN  "bins/fmt_09.bin"
                CNOP    0,32
BinFmt16:       INCBIN  "bins/fmt_16.bin"
                CNOP    0,32
BinFmt17:       INCBIN  "bins/fmt_17.bin"
                CNOP    0,32
BinFmt18:       INCBIN  "bins/fmt_18.bin"
                CNOP    0,32
BinFmt19:       INCBIN  "bins/fmt_19.bin"
                CNOP    0,32
BinFmt20:       INCBIN  "bins/fmt_20.bin"
                CNOP    0,32
BinFmt21:       INCBIN  "bins/fmt_21.bin"
                CNOP    0,32
BinFmt22:       INCBIN  "bins/fmt_22.bin"
                CNOP    0,32
BinFmt23:       INCBIN  "bins/fmt_23.bin"
                CNOP    0,32
BinFmt24:       INCBIN  "bins/fmt_24.bin"
                CNOP    0,32
BinFmt25:       INCBIN  "bins/fmt_25.bin"
                CNOP    0,32
BinArgbAlpha:   INCBIN  "bins/argb32_alpha.bin"
                CNOP    0,32
BinSmall16:     INCBIN  "bins/small_rgb16.bin"
                CNOP    0,32
BinHero128:     INCBIN  "bins/hero_128_rgb16.bin"
                CNOP    0,32
BinBgChecker:   INCBIN  "bins/bg_checker_clut8.bin"
                CNOP    0,32
BinBgCheckerR:  INCBIN  "bins/bg_checker_right.bin"
                CNOP    0,32
BinRgb16Alpha80: INCBIN "bins/rgb16_alpha_80.bin"
                CNOP    0,32
BinArgbAlpha80: INCBIN  "bins/argb32_alpha_80.bin"
                CNOP    0,32
BinClut8Alpha80: INCBIN "bins/clut8_alpha_80.bin"
                CNOP    0,32
BinHA32:        INCBIN  "bins/ha_32.bin"
                CNOP    0,32
BinHA33:        INCBIN  "bins/ha_33.bin"
                CNOP    0,32
BinHA34:        INCBIN  "bins/ha_34.bin"
                CNOP    0,32
BinHA35:        INCBIN  "bins/ha_35.bin"
                CNOP    0,32
BinHA36:        INCBIN  "bins/ha_36.bin"
                CNOP    0,32
BinHA37:        INCBIN  "bins/ha_37.bin"
                CNOP    0,32
BinHA38:        INCBIN  "bins/ha_38.bin"
