; ==============================================================================
; NanoMig 85.59MHz Sprite Engine v2 + 32-Channel Audio Engine ($DFF400)
; OUTRUN CIRCUIT EDITION (SpriteRoadAudio.hdf v2)
;
; Graphics (85.59MHz Hardware Sprite Engine, SPR_CTRL = $0009 Y-Sorted):
;   - 2x Parallax Synthwave Sunset Sky + Mountains (320x80 @ 2x X-scale)
;   - 20x Curved Road Depth Slices (320x4 = 1024B EXACT Pattern-Cache fit!,
;     4x X-scale x 2x Y-scale) with 512-segment closed-loop circuit + Finish Line
;   - Player Ferrari Sports Car (128x64 @ 2x X-scale, 3 steering poses + shadow)
;   - Roadside Palms, Neon Billboards, Curve Chevrons + Overtakeable Rival Car
;   - [TAB] Stress Mode (36 / 68 / 100 / 126 sprites) + Live Telemetry HUD
;   - Auto-Drive around circuit + [Left/Right] Steer, [Up/Down] Speed, [RMB/ESC] Exit
;
; Audio (32-Channel 16-Bit Big-Endian PCM Hardware Audio Engine $DFF400):
;   - V0-V1  : Stereo Detuned Synthwave Lead + Biquad LP Sweep
;   - V2-V3  : 24dB Moog-Cascaded Acid Bassline (V2 $2181 -> V3 $0581 Post-Cascade)
;   - V4-V7  : 4-Voice Stereo Warm Pad Chords (Dm7 - Bbmaj7 - C - Am7)
;   - V8-V10 : 16-Bit One-Shot PCM Drum Kit (80s Kick, Gated Snare, 16th Hi-Hat)
;   - V11-V12: Dual V12 Sports Car Engine with 5-Speed Gear Shift RPM + Biquad LP
;   - V13    : Hardware Ring-Modulated ($1181) Turbocharger Whine
;   - V14    : Slew-Rate-Limited Tire Screech in Sharp Curves
;   - V15-V16: Stereo Lead Echo / Delay Tails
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

VPOSR           EQU $DFF004
POTGOR          EQU $DFF016
CIAA_SDR        EQU $BFEC01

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
_LVOWaitTOF     EQU -270
_LVOSetRGB4      EQU -288
_LVORectFill     EQU -306
_LVOSetAPen      EQU -342

sc_ViewPort      EQU 44
sc_RastPort      EQU 84

MAX_SPRITES      EQU 128
NUM_ROAD_SLICES  EQU 20
NUM_OBJS         EQU 12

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

                ; Open 640x256 PAL Hires non-interlace 4-color screen
                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup

                ; Set 4-color screen palette:
                ; 0 = Deep Midnight Navy, 1 = White, 2 = Gold/Yellow, 3 = Grass Green (curve verge fallback)
                MOVE.L  D0,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #1,D1
                MOVEQ   #1,D2
                MOVEQ   #4,D3
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #1,D0
                MOVEQ   #15,D1
                MOVEQ   #15,D2
                MOVEQ   #15,D3
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #2,D0
                MOVEQ   #15,D1
                MOVEQ   #13,D2
                MOVEQ   #2,D3
                JSR     _LVOSetRGB4(A6)
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #3,D0
                MOVEQ   #2,D1
                MOVEQ   #8,D2
                MOVEQ   #3,D3
                JSR     _LVOSetRGB4(A6)

                ; Paint bottom road area (y=96..255) with Grass Green (pen 3) so sharp curves never show black edges
                LEA     sc_RastPort(A2),A1
                MOVEQ   #3,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #96,D1
                MOVE.L  #639,D2
                MOVE.L  #255,D3
                JSR     _LVORectFill(A6)

                ; Allocate 32-byte-aligned Chip-RAM block for all sprites, descriptors & 16-bit PCM audio
                MOVE.L  4.W,A6
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)+64,D0
                MOVEQ   #2,D1                   ; MEMF_CHIP
                JSR     _LVOAllocMem(A6)
                MOVE.L  D0,RawChipPtr
                BEQ     .cleanup

                ADDI.L  #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,ChipBase

                ; Copy SpriteBlobStart..SpriteBlobEnd into Chip-RAM
                LEA     SpriteBlobStart,A0
                MOVE.L  D0,A1
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)/4-1,D1
.copy_blob:
                MOVE.L  (A0)+,(A1)+
                SUBQ.L  #1,D1
                BPL.S   .copy_blob

                ; Compute relocated Chip-RAM pointers
                MOVE.L  ChipBase,D7
                SUB.L   #SpriteBlobStart,D7     ; D7 = relocation delta

                MOVE.L  #DescBufA,D0
                ADD.L   D7,D0
                MOVE.L  D0,DescPtrA
                MOVE.L  #DescBufB,D0
                ADD.L   D7,D0
                MOVE.L  D0,DescPtrB

                MOVE.L  #SprSkyL,D0
                ADD.L   D7,D0
                MOVE.L  D0,SkyLPtr
                MOVE.L  #SprSkyR,D0
                ADD.L   D7,D0
                MOVE.L  D0,SkyRPtr

                ; Relocate RoadPhasePtrs (5 entries)
                LEA     RoadPhasePtrs,A0
                MOVEQ   #4,D1
.rel_road:
                ADD.L   D7,(A0)+
                DBF     D1,.rel_road

                ; Relocate Player Car pointers (3 poses)
                LEA     CarPosePtrs,A0
                MOVEQ   #2,D1
.rel_car:
                ADD.L   D7,(A0)+
                DBF     D1,.rel_car

                ; Relocate Scenery Mipmap tables (4 tables x 3 mipmaps = 12 pointers)
                LEA     PalmMipPtrs,A0
                MOVEQ   #11,D1
.rel_mip:
                ADD.L   D7,(A0)+
                DBF     D1,.rel_mip

                ; Relocate Audio PCM pointers (8 entries)
                LEA     AudioPtrTable,A0
                MOVEQ   #7,D1
.rel_aud:
                ADD.L   D7,(A0)+
                DBF     D1,.rel_aud

                ; Upload 256-color palette to Hardware Sprite Engine ($DFF826..$DFF82A)
                MOVE.W  #0,SPR_PAL_ADDR
                LEA     PaletteData,A0
                MOVE.W  #255,D1
.pal_loop:
                MOVE.W  (A0)+,SPR_PAL_DATA_H
                MOVE.W  (A0)+,SPR_PAL_DATA_L
                DBF     D1,.pal_loop

                ; Initialize gameplay & audio state
                CLR.L   FrameCnt
                CLR.W   BufToggle
                CLR.W   StressStage
                CLR.W   TabLock
                CLR.W   TrackPos
                MOVE.W  #1,LapNum
                MOVE.W  #210,CarSpeed
                CLR.W   PlayerOffX
                CLR.W   SteerDir
                CLR.W   SkyScroll
                CLR.W   SeqStep
                CLR.W   SeqTick
                CLR.W   ScreechVol
                CLR.W   RivalT

                BSR     Init_Circuit_Audio
                BSR     Draw_Top_Bar

; ------------------------------------------------------------------------------
; Main Endless 50 Hz PAL Loop
; ------------------------------------------------------------------------------
.main_loop:
                ; Advance track position & lap counter based on CarSpeed
                MOVE.W  CarSpeed,D0
                LSR.W   #6,D0                   ; 2..4 sub-steps
                ADD.W   D0,TrackSub
                CMPI.W  #8,TrackSub
                BLT.S   .no_seg_adv
                SUBI.W  #8,TrackSub
                MOVE.W  TrackPos,D1
                ADDQ.W  #1,D1
                CMPI.W  #512,D1
                BLT.S   .track_ok
                MOVEQ   #0,D1
                ADDQ.W  #1,LapNum
                CMPI.W  #100,LapNum
                BLT.S   .track_ok
                MOVE.W  #1,LapNum
.track_ok:
                MOVE.W  D1,TrackPos
.no_seg_adv:
                ; Lookup signed curve value (-60..+48) from 512-entry closed-loop CircuitTable
                MOVE.W  TrackPos,D0
                ADD.W   D0,D0
                LEA     CircuitTable,A0
                MOVE.W  (A0,D0.W),D1            ; D1 = CurCurve (signed)
                MOVE.W  D1,CurCurve

                ; Scroll parallax sky smoothly with curve
                MOVE.W  D1,D2
                ASR.W   #3,D2
                SUB.W   D2,SkyScroll
                ANDI.W  #$03FF,SkyScroll        ; 0..1023 wrap

                ; Read keyboard for manual steering (Left=$4F, Right=$4E, Up=$4C, Down=$4D)
                CLR.W   SteerDir
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$4F,D0                 ; Left arrow
                BNE.S   .chk_right
                MOVE.W  #-1,SteerDir
                SUBI.W  #10,PlayerOffX
                BRA.S   .steer_clamp
.chk_right:
                CMPI.B  #$4E,D0                 ; Right arrow
                BNE.S   .auto_steer
                MOVE.W  #1,SteerDir
                ADDI.W  #10,PlayerOffX
                BRA.S   .steer_clamp
.auto_steer:
                ; Smooth auto-pilot: lean car visually into upcoming curve & center gently
                MOVE.W  CurCurve,D2
                CMPI.W  #14,D2
                BLT.S   .chk_auto_l
                MOVE.W  #1,SteerDir
                BRA.S   .recenter
.chk_auto_l:
                CMPI.W  #-14,D2
                BGT.S   .recenter
                MOVE.W  #-1,SteerDir
.recenter:
                MOVE.W  PlayerOffX,D2
                BEQ.S   .steer_clamp
                BGT.S   .dec_off
                ADDQ.W  #4,D2
                BRA.S   .save_off
.dec_off:
                SUBQ.W  #4,D2
.save_off:
                MOVE.W  D2,PlayerOffX
.steer_clamp:
                CMPI.W  #-140,PlayerOffX
                BGE.S   .clamp_hi
                MOVE.W  #-140,PlayerOffX
.clamp_hi:
                CMPI.W  #140,PlayerOffX
                BLE.S   .chk_spd_keys
                MOVE.W  #140,PlayerOffX
.chk_spd_keys:
                CMPI.B  #$4C,D0                 ; Up arrow = Accelerate
                BNE.S   .chk_down
                ADDI.W  #3,CarSpeed
                CMPI.W  #295,CarSpeed
                BLE.S   .spd_done
                MOVE.W  #295,CarSpeed
                BRA.S   .spd_done
.chk_down:
                CMPI.B  #$4D,D0                 ; Down arrow = Brake
                BNE.S   .auto_spd
                SUBI.W  #4,CarSpeed
                CMPI.W  #120,CarSpeed
                BGE.S   .spd_done
                MOVE.W  #120,CarSpeed
                BRA.S   .spd_done
.auto_spd:
                ; Dynamic cruise speed: faster on straights (268), slightly slower in hairpins (195)
                MOVE.W  CurCurve,D2
                BPL.S   .abs_c
                NEG.W   D2
.abs_c:
                MOVE.W  #268,D3
                SUB.W   D2,D3                   ; Target speed = 268 - |curve|
                CMP.W   CarSpeed,D3
                BEQ.S   .spd_done
                BGT.S   .inc_auto_s
                SUBQ.W  #1,CarSpeed
                BRA.S   .spd_done
.inc_auto_s:
                ADDQ.W  #1,CarSpeed
.spd_done:
                ; Select inactive descriptor buffer
                TST.W   BufToggle
                BNE.S   .use_buf_b
                MOVE.L  DescPtrA,A5
                BRA.S   .buf_ready
.use_buf_b:
                MOVE.L  DescPtrB,A5
.buf_ready:
                MOVE.L  A5,A4                   ; A4 = descriptor write cursor
                CLR.W   EmittedSprCnt

                ; --------------------------------------------------------------
                ; 1) 2x Parallax Sunset Sky + Mountains (vpos=60, h=80, 2x X-scale)
                ; --------------------------------------------------------------
                MOVE.W  SkyScroll,D2
                LSR.W   #1,D2                   ; 0..511 ticks shift
                MOVE.W  #180,D3
                SUB.W   D2,D3                   ; Left sky hpos (can wrap seamlessly)

                ; Sky Left
                MOVE.W  #60,(A4)+               ; vpos (y=16)
                MOVE.W  D3,(A4)+                ; hpos
                MOVE.L  SkyLPtr,(A4)+           ; data_ptr
                MOVE.W  #80,(A4)+               ; height
                MOVE.B  #32,(A4)+               ; width_b (32*10 = 320 px)
                MOVE.B  #22,(A4)+               ; fmt = 22
                MOVE.B  #$20,(A4)+              ; prio = $20 (Sky)
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0001,(A4)+            ; ctrl = 2x X-scale (640 ticks wide)

                ; Sky Right (directly adjacent +640 ticks)
                ADDI.W  #640,D3
                MOVE.W  #60,(A4)+
                MOVE.W  D3,(A4)+
                MOVE.L  SkyRPtr,(A4)+
                MOVE.W  #80,(A4)+
                MOVE.B  #32,(A4)+
                MOVE.B  #22,(A4)+
                MOVE.B  #$20,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0001,(A4)+

                ; Third wrap tile if SkyScroll pushed right edge inside 1460
                ADDI.W  #640,D3
                CMPI.W  #1460,D3
                BGE.S   .sky_done
                MOVE.W  #60,(A4)+
                MOVE.W  D3,(A4)+
                MOVE.L  SkyLPtr,(A4)+
                MOVE.W  #80,(A4)+
                MOVE.B  #32,(A4)+
                MOVE.B  #22,(A4)+
                MOVE.B  #$20,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0001,(A4)+
                ADDQ.W  #1,EmittedSprCnt
.sky_done:
                ADDQ.W  #2,EmittedSprCnt

                ; --------------------------------------------------------------
                ; 2) 20x Curved Road Depth Slices (1024B EXACT Pattern-Cache fit!)
                ;    vpos = 140..292, height = 4 @ 2x Y-scale (= 8 lines), 4x X-scale (= 1280 ticks)
                ; --------------------------------------------------------------
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #3,D0
                LSL.W   #2,D0
                LEA     RoadPhasePtrs,A0
                MOVE.L  (A0,D0.W),A2            ; A2 = base of normal road slices
                MOVE.L  RoadPhasePtrs+16,A3     ; A3 = base of checkered finish slices

                LEA     SliceCurveWTab,A0
                MOVE.W  #140,D2                 ; D2 = vpos (y=96)
                MOVEQ   #0,D7                   ; slice index 0..19
.road_loop:
                ; curve_shift = (CurCurve * SliceCurveWTab[s]) >> 5
                MOVE.W  (A0)+,D3                ; weight (0..256)
                MOVE.W  CurCurve,D4
                MULS.W  D3,D4
                ASR.L   #5,D4                   ; D4 = signed hpos curve offset
                MOVE.W  #180,D5
                ADD.W   D4,D5
                SUB.W   PlayerOffX,D5           ; D5 = slice hpos

                ; Show Checkered Start/Finish Line when TrackPos == slice_idx (0..19)
                MOVE.L  A2,D6
                CMP.W   TrackPos,D7
                BNE.S   .use_norm_slice
                MOVE.L  A3,D6                   ; Checkered finish line rushes under car!
.use_norm_slice:
                MOVE.W  D2,(A4)+                ; vpos
                MOVE.W  D5,(A4)+                ; hpos
                MOVE.L  D6,(A4)+                ; data_ptr (1024B aligned!)
                MOVE.W  #4,(A4)+                ; height = 4 (4*32 = 128 words = 1024B!)
                MOVE.B  #32,(A4)+               ; width_b = 32 (320 px)
                MOVE.B  #22,(A4)+               ; fmt = 22
                MOVE.B  #$40,(A4)+              ; prio = $40 (Road)
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$000A,(A4)+            ; ctrl = 4x X-scale ($0002) + 2x Y-scale ($0008)

                ADDQ.W  #8,D2                   ; next slice +8 screen lines
                ADDA.W  #1024,A2
                ADDA.W  #1024,A3
                ADDQ.W  #1,D7
                CMPI.W  #NUM_ROAD_SLICES,D7
                BLT.S   .road_loop
                ADDI.W  #NUM_ROAD_SLICES,EmittedSprCnt

                ; --------------------------------------------------------------
                ; 3) Roadside Scenery + Rival Car (all follow CurCurve!)
                ;    StressStage 0 = 12 full mipmaps + rival (36 spr)
                ;    StressStage 1/2/3 = Pattern-Cache 4-strip tiles (68 / 100 / 126 spr)
                ; --------------------------------------------------------------
                LEA     ObjTable,A2
                LEA     PerspTableSmooth,A3
                MOVEQ   #0,D0
                MOVE.W  StressStage,D0
                ANDI.W  #3,D0
                ADD.W   D0,D0
                LEA     StageObjCounts,A0
                MOVE.W  (A0,D0.W),D7            ; 12, 11, 19, 25 objects
                SUBQ.W  #1,D7
.obj_loop:
                CMPA.L  #ObjTableEnd,A2
                BLO.S   .obj_ptr_ok
                LEA     ObjTable,A2
.obj_ptr_ok:
                MOVEQ   #0,D0
                MOVE.W  (A2),D0                 ; t (0..255)
                TST.W   StressStage
                BEQ.S   .t_ready
                MOVE.W  D7,D1
                MULU.W  #23,D1
                ADD.W   D1,D0
                ANDI.W  #$00FF,D0
.t_ready:
                MOVE.W  D0,D1
                LSL.W   #4,D1                   ; * 16B per PerspTableSmooth entry
                LEA     (A3,D1.W),A1

                MOVE.W  (A1)+,D2                ; +0.W vpos
                MOVE.W  (A1)+,D3                ; +2.W x_off_ticks
                MOVE.W  (A1)+,D4                ; +4.W half_w_ticks
                MOVE.W  (A1)+,D5                ; +6.W ctrl_word

                ; Compute curved road center at this depth: center = 820 + (CurCurve * curve_w)>>5 - PlayerOffX
                MOVE.W  4(A1),D1                ; +12.W curve_weight (0..256)
                MOVE.W  CurCurve,D6
                MULS.W  D1,D6
                ASR.L   #5,D6
                ADDI.W  #820,D6
                SUB.W   PlayerOffX,D6

                ; Apply side: 0=Left, 1=Right, 2=Rival on right lane
                MOVE.W  2(A2),D1
                BEQ.S   .side_l
                CMPI.W  #1,D1
                BEQ.S   .side_r
                ; Rival car inside road right lane (+road_hw/3)
                LSR.W   #2,D3
                ADD.W   D3,D6
                BRA.S   .center_done
.side_l:
                SUB.W   D3,D6
                BRA.S   .center_done
.side_r:
                ADD.W   D3,D6
.center_done:
                SUB.W   D4,D6                   ; hpos = center - half_w

                MOVE.L  4(A2),A0                ; A0 = mip_table_ptr
                TST.W   StressStage
                BNE.S   .emit_cached_tiles

                ; Normal Mode: Full Mipmap Sprite
                MOVEQ   #0,D1
                MOVE.B  3(A1),D1                ; +11.B size_idx (0..2)
                LSL.W   #2,D1
                MOVE.W  D2,(A4)+                ; vpos
                MOVE.W  D6,(A4)+                ; hpos
                MOVE.L  (A0,D1.W),(A4)+         ; data_ptr
                MOVE.W  (A1)+,(A4)+             ; height
                MOVE.B  (A1)+,(A4)+             ; width_b
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$C0,(A4)+              ; prio = $C0
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  D5,(A4)+                ; ctrl
                ADDQ.W  #1,EmittedSprCnt
                BRA.S   .obj_next

.emit_cached_tiles:
                ; Stress Mode: Split 64x64 sprite into 4 x (64x16 = 1024B) Pattern-Cache tiles
                MOVE.L  (A0),D3
                MOVE.W  D5,D1
                LSR.W   #3,D1
                ANDI.W  #7,D1
                ADD.W   D1,D1
                LEA     StripStepYTab,A0
                MOVE.W  (A0,D1.W),D4
                MOVEQ   #3,D1
.strip_loop:
                MOVE.W  D2,(A4)+
                MOVE.W  D6,(A4)+
                MOVE.L  D3,(A4)+
                MOVE.W  #16,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$C0,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  D5,(A4)+
                ADD.W   D4,D2
                ADDI.L  #1024,D3
                DBF     D1,.strip_loop
                ADDQ.W  #4,EmittedSprCnt

.obj_next:
                ; Advance object t proportional to speed (only once per ObjTable entry)
                TST.W   StressStage
                BEQ.S   .adv_t
                CMPI.W  #NUM_OBJS,D7
                BGE.S   .skip_adv
.adv_t:
                MOVE.W  (A2),D0
                CMPI.W  #2,2(A2)                ; Rival car moves slower relative to player
                BNE.S   .adv_scenery
                ADDQ.W  #1,D0
                BRA.S   .adv_store
.adv_scenery:
                MOVE.W  CarSpeed,D1
                LSR.W   #6,D1                   ; 2..4 per frame
                ADD.W   D1,D0
.adv_store:
                ANDI.W  #$00FF,D0
                MOVE.W  D0,(A2)
.skip_adv:
                ADDQ.L  #8,A2
                DBF     D7,.obj_loop

                ; --------------------------------------------------------------
                ; 4) Player Ferrari Sports Car split into 8 x (128x8 = 1024B Pattern Cache!)
                ;    Emitted at vpos = 236..292 AFTER Road Slices (stable sort keeps Car ON TOP!)
                ; --------------------------------------------------------------
                MOVE.W  SteerDir,D0
                ADDQ.W  #1,D0                   ; 0=Left, 1=Center, 2=Right
                LSL.W   #2,D0
                LEA     CarPosePtrs,A0
                MOVE.L  (A0,D0.W),D4

                MOVE.W  #692,D2                 ; Centered: 820 - 128 = 692
                MOVE.W  SteerDir,D3
                ASL.W   #3,D3
                ADD.W   D3,D2

                MOVE.W  #236,D1
                MOVEQ   #7,D7
.car_strip_loop:
                MOVE.W  D1,(A4)+                ; vpos (236, 244, ..., 292)
                MOVE.W  D2,(A4)+                ; hpos
                MOVE.L  D4,(A4)+                ; data_ptr (+1024B per strip)
                MOVE.W  #8,(A4)+                ; height = 8 (1024B Pattern Cache!)
                MOVE.B  #16,(A4)+               ; width_b = 16 (128 px)
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$F0,(A4)+              ; prio = $F0
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0601,(A4)+            ; ctrl = BLEND=11 + 2x X-scale
                ADDQ.W  #8,D1
                ADDI.L  #1024,D4
                DBF     D7,.car_strip_loop
                ADDQ.W  #8,EmittedSprCnt

                ; Write Sentinel (height = 0)
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+

                ; Y-Sort all emitted descriptors (Comb-Sort + Insertion-Sort for SPR_CTRL=$0009)
                MOVE.W  EmittedSprCnt,D7
                MOVE.W  D7,CurTotalSpr
                BSR     Sort_Descriptors

                ; Swap descriptor pointer atomically in VBlank
                BSR     WaitField
                MOVE.L  A5,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL         ; engine_en=1, y_sorted_en=1
                EORI.W  #1,BufToggle
                ADDQ.L  #1,FrameCnt

                ; Update 32-Channel Synthwave Sequencer + V12 Engine + Turbo + Tire Screech
                BSR     Update_Circuit_Audio

                ; Update HUD Top Bar every 8 frames
                MOVE.L  FrameCnt,D0
                ANDI.W  #7,D0
                BNE.S   .chk_exit
                BSR     Draw_Top_Bar

.chk_exit:
                BTST    #2,POTGOR               ; RMB = Exit
                BEQ     .done_demo

                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$45,D0                 ; ESC = Exit
                BEQ     .done_demo
                CMPI.B  #$42,D0                 ; TAB = Cycle Stress Stage
                BNE.S   .tab_rel
                TST.W   TabLock
                BNE     .main_loop
                MOVE.W  #1,TabLock
                MOVE.W  StressStage,D1
                ADDQ.W  #1,D1
                ANDI.W  #3,D1
                MOVE.W  D1,StressStage
                BRA     .main_loop
.tab_rel:
                CLR.W   TabLock
                BRA     .main_loop

.done_demo:
                MOVE.W  #0,SPR_CTRL
                BSR     Silence_All_Voices
                BSR     WaitField

.cleanup:
                MOVE.L  RawChipPtr,D0
                BEQ.S   .no_free
                MOVE.L  D0,A1
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)+64,D0
                MOVE.L  4.W,A6
                JSR     _LVOFreeMem(A6)
.no_free:
                MOVE.L  ScreenPtr,D0
                BEQ.S   .no_scr
                MOVE.L  D0,A0
                MOVE.L  IntBase,A6
                JSR     _LVOCloseScreen(A6)
.no_scr:
                MOVE.L  GfxBase,D0
                BEQ.S   .no_gfx
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.no_gfx:
                MOVE.L  IntBase,D0
                BEQ.S   .exit
                MOVE.L  D0,A1
                MOVE.L  4.W,A6
                JSR     _LVOCloseLibrary(A6)
.exit:
                MOVEM.L (SP)+,D2-D7/A2-A6
                MOVEQ   #0,D0
                RTS

; ==============================================================================
; Fast Comb-Sort + Insertion-Sort on 16-Byte Descriptors (by +0.W vpos)
; Input: A5 = buffer base, D7 = sprite count
; ==============================================================================
Sort_Descriptors:
                MOVEM.L D0-D7/A0-A3,-(SP)
                CMPI.W  #2,D7
                BLT     .sd_done
                MOVE.W  D7,D6                   ; gap = N
.comb_loop:
                LSR.W   #1,D6
                CMPI.W  #1,D6
                BLE.S   .ins_sort
                MOVE.W  D7,D5
                SUB.W   D6,D5
                SUBQ.W  #1,D5
                MOVE.L  A5,A0
                MOVE.W  D6,D0
                LSL.W   #4,D0
                LEA     (A5,D0.W),A1
.comb_inner:
                MOVE.W  (A0),D0
                CMP.W   (A1),D0
                BLT.S   .comb_ok
                BGT.S   .comb_swap
                MOVE.B  12(A0),D0
                CMP.B   12(A1),D0
                BLS.S   .comb_ok
.comb_swap:
                ; Swap 16-byte descriptors at (A0) and (A1)
                MOVE.L  (A0),D1
                MOVE.L  (A1),(A0)
                MOVE.L  D1,(A1)
                MOVE.L  4(A0),D1
                MOVE.L  4(A1),4(A0)
                MOVE.L  D1,4(A1)
                MOVE.L  8(A0),D1
                MOVE.L  8(A1),8(A0)
                MOVE.L  D1,8(A1)
                MOVE.L  12(A0),D1
                MOVE.L  12(A1),12(A0)
                MOVE.L  D1,12(A1)
.comb_ok:
                ADDA.W  #16,A0
                ADDA.W  #16,A1
                DBF     D5,.comb_inner
                BRA.S   .comb_loop

.ins_sort:
                MOVEQ   #1,D6
.ins_outer:
                CMP.W   D7,D6
                BGE.S   .sd_done
                MOVE.W  D6,D0
                LSL.W   #4,D0
                LEA     (A5,D0.W),A0
                MOVE.L  (A0),D1
                MOVE.L  4(A0),D2
                MOVE.L  8(A0),D3
                MOVE.L  12(A0),D4
                MOVE.W  (A0),D5                 ; key vpos
                MOVE.L  A0,A1
.ins_inner:
                CMPA.L  A5,A1
                BEQ.S   .ins_put
                LEA     -16(A1),A2
                CMP.W   (A2),D5
                BGT.S   .ins_put
                BLT.S   .ins_shift
                CMP.L   12(A2),D4
                BHS.S   .ins_put
.ins_shift:
                MOVE.L  (A2),(A1)
                MOVE.L  4(A2),4(A1)
                MOVE.L  8(A2),8(A1)
                MOVE.L  12(A2),12(A1)
                MOVE.L  A2,A1
                BRA.S   .ins_inner
.ins_put:
                MOVE.L  D1,(A1)
                MOVE.L  D2,4(A1)
                MOVE.L  D3,8(A1)
                MOVE.L  D4,12(A1)
                ADDQ.W  #1,D6
                BRA.S   .ins_outer
.sd_done:
                MOVEM.L (SP)+,D0-D7/A0-A3
                RTS

; ==============================================================================
; Top Telemetry & Racing HUD Bar (y=0..15)
; ==============================================================================
FmtDec2:        ; D0 = value (0..99), A0 = dst
                EXT.L   D0
                DIVU.W  #10,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                RTS

FmtDec3:        ; D0 = value (0..999), A0 = dst
                EXT.L   D0
                DIVU.W  #100,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                EXT.L   D0
                DIVU.W  #10,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                RTS

FmtDec5:        ; D0 = value (0..65535), A0 = dst
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #10000,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #1000,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$0000FFFF,D0
                DIVU.W  #100,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ANDI.L  #$0000FFFF,D0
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
                MOVE.L  D0,A2

                MOVE.W  LapNum,D0
                LEA     HudLap,A0
                BSR     FmtDec2

                MOVE.W  CarSpeed,D0
                LEA     HudSpd,A0
                BSR     FmtDec3

                MOVE.W  CurTotalSpr,D0
                LEA     HudSpr,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_SPR,D0
                ANDI.W  #$03FF,D0
                LEA     HudMax,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_CYC,D0
                LEA     HudCyc,A0
                BSR     FmtDec5

                MOVE.W  SPR_STATUS,D0
                LSR.W   #8,D0
                ANDI.W  #$00FF,D0
                LEA     HudOvr,A0
                BSR     FmtDec3

                MOVE.L  GfxBase,A6
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #0,D1
                MOVE.L  #639,D2
                MOVEQ   #15,D3
                JSR     _LVORectFill(A6)

                LEA     sc_RastPort(A2),A1
                MOVEQ   #2,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #12,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     StatusBuf,A0
                MOVEQ   #StatusBufEnd-StatusBuf,D0
                JSR     _LVOText(A6)
.dtb_done:
                MOVEM.L (SP)+,D2-D3/A2/A6
                RTS

; ==============================================================================
; 32-Channel Hardware Audio Engine ($DFF400) — OutRun Synthwave + V12 Engine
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

SetVoiceBiquad: ; A0 = voice base, D0 = table index (0..63)
                ANDI.W  #$003F,D0
                MULU.W  #10,D0
                LEA     BiquadLPTab,A1
                LEA     (A1,D0.W),A1
                MOVE.W  (A1)+,AUD_BQ_B0(A0)
                MOVE.W  (A1)+,AUD_BQ_B1(A0)
                MOVE.W  (A1)+,AUD_BQ_B2(A0)
                MOVE.W  (A1)+,AUD_BQ_A1(A0)
                MOVE.W  (A1)+,AUD_BQ_A2(A0)
                RTS

Init_Circuit_Audio:
                MOVE.W  #$000F,CUSTOM_BASE+DMACON ; Mute Paula
                BSR     Silence_All_Voices

                ; V0 & V1: Stereo Detuned Synthwave Lead (Pulse + Saw, Biquad LP)
                LEA     AUDIO_EXT_BASE,A0
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1330,AUD_PER(A0)       ; D4
                MOVE.W  #$5828,AUD_VOL(A0)      ; Panned Left
                MOVE.W  #$0181,AUD_CTRL(A0)     ; 16-bit + Stereo Biquad
                MOVEQ   #38,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V1
                MOVE.L  SawPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1336,AUD_PER(A0)       ; Slight detune
                MOVE.W  #$2858,AUD_VOL(A0)      ; Panned Right
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #42,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V2 -> V3: 24 dB Moog-Cascaded Acid Bassline!
                ; V2: Pulse wave, Biquad LP + v_mute_mix ($2000) -> feeds V3
                LEA     VOICE_STRIDE(A0),A0     ; V2
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #5320,AUD_PER(A0)       ; D2
                MOVE.W  #$B0B0,AUD_VOL(A0)
                MOVE.W  #$2181,AUD_CTRL(A0)     ; 16-bit + Biquad + Mute Mix
                MOVEQ   #20,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V3: Post-Filter Cascade ($0400) + Biquad ($0180), LEN = 0!
                LEA     VOICE_STRIDE(A0),A0     ; V3
                MOVE.W  #0,AUD_PTRH(A0)
                MOVE.W  #0,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #0,AUD_LENL(A0)
                MOVE.W  #521,AUD_PER(A0)        ; 48 kHz
                MOVE.W  #$9898,AUD_VOL(A0)
                MOVE.W  #$0581,AUD_CTRL(A0)     ; 16-bit + Biquad + Post-Cascade
                MOVEQ   #20,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V4..V7: 4-Voice Stereo Warm Pad Chords (Tri/Sine, Biquad LP)
                LEA     PadInitVols,A2
                MOVEQ   #3,D7
.pad_init:
                LEA     VOICE_STRIDE(A0),A0
                MOVE.L  TriPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #2660,AUD_PER(A0)
                MOVE.W  (A2)+,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #26,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)
                DBF     D7,.pad_init

                ; V8: 80s Kick Drum (One-Shot 16-bit BE PCM, 2048B)
                LEA     VOICE_STRIDE(A0),A0     ; V8
                MOVE.L  KickPtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #2048,AUD_LENL(A0)
                MOVE.W  #1562,AUD_PER(A0)       ; 16 kHz
                MOVE.W  #$9898,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)     ; 16-bit + One-Shot

                ; V9: 80s Gated Snare (One-Shot 16-bit BE PCM, 2560B)
                LEA     VOICE_STRIDE(A0),A0     ; V9
                MOVE.L  SnarePtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #2560,AUD_LENL(A0)
                MOVE.W  #1562,AUD_PER(A0)       ; 16 kHz
                MOVE.W  #$8080,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)

                ; V10: Crisp 16th Hi-Hat (One-Shot 16-bit BE PCM, 1024B)
                LEA     VOICE_STRIDE(A0),A0     ; V10
                MOVE.L  HiHatPtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #1024,AUD_LENL(A0)
                MOVE.W  #1136,AUD_PER(A0)       ; 22 kHz
                MOVE.W  #$4858,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)

                ; V11: V12 Sports Car Engine Main Growl (128-sample harmonic wave, 256B, Biquad LP)
                LEA     VOICE_STRIDE(A0),A0     ; V11
                MOVE.L  EnginePtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #256,AUD_LENL(A0)
                MOVE.W  #2200,AUD_PER(A0)
                MOVE.W  #$4C4C,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #18,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V12: Engine Exhaust Sub-Harmonic (Saw 128B, Biquad LP, also feeds V13 RM!)
                LEA     VOICE_STRIDE(A0),A0     ; V12
                MOVE.L  SawPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #4400,AUD_PER(A0)
                MOVE.W  #$2C2C,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #14,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V13: Hardware Ring-Modulated Turbocharger Whine ($1181 = RM with V12 + Biquad!)
                LEA     VOICE_STRIDE(A0),A0     ; V13
                MOVE.L  TriPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #680,AUD_PER(A0)
                MOVE.W  #$1616,AUD_VOL(A0)
                MOVE.W  #$1181,AUD_CTRL(A0)     ; 16-bit + Biquad + Ring-Mod!
                MOVEQ   #48,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V14: Tire Screech in Sharp Curves (512B looping, Biquad LP, Slew-Rate Volume!)
                LEA     VOICE_STRIDE(A0),A0     ; V14
                MOVE.L  ScreechPtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #512,AUD_LENL(A0)
                MOVE.W  #1400,AUD_PER(A0)
                MOVE.W  #$0000,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #52,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V15: Stereo Lead Echo Tail (delayed 3 steps, panned opposite)
                LEA     VOICE_STRIDE(A0),A0     ; V15
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1330,AUD_PER(A0)
                MOVE.W  #$1832,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #30,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)
                RTS

.set_ptr_128:
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #128,AUD_LENL(A0)
                RTS

; ------------------------------------------------------------------------------
; 50 Hz Audio Sequencer + Live Engine RPM + 24dB Acid Sweep + Tire Screech
; ------------------------------------------------------------------------------
Update_Circuit_Audio:
                MOVEM.L D0-D5/A0-A2,-(SP)

                ; 1) 125 BPM 16th-Note Step Sequencer (advance every 6 PAL frames)
                ADDQ.W  #1,SeqTick
                CMPI.W  #6,SeqTick
                BLT     .upd_continuous
                CLR.W   SeqTick

                MOVE.W  SeqStep,D4              ; D4 = 0..63
                MOVE.W  D4,D0
                ADD.W   D0,D0                   ; word index

                ; Update V0 & V1 Lead Melody
                LEA     LeadNotes,A2
                MOVE.W  (A2,D0.W),D1
                BEQ.S   .lead_rest
                LEA     AUDIO_EXT_BASE,A0
                MOVE.W  D1,AUD_PER(A0)
                MOVE.W  #$5426,AUD_VOL(A0)
                ADDQ.W  #5,D1
                MOVE.W  D1,VOICE_STRIDE+AUD_PER(A0)
                MOVE.W  #$2654,VOICE_STRIDE+AUD_VOL(A0)
                BRA.S   .upd_echo
.lead_rest:
                LEA     AUDIO_EXT_BASE,A0
                MOVE.W  #$180C,AUD_VOL(A0)
                MOVE.W  #$0C18,VOICE_STRIDE+AUD_VOL(A0)
.upd_echo:
                ; V15 Echo = LeadNotes[(step - 3) & 63]
                MOVE.W  D4,D2
                SUBQ.W  #3,D2
                ANDI.W  #63,D2
                ADD.W   D2,D2
                MOVE.W  (A2,D2.W),D1
                BEQ.S   .upd_bass
                LEA     AUDIO_EXT_BASE+(15*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)

.upd_bass:
                ; Update V2->V3 24dB Moog-Cascaded Acid Bassline
                LEA     BassNotes,A2
                MOVE.W  (A2,D0.W),D1
                LEA     AUDIO_EXT_BASE+(2*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)

                ; Update V4..V7 4-Voice Pad Chords every 16 steps (bar change: Dm7, Bbmaj7, C, Am7)
                MOVE.W  D4,D1
                ANDI.W  #15,D1
                BNE.S   .upd_drums
                MOVE.W  D4,D1
                LSR.W   #4,D1                   ; bar 0..3
                LSL.W   #3,D1                   ; * 8 bytes (4 words)
                LEA     PadChords,A2
                LEA     (A2,D1.W),A2
                LEA     AUDIO_EXT_BASE+(4*VOICE_STRIDE),A0
                MOVE.W  (A2)+,AUD_PER(A0)
                MOVE.W  (A2)+,VOICE_STRIDE+AUD_PER(A0)
                MOVE.W  (A2)+,(2*VOICE_STRIDE)+AUD_PER(A0)
                MOVE.W  (A2)+,(3*VOICE_STRIDE)+AUD_PER(A0)

.upd_drums:
                ; V8 Kick on steps 0, 4, 8, 12 (4-on-the-floor synthwave pulse!)
                MOVE.W  D4,D1
                ANDI.W  #3,D1
                BNE.S   .chk_snare
                LEA     AUDIO_EXT_BASE+(8*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
.chk_snare:
                ; V9 Gated Snare on steps 4, 12
                MOVE.W  D4,D1
                ANDI.W  #7,D1
                CMPI.W  #4,D1
                BNE.S   .trig_hh
                LEA     AUDIO_EXT_BASE+(9*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
.trig_hh:
                ; V10 16th-Note Hi-Hat (accented on offbeats)
                LEA     AUDIO_EXT_BASE+(10*VOICE_STRIDE),A0
                MOVE.W  D4,D1
                ANDI.W  #1,D1
                BEQ.S   .hh_soft
                MOVE.W  #$4C58,AUD_VOL(A0)
                BRA.S   .hh_go
.hh_soft:
                MOVE.W  #$242A,AUD_VOL(A0)
.hh_go:
                MOVE.W  #$0001,AUD_CMD(A0)

                ADDQ.W  #1,D4
                ANDI.W  #63,D4
                MOVE.W  D4,SeqStep

.upd_continuous:
                ; 2) Smooth Triangle LFO over 64-Step Biquad LP -> V2 & V3 (24 dB Moog Sweep!)
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #$007F,D0
                CMPI.W  #64,D0
                BLT.S   .lfo_ok
                MOVE.W  #127,D1
                SUB.W   D0,D1
                MOVE.W  D1,D0
.lfo_ok:
                LSR.W   #1,D0                   ; 0..31
                ADDI.W  #10,D0                  ; cutoff index 10..41
                LEA     AUDIO_EXT_BASE+(2*VOICE_STRIDE),A0
                MOVE.W  D0,D2
                BSR     SetVoiceBiquad          ; V2 stage 1
                LEA     AUDIO_EXT_BASE+(3*VOICE_STRIDE),A0
                MOVE.W  D2,D0
                BSR     SetVoiceBiquad          ; V3 stage 2 (24 dB!)

                ; 3) Dynamic V12 Engine RPM + Gear Shifts + Ring-Mod Turbo Whine
                ; Simulate 5 gears based on CarSpeed (120..295)
                MOVE.W  CarSpeed,D0
                SUBI.W  #110,D0
                ANDI.W  #$003F,D0               ; Gear sawtooth RPM 0..63
                MOVE.W  #2900,D1
                MOVE.W  D0,D2
                MULU.W  #24,D2
                SUB.W   D2,D1                   ; Engine PER: 2900 (low RPM) -> 1388 (redline)
                LEA     AUDIO_EXT_BASE+(11*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)
                MOVE.W  D0,D2
                LSR.W   #1,D2
                ADDI.W  #12,D2                  ; Filter opens with RPM (12..43)
                MOVE.W  D2,D0
                BSR     SetVoiceBiquad

                ; V12 Sub-Exhaust (half freq = 2x PER)
                LEA     AUDIO_EXT_BASE+(12*VOICE_STRIDE),A0
                ADD.W   D1,D1
                MOVE.W  D1,AUD_PER(A0)

                ; V13 Ring-Mod Turbo Whine (rises with CarSpeed)
                LEA     AUDIO_EXT_BASE+(13*VOICE_STRIDE),A0
                MOVE.W  #1150,D1
                MOVE.W  CarSpeed,D2
                ADD.W   D2,D2
                SUB.W   D2,D1                   ; 910 -> 560
                MOVE.W  D1,AUD_PER(A0)

                ; 4) Slew-Rate-Limited Tire Screech (V14, max +/-4 per 50Hz frame per Rule 4!)
                MOVE.W  CurCurve,D0
                BPL.S   .sc_abs
                NEG.W   D0
.sc_abs:
                MOVEQ   #0,D1                   ; Target screech vol
                CMPI.W  #32,D0
                BLT.S   .sc_slew
                MOVEQ   #48,D1                  ; Cornering hard -> target vol 48
.sc_slew:
                MOVE.W  ScreechVol,D2
                CMP.W   D1,D2
                BEQ.S   .sc_done
                BGT.S   .sc_down
                ADDQ.W  #4,D2
                CMP.W   D1,D2
                BLE.S   .sc_apply
                MOVE.W  D1,D2
                BRA.S   .sc_apply
.sc_down:
                SUBQ.W  #4,D2
                BPL.S   .sc_apply
                MOVEQ   #0,D2
.sc_apply:
                MOVE.W  D2,ScreechVol
                MOVE.W  D2,D3
                LSL.W   #8,D3
                OR.W    D2,D3                   ; Stereo L=R=ScreechVol
                LEA     AUDIO_EXT_BASE+(14*VOICE_STRIDE),A0
                MOVE.W  D3,AUD_VOL(A0)
.sc_done:
                MOVEM.L (SP)+,D0-D5/A0-A2
                RTS

; ==============================================================================
; Wait for PAL VBlank (vpos entering 16..23)
; ==============================================================================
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
                EVEN

StatusBuf:      DC.B    "LAP:"
HudLap:         DC.B    "01 SPD:"
HudSpd:         DC.B    "210 | SPR:"
HudSpr:         DC.B    "036 MAX:"
HudMax:         DC.B    "000 CYC:"
HudCyc:         DC.B    "00000 OVR:"
HudOvr:         DC.B    "000 [L/R TAB ESC]"
StatusBufEnd:
                EVEN

IntBase:        DC.L    0
GfxBase:        DC.L    0
ScreenPtr:      DC.L    0
RawChipPtr:     DC.L    0
ChipBase:       DC.L    0
DescPtrA:       DC.L    0
DescPtrB:       DC.L    0
SkyLPtr:        DC.L    0
SkyRPtr:        DC.L    0

FrameCnt:       DC.L    0
BufToggle:      DC.W    0
StressStage:    DC.W    0
TabLock:        DC.W    0
TrackPos:       DC.W    0
TrackSub:       DC.W    0
LapNum:         DC.W    1
CarSpeed:       DC.W    210
CurCurve:       DC.W    0
PlayerOffX:     DC.W    0
SteerDir:       DC.W    0
SkyScroll:      DC.W    0
EmittedSprCnt:  DC.W    0
CurTotalSpr:    DC.W    36
SeqStep:        DC.W    0
SeqTick:        DC.W    0
ScreechVol:     DC.W    0
RivalT:         DC.W    0

NewScreenDef:
                DC.W    0,0,640,256,2
                DC.B    0,1
                DC.W    $8000                   ; HIRES
                DC.W    $000F                   ; CUSTOMSCREEN
                DC.L    0,0,0,0

; Relocated Chip-RAM pointer tables
RoadPhasePtrs:
                DC.L    SprRoadP0
                DC.L    SprRoadP1
                DC.L    SprRoadP2
                DC.L    SprRoadP3
                DC.L    SprRoadP4               ; Checkered Start/Finish Line

CarPosePtrs:
                DC.L    SprCarLeft
                DC.L    SprCarCenter
                DC.L    SprCarRight

PalmMipPtrs:    DC.L    SprPalm64,SprPalm96,SprPalm128
BillMipPtrs:    DC.L    SprBill64,SprBill96,SprBill128
ChevMipPtrs:    DC.L    SprChev64,SprChev96,SprChev128
RivalMipPtrs:   DC.L    SprRival64,SprRival96,SprRival128

AudioPtrTable:
SawPtr:         DC.L    WaveSawBE
PulsePtr:       DC.L    WavePulseBE
TriPtr:         DC.L    WaveTriBE
EnginePtr:      DC.L    WaveEngineBE
KickPtr:        DC.L    SfxKickBE
SnarePtr:       DC.L    SfxSnareBE
HiHatPtr:       DC.L    SfxHiHatBE
ScreechPtr:     DC.L    SfxScreechBE

; Quadratic depth curve weights for 20 road slices (horizon=256 -> bottom=0)
SliceCurveWTab:
                DC.W    256,231,207,185,164,144,125,108,92,77
                DC.W    64,52,41,31,23,16,10,6,2,0

StageObjCounts: DC.W    12,11,19,25
StripStepYTab:  DC.W    16,32,64,8,4,2,1,1

; 12 Circuit Objects: (t 0..255, side 0=L/1=R/2=Rival, mip_ptr_table)
ObjTable:
                DC.W    0,0
                DC.L    PalmMipPtrs
                DC.W    20,1
                DC.L    PalmMipPtrs
                DC.W    42,0
                DC.L    BillMipPtrs
                DC.W    64,1
                DC.L    ChevMipPtrs
                DC.W    86,0
                DC.L    PalmMipPtrs
                DC.W    108,1
                DC.L    PalmMipPtrs
                DC.W    130,0
                DC.L    ChevMipPtrs
                DC.W    152,1
                DC.L    BillMipPtrs
                DC.W    174,0
                DC.L    PalmMipPtrs
                DC.W    196,1
                DC.L    PalmMipPtrs
                DC.W    218,0
                DC.L    BillMipPtrs
                DC.W    110,2                   ; Yellow Rival Sports Car on the circuit!
                DC.L    RivalMipPtrs
ObjTableEnd:

; Stereo Pad Volume Spread (V4..V7)
PadInitVols:    DC.W    $2818,$1828,$2414,$1424

; OutRun Synthwave 64-Step Lead Melody (D minor: Dm - Bb - C - Am, 0 = rest/sustain)
LeadNotes:
                ; Bar 1: Dm (D4=1330, F4=1118, A4=888, C5=746, D5=665)
                DC.W    1330,0,1118,0,888,0,1118,0, 746,0,888,0,665,0,888,0
                ; Bar 2: Bb (Bb4=838, A4=888, F4=1118, D4=1330)
                DC.W    838,0,888,0,1118,0,838,0, 888,0,1118,0,1330,0,1118,0
                ; Bar 3: C (C5=746, G4=996, E4=1185, A4=888)
                DC.W    746,0,996,0,1185,0,996,0, 888,0,996,0,746,0,996,0
                ; Bar 4: Am (A4=888, G4=996, E4=1185, C4=1493, E4=1185)
                DC.W    888,0,996,0,1185,0,888,0, 996,0,1185,0,1330,0,1185,0

; Driving 16th-Note Octave Synthwave Bassline (V2->V3 24dB Moog Cascade)
BassNotes:
                ; Bar 1: D2 (5320) / D3 (2660)
                DC.W    5320,2660,5320,2660,5320,2660,5320,2660
                DC.W    5320,2660,5320,2660,5320,2660,4474,2237
                ; Bar 2: Bb1/Bb2 (3352 / 1676)
                DC.W    3352,1676,3352,1676,3352,1676,3352,1676
                DC.W    3352,1676,3352,1676,3352,1676,3352,1676
                ; Bar 3: C3 (2986) / C4 (1493)
                DC.W    2986,1493,2986,1493,2986,1493,2986,1493
                DC.W    2986,1493,2986,1493,2986,1493,2986,1493
                ; Bar 4: A2 (3551) / A3 (1776)
                DC.W    3551,1776,3551,1776,3551,1776,3551,1776
                DC.W    3551,1776,3551,1776,3986,1993,3551,1776

; 4-Voice Stereo Warm Pad Chords (Dm7, Bbmaj7, C, Am7)
PadChords:
                DC.W    2660,2237,1776,1493     ; Dm7: D3, F3, A3, C4
                DC.W    3352,2660,2237,1776     ; Bbmaj7: Bb2, D3, F3, A3
                DC.W    2986,2370,1993,1493     ; C: C3, E3, G3, C4
                DC.W    3551,2986,2370,1993     ; Am7: A2, C3, E3, G3

PerspTableSmooth: INCBIN "bins_v2/persp_table_smooth.bin"
CircuitTable:     INCBIN "bins_v2/circuit_table.bin"
PaletteData:      INCBIN "bins_v2/palette.bin"
BiquadLPTab:      INCBIN "bins_v2/biquad_lp_tab.bin"

                CNOP    0,4
SpriteBlobStart:
DescBufA:       DS.B    (MAX_SPRITES+2)*16
DescBufB:       DS.B    (MAX_SPRITES+2)*16

SprSkyL:        INCBIN  "bins_v2/sky_left.bin"
SprSkyR:        INCBIN  "bins_v2/sky_right.bin"

SprRoadP0:      INCBIN  "bins_v2/road_slices_p0.bin"
SprRoadP1:      INCBIN  "bins_v2/road_slices_p1.bin"
SprRoadP2:      INCBIN  "bins_v2/road_slices_p2.bin"
SprRoadP3:      INCBIN  "bins_v2/road_slices_p3.bin"
SprRoadP4:      INCBIN  "bins_v2/road_slices_p4.bin"

SprCarLeft:     INCBIN  "bins_v2/car_left.bin"
SprCarCenter:   INCBIN  "bins_v2/car_center.bin"
SprCarRight:    INCBIN  "bins_v2/car_right.bin"

SprPalm64:      INCBIN  "bins_v2/palm_64.bin"
SprPalm96:      INCBIN  "bins_v2/palm_96.bin"
SprPalm128:     INCBIN  "bins_v2/palm_128.bin"

SprBill64:      INCBIN  "bins_v2/billboard_64.bin"
SprBill96:      INCBIN  "bins_v2/billboard_96.bin"
SprBill128:     INCBIN  "bins_v2/billboard_128.bin"

SprChev64:      INCBIN  "bins_v2/chevron_64.bin"
SprChev96:      INCBIN  "bins_v2/chevron_96.bin"
SprChev128:     INCBIN  "bins_v2/chevron_128.bin"

SprRival64:     INCBIN  "bins_v2/rival_64.bin"
SprRival96:     INCBIN  "bins_v2/rival_96.bin"
SprRival128:    INCBIN  "bins_v2/rival_128.bin"

                CNOP    0,4
WaveSawBE:      INCBIN  "bins_v2/wave_saw_be.bin"
WavePulseBE:    INCBIN  "bins_v2/wave_pulse_be.bin"
WaveTriBE:      INCBIN  "bins_v2/wave_tri_be.bin"
WaveEngineBE:   INCBIN  "bins_v2/wave_engine_be.bin"
SfxKickBE:      INCBIN  "bins_v2/sfx_kick_be.bin"
SfxSnareBE:     INCBIN  "bins_v2/sfx_snare_be.bin"
SfxHiHatBE:     INCBIN  "bins_v2/sfx_hihat_be.bin"
SfxScreechBE:   INCBIN  "bins_v2/sfx_screech_be.bin"
SpriteBlobEnd:

                END
