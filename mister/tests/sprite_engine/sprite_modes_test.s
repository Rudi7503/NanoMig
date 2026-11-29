; ==============================================================================
; NanoMig Hardware Sprite Engine - ALL MODES ON ONE SCREEN
; R1 (Y= 60): CLUT1 | CLUT4 | CLUT8 | RGB16 | ARGB32
; R2 (Y= 85): HAM04(8) | HAM06(9) | HAM08(10)
; R3 (Y=110): HAM12_686(11) | HAM12_5555(12) | HAM16_12x4(13) | HAM16_DIR(14)
; R4 (Y=135): HAM12_5D(17) | HAM12_686D(18) | HAM08_D(19)
; R5 (Y=162): 1x | 2x | 1/2 | 1/4 | H_FLIP | V_FLIP
; R6 (Y=205): AddBlend | 50/50 | 8bAlpha | BG-Prio
; ==============================================================================

                SECTION Code,CODE

SPR_LIST_PTR_HI EQU $DFF820
SPR_LIST_PTR_LO EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_ADDR    EQU $DFF826
SPR_PAL_DATA_H  EQU $DFF828
SPR_PAL_DATA_L  EQU $DFF82A

_LVOOpenLibrary  EQU -408
_LVOCloseLibrary EQU -414
_LVOOutput       EQU -60
_LVOWrite        EQU -48

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                MOVE.L  4.W,A6
                LEA     DosName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,DosBase
                BEQ.S   .no_dos

                MOVE.L  D0,A6
                JSR     _LVOOutput(A6)
                MOVE.L  D0,StdOut
                BEQ.S   .no_dos

                MOVE.L  D0,D1
                LEA     MsgInfo,A0
                MOVE.L  A0,D2
                MOVE.L  #MsgInfoEnd-MsgInfo,D3
                JSR     _LVOWrite(A6)

.no_dos:
                ; Load 16-color palette
                MOVE.W  #0,SPR_PAL_ADDR
                LEA     DemoPalette,A0
                MOVEQ   #16-1,D7
.pal_loop:
                MOVE.L  (A0)+,D0
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_H
                SWAP    D0
                MOVE.W  D0,SPR_PAL_DATA_L
                DBF     D7,.pal_loop

                ; Commit all descriptors & enable Sprite Engine ($0001)
                LEA     AllDescriptors,A0
                MOVE.L  A0,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0001,SPR_CTRL

.wait_lmb:
                BTST    #6,$BFE001
                BNE.S   .wait_lmb

                MOVE.W  #0,SPR_CTRL

                MOVE.L  DosBase,D0
                BEQ.S   .done
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.done:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

                SECTION Data,DATA_C

DosName:        DC.B    "dos.library",0
                EVEN
DosBase:        DC.L    0
StdOut:         DC.L    0

MsgInfo:
                DC.B    "R1(Y60): CLUT1 | CLUT4 | CLUT8 | RGB16 | ARGB32",10
                DC.B    "R2(Y85): HAM04(8) | HAM06(9) | HAM08(10)",10
                DC.B    "R3(Y110): HAM12_686(11) | HAM12_5555(12) | HAM16_12x4(13) | HAM16_DIR(14)",10
                DC.B    "R4(Y135): HAM12_5D(17) | HAM12_686D(18) | HAM08_D(19)",10
                DC.B    "R5(Y162): 1x | 2x | 1/2 | 1/4 | H_FLIP | V_FLIP",10
                DC.B    "R6(Y205): Add | 50/50 | 8bAlpha | BG-Prio   [LMB=Exit]",10,0
MsgInfoEnd:
                EVEN

                CNOP    0,32
DemoPalette:
                DC.L    $00000000               ; 0: Transparent
                DC.L    $00FF0000               ; 1: Red
                DC.L    $0000FF00               ; 2: Green
                DC.L    $000080FF               ; 3: Blue
                DC.L    $00FFFF00               ; 4: Yellow
                DC.L    $00FF00FF               ; 5: Magenta
                DC.L    $0000FFFF               ; 6: Cyan
                DC.L    $00FF8000               ; 7: Orange
                DC.L    $00FFFFFF               ; 8: White
                DC.L    $008000FF,$0000FF80,$00FF0080,$0080FF00
                DC.L    $004080FF,$00FF8080,$00C0C0C0

                CNOP    0,32
AllDescriptors:
                ; --- Row 1 (Y=60): CLUT1, CLUT4, CLUT8, RGB16, ARGB32 ---
                DC.W    60,180
                DC.L    PatClut1
                DC.W    16
                DC.B    1,0,$C0,$00
                DC.W    $0000

                DC.W    60,460
                DC.L    PatClut4
                DC.W    18
                DC.B    1,3,$C0,$00
                DC.W    $0000

                DC.W    60,550
                DC.L    PatClut8
                DC.W    18
                DC.B    2,7,$C0,$00
                DC.W    $0000

                DC.W    60,640
                DC.L    PatRgb16
                DC.W    18
                DC.B    4,15,$C0,$00
                DC.W    $0000

                DC.W    60,730
                DC.L    PatArgb32
                DC.W    18
                DC.B    8,16,$C0,$00
                DC.W    $0600

                ; --- Row 2 (Y=85): HAM04(8), HAM06(9), HAM08(10) ---
                DC.W    85,180
                DC.L    PatHam04
                DC.W    18
                DC.B    1,8,$C0,$00
                DC.W    $0000

                DC.W    85,280
                DC.L    PatHam06
                DC.W    18
                DC.B    1,9,$C0,$00
                DC.W    $0000

                DC.W    85,380
                DC.L    PatHam08
                DC.W    18
                DC.B    2,10,$C0,$00
                DC.W    $0000

                ; --- Row 3 (Y=110): HAM12_686(11), HAM12_5555(12), HAM16_12x4(13), HAM16_DIR(14) ---
                DC.W    110,180
                DC.L    PatHam12_686
                DC.W    18
                DC.B    2,11,$C0,$00
                DC.W    $0000

                DC.W    110,280
                DC.L    PatHam12_5555
                DC.W    18
                DC.B    2,12,$C0,$00
                DC.W    $0000

                DC.W    110,400
                DC.L    PatHam16_12x4
                DC.W    18
                DC.B    3,13,$C0,$00
                DC.W    $0000

                DC.W    110,500
                DC.L    PatHam16_Dir
                DC.W    18
                DC.B    4,14,$C0,$00
                DC.W    $0000

                ; --- Row 4 (Y=135): HAM12_5D(17), HAM12_686D(18), HAM08_D(19) ---
                DC.W    135,180
                DC.L    PatHam12_5D
                DC.W    18
                DC.B    2,17,$C0,$00
                DC.W    $0000

                DC.W    135,300
                DC.L    PatHam12_686D
                DC.W    18
                DC.B    2,18,$C0,$00
                DC.W    $0000

                DC.W    135,420
                DC.L    PatHam08D
                DC.W    18
                DC.B    2,19,$C0,$00
                DC.W    $0000

                ; --- Row 5 (Y=162): 1x, 2x, 1/2, 1/4, H_FLIP, V_FLIP ---
                DC.W    162,180
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $0000

                DC.W    162,260
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $0009

                DC.W    162,410
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $001B

                DC.W    162,460
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $0024

                DC.W    162,510
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $0040

                DC.W    162,600
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C0,$00
                DC.W    $0080

                ; --- Row 6 (Y=205): Add, 50/50, 8bAlpha, BG-Prio ---
                DC.W    205,180
                DC.L    PatClut8
                DC.W    18
                DC.B    2,7,$C0,$00
                DC.W    $0000
                DC.W    211,200
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C1,$00
                DC.W    $0200

                DC.W    205,320
                DC.L    PatClut8
                DC.W    18
                DC.B    2,7,$C0,$00
                DC.W    $0000
                DC.W    211,340
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C1,$00
                DC.W    $0400

                DC.W    205,460
                DC.L    PatClut8
                DC.W    18
                DC.B    2,7,$C0,$00
                DC.W    $0000
                DC.W    211,480
                DC.L    PatWedge
                DC.W    16
                DC.B    2,7,$C1,$80
                DC.W    $0600

                DC.W    205,600
                DC.L    PatClut8
                DC.W    18
                DC.B    2,7,$01,$00
                DC.W    $0000

                ; Sentinel
                DC.W    0,0
                DC.L    0
                DC.W    0
                DC.B    0,0,0,0
                DC.W    0

                CNOP    0,32
PatClut1:       INCBIN  "clut1.bin"
                CNOP    0,32
PatClut4:       INCBIN  "clut4.bin"
                CNOP    0,32
PatClut8:       INCBIN  "clut8.bin"
                CNOP    0,32
PatRgb16:       INCBIN  "rgb16.bin"
                CNOP    0,32
PatArgb32:      INCBIN  "argb32.bin"
                CNOP    0,32
PatHam04:       INCBIN  "ham04.bin"
                CNOP    0,32
PatHam08:       INCBIN  "ham08.bin"
                CNOP    0,32
PatWedge:       INCBIN  "wedge.bin"
                CNOP    0,32
PatHam06:       INCBIN  "ham06.bin"
                CNOP    0,32
PatHam12_686:   INCBIN  "ham12_686.bin"
                CNOP    0,32
PatHam12_5555:  INCBIN  "ham12_5555.bin"
                CNOP    0,32
PatHam16_12x4:  INCBIN  "ham16_12x4.bin"
                CNOP    0,32
PatHam16_Dir:   INCBIN  "ham16_dir.bin"
                CNOP    0,32
PatHam12_5D:    INCBIN  "ham12_5d.bin"
                CNOP    0,32
PatHam12_686D:  INCBIN  "ham12_686d.bin"
                CNOP    0,32
PatHam08D:      INCBIN  "ham08d.bin"
