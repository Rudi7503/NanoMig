; =============================================================================
; ddr3_optb_test.s - Tang Console 138K DDR3 Option-B Upload & Alignment Test
;
; Tests on hardware (e.g. bitstream 3FEA8E9A):
;   1. Checks Option-B capability bit SPR_STATUS[2] / $DFF83E[0] (ext_wr_cap)
;   2. Uploads 64-byte ramp to DDR3 $00000000 via $DFF83C / $DFF83E and
;      verifies ul_busy (bit 3) / ul_done (bit 4) handshake without timeout
;   3. Uploads 4x CLUT8 64x48 sprites (white 1px border + solid fill) at
;      ALL FOUR 256-bit DDR3 line alignments:
;        - Sprite 0 (RED,    idx 1): $00001000 (+0)
;        - Sprite 1 (GREEN,  idx 2): $00002008 (+8)
;        - Sprite 2 (BLUE,   idx 3): $00003010 (+16)
;        - Sprite 3 (YELLOW, idx 4): $00004018 (+24)
;   4. Uploads 4-sprite + sentinel descriptor list to DDR3 $00000200
;   5. Enables Sprite Engine (SPR_CTRL = $0009, y_sorted=1, enable=1)
;      so all 4 boxes render directly from DDR3 across Y=80..127!
;
; Visual PASS: 4 crisp white-bordered boxes side-by-side:
;   [ RED (+0) ]  [ GREEN (+8) ]  [ BLUE (+16) ]  [ YELLOW (+24) ]
; Press Left Mouse Button (or wait) to disable sprites and exit cleanly.
; =============================================================================

    SECTION CODE,CODE

; Exec / DOS LVOs
SysBase         EQU 4
_LVOOpenLibrary EQU -552
_LVOCloseLibrary EQU -414
_LVOOutput      EQU -60
_LVOWrite       EQU -48

; Custom hardware registers
CIAAPRA         EQU $BFE001
SPR_PTR_H       EQU $DFF820
SPR_PTR_L       EQU $DFF822
SPR_CTRL        EQU $DFF824
SPR_PAL_IDX     EQU $DFF826
SPR_PAL_HI      EQU $DFF828
SPR_PAL_LO      EQU $DFF82A
SPR_STATUS      EQU $DFF82C
SPR_UL_ADDR     EQU $DFF83C
SPR_UL_DATA     EQU $DFF83E

; DDR3 Layout
RAMP_ADDR       EQU $00000000
DESC_ADDR       EQU $00000200
SPR0_ADDR       EQU $00001000   ; +0  (RED)
SPR1_ADDR       EQU $00002008   ; +8  (GREEN)
SPR2_ADDR       EQU $00003010   ; +16 (BLUE)
SPR3_ADDR       EQU $00004018   ; +24 (YELLOW)

start:
    MOVEM.L D0-D7/A0-A6,-(SP)

    ; Open dos.library (Rule 2: always load SysBase in A6)
    MOVE.L  SysBase.W,A6
    LEA     DosName(PC),A1
    MOVEQ   #0,D0
    JSR     _LVOOpenLibrary(A6)
    MOVE.L  D0,DosBase
    BEQ.W   .exit

    MOVE.L  DosBase,A6
    JSR     _LVOOutput(A6)
    MOVE.L  D0,OutHandle

    ; Print banner
    LEA     MsgBanner(PC),A0
    BSR.W   PrintStr

    ; --- TEST 1: Check Option-B capability bit ---
    MOVE.W  SPR_UL_DATA,D2
    MOVE.W  SPR_STATUS,D3
    LEA     MsgCap(PC),A0
    BSR.W   PrintStr
    MOVE.W  D2,D0
    BSR.W   PrintHex16
    LEA     MsgStat(PC),A0
    BSR.W   PrintStr
    MOVE.W  D3,D0
    BSR.W   PrintHex16
    LEA     MsgNL(PC),A0
    BSR.W   PrintStr

    BTST    #0,D2
    BNE.S   .cap_ok
    LEA     MsgNoCap(PC),A0
    BSR.W   PrintStr
    BRA.W   .wait_lmb

.cap_ok:
    ; --- TEST 2: 64-byte ramp upload + ul_busy/ul_done handshake ---
    MOVEQ   #0,D7               ; max poll count
    CLR.W   TimeoutCnt
    MOVE.L  #RAMP_ADDR,D0
    BSR.W   UL_SetAddr
    MOVEQ   #7,D6               ; 8 qwords = 64 bytes
    MOVEQ   #0,D5               ; byte counter
.ramp_loop:
    ; word 0..3 big-endian: (d5,d5+1), (d5+2,d5+3), (d5+4,d5+5), (d5+6,d5+7)
    MOVEQ   #3,D4
.ramp_w:
    MOVE.W  D5,D0
    LSL.W   #8,D0
    ADDQ.W  #1,D5
    OR.W    D5,D0
    ADDQ.W  #1,D5
    MOVE.W  D0,SPR_UL_DATA
    DBF     D4,.ramp_w
    BSR.W   UL_WaitDone
    CMP.W   D7,D0
    BLS.S   .no_new_max
    MOVE.W  D0,D7
.no_new_max:
    DBF     D6,.ramp_loop

    LEA     MsgRamp(PC),A0
    BSR.W   PrintStr
    MOVE.W  D7,D0
    BSR.W   PrintHex16
    LEA     MsgTo(PC),A0
    BSR.W   PrintStr
    MOVE.W  TimeoutCnt,D0
    BSR.W   PrintHex16
    LEA     MsgNL(PC),A0
    BSR.W   PrintStr

    ; --- TEST 3: Upload 4x 64x48 CLUT8 sprites at +0, +8, +16, +24 ---
    LEA     MsgUpload(PC),A0
    BSR.W   PrintStr

    MOVE.L  #SPR0_ADDR,D0
    MOVEQ   #1,D1               ; RED
    BSR.W   UploadBoxSprite

    MOVE.L  #SPR1_ADDR,D0
    MOVEQ   #2,D1               ; GREEN
    BSR.W   UploadBoxSprite

    MOVE.L  #SPR2_ADDR,D0
    MOVEQ   #3,D1               ; BLUE
    BSR.W   UploadBoxSprite

    MOVE.L  #SPR3_ADDR,D0
    MOVEQ   #4,D1               ; YELLOW
    BSR.W   UploadBoxSprite

    ; --- TEST 4: Upload descriptor list at $00000200 ---
    MOVE.L  #DESC_ADDR,D0
    BSR.W   UL_SetAddr
    LEA     DescList(PC),A0
    MOVEQ   #9,D6               ; 5 descriptors * 16B = 80B = 10 qwords = 40 words
.desc_q:
    MOVE.W  (A0)+,SPR_UL_DATA
    MOVE.W  (A0)+,SPR_UL_DATA
    MOVE.W  (A0)+,SPR_UL_DATA
    MOVE.W  (A0)+,SPR_UL_DATA
    BSR.W   UL_WaitDone
    DBF     D6,.desc_q

    ; --- Program Sprite Palette (indices 0..5) ---
    MOVE.W  #0,SPR_PAL_IDX
    MOVE.W  #$0000,SPR_PAL_HI   ; idx 0: transparent/black
    MOVE.W  #$0000,SPR_PAL_LO
    MOVE.W  #$00FF,SPR_PAL_HI   ; idx 1: RED    (#FF2020)
    MOVE.W  #$2020,SPR_PAL_LO
    MOVE.W  #$0020,SPR_PAL_HI   ; idx 2: GREEN  (#20FF20)
    MOVE.W  #$FF20,SPR_PAL_LO
    MOVE.W  #$0020,SPR_PAL_HI   ; idx 3: BLUE   (#2080FF)
    MOVE.W  #$80FF,SPR_PAL_LO
    MOVE.W  #$00FF,SPR_PAL_HI   ; idx 4: YELLOW (#FFE020)
    MOVE.W  #$E020,SPR_PAL_LO
    MOVE.W  #$00FF,SPR_PAL_HI   ; idx 5: WHITE  (#FFFFFF)
    MOVE.W  #$FFFF,SPR_PAL_LO

    ; --- Enable Sprite Engine (pointer = DESC_ADDR, ctrl = $0009) ---
    MOVE.L  #DESC_ADDR,D0
    SWAP    D0
    MOVE.W  D0,SPR_PTR_H
    SWAP    D0
    MOVE.W  D0,SPR_PTR_L
    MOVE.W  #$0009,SPR_CTRL

    LEA     MsgDone(PC),A0
    BSR.W   PrintStr

.wait_lmb:
    BTST    #6,CIAAPRA          ; Left mouse button (active low)
    BNE.S   .wait_lmb

    ; Disable Sprite Engine cleanly
    MOVE.W  #$0000,SPR_CTRL

    MOVE.L  DosBase,A1
    MOVE.L  SysBase.W,A6
    JSR     _LVOCloseLibrary(A6)
.exit:
    MOVEM.L (SP)+,D0-D7/A0-A6
    MOVEQ   #0,D0
    RTS

; -----------------------------------------------------------------------------
; UL_SetAddr: D0.L = 30-bit DDR3 byte address (8-byte aligned)
; -----------------------------------------------------------------------------
UL_SetAddr:
    TST.W   SPR_UL_ADDR         ; Read resets ul_phase <= 0
    SWAP    D0
    MOVE.W  D0,SPR_UL_ADDR      ; High word (addr[29:16])
    SWAP    D0
    MOVE.W  D0,SPR_UL_ADDR      ; Low word  (addr[15:0])
    RTS

; -----------------------------------------------------------------------------
; UL_WaitDone: polls SPR_UL_DATA until busy(3)=0 & done(4)=1 (or timeout)
; Returns D0.W = poll count
; -----------------------------------------------------------------------------
UL_WaitDone:
    MOVEQ   #0,D0
    MOVE.W  #4095,D1
.poll:
    ADDQ.W  #1,D0
    MOVE.W  SPR_STATUS,D2
    BTST    #3,D2               ; busy? (SPR_STATUS[3])
    BNE.S   .next
    BTST    #4,D2               ; done? (SPR_STATUS[4])
    BNE.S   .ok
.next:
    DBF     D1,.poll
    ADDQ.W  #1,TimeoutCnt
.ok:
    RTS

; -----------------------------------------------------------------------------
; UploadBoxSprite: D0.L = DDR3 byte addr, D1.B = fill color index (1..4)
; Uploads 64x48 CLUT8 (8 x 8-byte blocks per row, 48 rows = 3072 bytes)
; Border (row 0, row 47, col 0, col 63) = color 5 (WHITE)
; -----------------------------------------------------------------------------
UploadBoxSprite:
    MOVEM.L D2-D7,-(SP)
    MOVE.B  D1,D5               ; fill byte
    BSR.W   UL_SetAddr

    ; Build fill word (fill,fill) in D3
    MOVE.B  D5,D3
    LSL.W   #8,D3
    MOVE.B  D5,D3
    ; Build left-edge word (white,fill) in D4
    MOVE.W  #$0500,D4
    MOVE.B  D5,D4
    ; Build right-edge word (fill,white) in D2
    MOVE.B  D5,D2
    LSL.W   #8,D2
    MOVE.B  #$05,D2

    MOVEQ   #0,D7               ; row 0..47
.row_loop:
    ; Top or bottom border row -> all white ($0505)
    TST.W   D7
    BEQ.S   .border_row
    CMPI.W  #47,D7
    BEQ.S   .border_row

    ; Interior row: 8 qwords (blocks 0..7)
    ; Block 0: (W,F), (F,F), (F,F), (F,F)
    MOVE.W  D4,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    BSR.W   UL_WaitDone

    ; Blocks 1..6: all (F,F)
    MOVEQ   #5,D6
.mid_blk:
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    BSR.W   UL_WaitDone
    DBF     D6,.mid_blk

    ; Block 7: (F,F), (F,F), (F,F), (F,W)
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D3,SPR_UL_DATA
    MOVE.W  D2,SPR_UL_DATA
    BSR.W   UL_WaitDone
    BRA.S   .next_row

.border_row:
    MOVEQ   #7,D6
.b_blk:
    MOVE.W  #$0505,SPR_UL_DATA
    MOVE.W  #$0505,SPR_UL_DATA
    MOVE.W  #$0505,SPR_UL_DATA
    MOVE.W  #$0505,SPR_UL_DATA
    BSR.W   UL_WaitDone
    DBF     D6,.b_blk

.next_row:
    ADDQ.W  #1,D7
    CMPI.W  #48,D7
    BLT.W   .row_loop

    MOVEM.L (SP)+,D2-D7
    RTS

; -----------------------------------------------------------------------------
; Print helpers (DOSBase in A6)
; -----------------------------------------------------------------------------
PrintStr:
    MOVEM.L D0-D3/A0-A1/A6,-(SP)
    MOVE.L  OutHandle,D1
    BEQ.S   .ps_done
    MOVE.L  A0,D2
    MOVEQ   #0,D3
.ps_len:
    TST.B   (A0)+
    BEQ.S   .ps_go
    ADDQ.L  #1,D3
    BRA.S   .ps_len
.ps_go:
    MOVE.L  DosBase,A6
    JSR     _LVOWrite(A6)
.ps_done:
    MOVEM.L (SP)+,D0-D3/A0-A1/A6
    RTS

PrintHex16:
    MOVEM.L D0-D3/A0,-(SP)
    LEA     HexBuf(PC),A0
    MOVE.W  D0,D2
    MOVEQ   #3,D3
.ph_lp:
    ROL.W   #4,D2
    MOVEQ   #$0F,D1
    AND.W   D2,D1
    MOVE.B  HexTab(PC,D1.W),(A0)+
    DBF     D3,.ph_lp
    CLR.B   (A0)
    LEA     HexBuf(PC),A0
    BSR.S   PrintStr
    MOVEM.L (SP)+,D0-D3/A0
    RTS

; -----------------------------------------------------------------------------
; Data (Chip/Code safe, 4x 64x48 CLUT8 descriptors + zero sentinel)
; Format per descriptor (16 bytes):
;   y(16), x(16), ptr(32), height(16), width_b(8), fmt(8), prio(8), alpha(8), ctrl(16)
;   fmt=7 (CLUT8), width_b=8 (64px), prio=10, alpha=$FF, ctrl=0
; -----------------------------------------------------------------------------
    EVEN
DescList:
    DC.W    80,88
    DC.L    SPR0_ADDR
    DC.W    48,$0807,$0AFF,$0000

    DC.W    80,160
    DC.L    SPR1_ADDR
    DC.W    48,$0807,$0AFF,$0000

    DC.W    80,232
    DC.L    SPR2_ADDR
    DC.W    48,$0807,$0AFF,$0000

    DC.W    80,304
    DC.L    SPR3_ADDR
    DC.W    48,$0807,$0AFF,$0000

    ; Zero sentinel
    DC.L    0,0,0,0

HexTab:     DC.B "0123456789ABCDEF"
DosName:    DC.B "dos.library",0
MsgBanner:  DC.B 10,"=== DDR3 Option-B Upload & Alignment Test ===",10,0
MsgCap:     DC.B "UL_REG=$",0
MsgStat:    DC.B " STATUS=$",0
MsgNoCap:   DC.B "FAIL: ext_wr_cap=0 (not a DDR3 build?)",10,0
MsgRamp:    DC.B "RAMP OK  max_poll=$",0
MsgTo:      DC.B " timeouts=$",0
MsgUpload:  DC.B "Uploading 4x 64x48 CLUT8 (+0/+8/+16/+24)...",10,0
MsgDone:    DC.B "DONE! Expect: [RED +0] [GRN +8] [BLU +16] [YEL +24]",10
            DC.B "Click Left Mouse Button to exit.",10,0
MsgNL:      DC.B 10,0

    EVEN
DosBase:    DC.L 0
OutHandle:  DC.L 0
TimeoutCnt: DC.W 0
HexBuf:     DS.B 8

    END
