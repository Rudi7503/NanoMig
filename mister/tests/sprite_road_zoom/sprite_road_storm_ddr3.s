; ==============================================================================
; NanoMig 85.59MHz Sprite Engine v2 + 32-Channel Audio Engine ($DFF400)
; OUTRUN STORM CIRCUIT EDITION (SpriteRoadStorm.hdf - Separate Creative Edition)
;
; Creative Showcase Features:
;   - Dynamic Weather Cycle (Golden Sunset <-> Thunderstorm) + [W] Manual Toggle
;   - 4x Animated Flapping Sunset Birds gliding with sky parallax (prio $38)
;   - Jagged Forked Lightning Bolts + Sky Flash + Stereo Rolling Thunder (V18-V19)
;   - 8x Translucent Slanted Driving Rain Sheets across viewport (prio $FC)
;   - Animated Twin Blue/Orange Turbo Exhaust Flames when Speed >= 245 km/h
;   - 512-Segment Closed-Loop Curved Circuit + Checkered Start/Finish Line
;   - 20x Pattern-Cache Road Slices (1024B exact) + Ferrari Car + Rival Car + Palms
;   - 22 Active 16-Bit Big-Endian PCM Hardware Audio Voices ($DFF400):
;     Lead, 24dB Moog Bass, 4-Voice Pad, 80s Drums, V12 Engine, Ring-Mod Turbo,
;     Tire Screech, Lead Echo, Stereo Rain Ambience, Stereo Thunder, Arp Shimmer!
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
SPR_UL_ADDR     EQU $DFF83C
SPR_UL_DATA     EQU $DFF83E
DDR3_BASE       EQU $00001000   ; non-zero 4KB-aligned base (DMA ignores list_ptr == 0!)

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
NUM_ROAD_SLICES  EQU 80
NUM_OBJS         EQU 8

Start:
                MOVEM.L D2-D7/A2-A6,-(SP)

                MOVE.L  4.W,A6
                LEA     IntName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,IntBase
                BEQ     .cleanup

                MOVE.L  4.W,A6
                LEA     GfxName,A1
                MOVEQ   #0,D0
                JSR     _LVOOpenLibrary(A6)
                MOVE.L  D0,GfxBase
                BEQ     .cleanup

                MOVE.L  IntBase,A6
                LEA     NewScreenDef,A0
                JSR     _LVOOpenScreen(A6)
                MOVE.L  D0,ScreenPtr
                BEQ     .cleanup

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
                MOVEQ   #7,D2
                MOVEQ   #3,D3
                JSR     _LVOSetRGB4(A6)

                ; Grass green fallback below horizon (y=96..255)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #3,D0
                JSR     _LVOSetAPen(A6)
                LEA     sc_RastPort(A2),A1
                MOVEQ   #0,D0
                MOVEQ   #96,D1
                MOVE.L  #639,D2
                MOVE.L  #255,D3
                JSR     _LVORectFill(A6)

                ; Allocate 32-byte-aligned Chip-RAM for sprites, descriptors & 16-bit BE PCM
                MOVE.L  4.W,A6
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)+64,D0
                MOVEQ   #2,D1                   ; MEMF_CHIP
                JSR     _LVOAllocMem(A6)
                MOVE.L  D0,RawChipPtr
                BEQ     .cleanup

                ADDI.L  #31,D0
                ANDI.L  #$FFFFFFE0,D0
                MOVE.L  D0,ChipBase

                LEA     SpriteBlobStart,A0
                MOVE.L  D0,A1
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)/4-1,D1
.copy_blob:
                MOVE.L  (A0)+,(A1)+
                SUBQ.L  #1,D1
                BPL.S   .copy_blob

                MOVE.L  ChipBase,D7
                SUB.L   #SpriteBlobStart,D7     ; relocation delta

                ; Relocate all Chip-RAM pointer tables in one clean sweep
                LEA     RelocPtrsStart,A0
                MOVE.W  #((RelocPtrsEnd-RelocPtrsStart)/4)-1,D1
.rel_all:
                ADD.L   D7,(A0)+
                DBF     D1,.rel_all

                ; Detect Option-B DDR3 Upload DMA ($DFF83E[0] = ext_wr_cap)
                CLR.W   UseDDR3
                CLR.W   ULTimeouts
                MOVE.W  SPR_UL_DATA,D0
                BTST    #0,D0
                BEQ.S   .no_ddr3
                MOVE.W  #1,UseDDR3
                BSR     UploadBlob_DDR3
.no_ddr3:

                ; Upload 256-color palette
                MOVE.W  #0,SPR_PAL_ADDR
                LEA     PaletteData,A0
                MOVE.W  #255,D1
.pal_loop:
                MOVE.W  (A0)+,SPR_PAL_DATA_H
                MOVE.W  (A0)+,SPR_PAL_DATA_L
                DBF     D1,.pal_loop

                ; Init gameplay, weather & audio state
                CLR.L   FrameCnt
                CLR.W   BufToggle
                CLR.W   StressStage
                CLR.W   TabLock
                CLR.W   WKeyLock
                CLR.W   TrackPos
                CLR.W   TrackSub
                MOVE.W  #1,LapNum
                MOVE.W  #230,CarSpeed
                CLR.W   PlayerOffX
                CLR.W   SteerDir
                CLR.W   SkyScroll
                CLR.W   SeqStep
                CLR.W   SeqTick
                CLR.W   ScreechVol
                CLR.W   RainVol
                MOVE.W  #1,StormActive          ; Start right in dramatic storm weather!
                CLR.W   StormManual
                MOVE.W  #120,BoltTimer          ; First lightning strike after 2.4s!
                CLR.W   BoltFlash
                MOVE.W  #520,BoltX

                BSR     Init_Storm_Audio
                BSR     Run_Cinematic_Intro
                BSR     Init_Storm_Audio        ; Reset clean race mix after intro
                CLR.W   PeakCyc
                CLR.W   PeakOvr
                BSR     Draw_Top_Bar

; ------------------------------------------------------------------------------
; Main Endless 50 Hz PAL Loop
; ------------------------------------------------------------------------------
.main_loop:
                ; Auto weather cycle (every 600 frames = 12s) unless manually toggled
                TST.W   StormManual
                BNE.S   .weather_ready
                MOVE.L  FrameCnt,D0
                DIVU.W  #600,D0
                ANDI.W  #1,D0
                EORI.W  #1,D0                   ; Start with Storm ON (0..12s), then Sunset (12..24s)
                MOVE.W  D0,StormActive
.weather_ready:
                ; Lightning bolt state machine (during storm)
                TST.W   BoltFlash
                BEQ.S   .chk_bolt_trig
                SUBQ.W  #1,BoltFlash
                BNE     .bolt_done
                ; Restore dark navy COLOR00 after flash ends
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #1,D1
                MOVEQ   #1,D2
                MOVEQ   #4,D3
                JSR     _LVOSetRGB4(A6)
                BRA.S   .bolt_done
.chk_bolt_trig:
                TST.W   StormActive
                BEQ.S   .bolt_done
                SUBQ.W  #1,BoltTimer
                BGT.S   .bolt_done
                ; Trigger Jagged Lightning Bolt + Electric Sky Flash + Rolling Stereo Thunder!
                MOVE.W  #7,BoltFlash
                MOVE.L  FrameCnt,D0
                MULU.W  #173,D0
                ANDI.W  #$007F,D0
                ADDI.W  #90,D0                  ; Next bolt in 1.8s..4.3s
                MOVE.W  D0,BoltTimer
                MOVE.L  FrameCnt,D0
                MULU.W  #293,D0
                ANDI.W  #$03FF,D0
                ADDI.W  #240,D0                 ; Random Bolt X across sky (240..1263)
                MOVE.W  D0,BoltX
                ; Flash COLOR00 bright cyan-white
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #9,D1
                MOVEQ   #14,D2
                MOVEQ   #15,D3
                JSR     _LVOSetRGB4(A6)
                ; Trigger Stereo Thunder on V18 (L) + V19 (R)
                LEA     AUDIO_EXT_BASE+(18*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
                LEA     VOICE_STRIDE(A0),A0
                MOVE.W  #$0001,AUD_CMD(A0)
.bolt_done:
                ; Advance track position & lap counter
                MOVE.W  CarSpeed,D0
                LSR.W   #6,D0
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
                MOVE.W  TrackPos,D0
                ADD.W   D0,D0
                LEA     CircuitTable,A0
                MOVE.W  (A0,D0.W),D1
                MOVE.W  D1,CurCurve

                MOVE.W  D1,D2
                ASR.W   #3,D2
                SUB.W   D2,SkyScroll
                ANDI.W  #$03FF,SkyScroll

                ; Keyboard steering & speed
                CLR.W   SteerDir
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$4F,D0                 ; Left
                BNE.S   .chk_right
                MOVE.W  #-1,SteerDir
                SUBI.W  #10,PlayerOffX
                BRA.S   .steer_clamp
.chk_right:
                CMPI.B  #$4E,D0                 ; Right
                BNE.S   .auto_steer
                MOVE.W  #1,SteerDir
                ADDI.W  #10,PlayerOffX
                BRA.S   .steer_clamp
.auto_steer:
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
                CMPI.B  #$4C,D0                 ; Up = Turbo Boost
                BNE.S   .chk_down
                ADDI.W  #3,CarSpeed
                CMPI.W  #298,CarSpeed
                BLE.S   .spd_done
                MOVE.W  #298,CarSpeed
                BRA.S   .spd_done
.chk_down:
                CMPI.B  #$4D,D0                 ; Down = Brake
                BNE.S   .auto_spd
                SUBI.W  #4,CarSpeed
                CMPI.W  #120,CarSpeed
                BGE.S   .spd_done
                MOVE.W  #120,CarSpeed
                BRA.S   .spd_done
.auto_spd:
                MOVE.W  CurCurve,D2
                BPL.S   .abs_c
                NEG.W   D2
.abs_c:
                MOVE.W  #272,D3
                SUB.W   D2,D3
                CMP.W   CarSpeed,D3
                BEQ.S   .spd_done
                BGT.S   .inc_auto_s
                SUBQ.W  #1,CarSpeed
                BRA.S   .spd_done
.inc_auto_s:
                ADDQ.W  #1,CarSpeed
.spd_done:
                TST.W   BufToggle
                BNE.S   .use_buf_b
                MOVE.L  DescPtrA,A5
                BRA.S   .buf_ready
.use_buf_b:
                MOVE.L  DescPtrB,A5
.buf_ready:
                MOVE.L  A5,A4
                CLR.W   EmittedSprCnt

                ; --------------------------------------------------------------
                ; 1) Parallax Sunset Sky + Mountains (prio $20)
                ; --------------------------------------------------------------
                MOVE.W  SkyScroll,D2
                LSR.W   #1,D2
                MOVE.W  #40,D3
                SUB.W   D2,D3

                MOVE.W  #60,(A4)+
                MOVE.W  D3,(A4)+
                MOVE.L  SkyLPtr,(A4)+
                MOVE.W  #80,(A4)+
                MOVE.B  #32,(A4)+
                MOVE.B  #22,(A4)+
                MOVE.B  #$20,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0001,(A4)+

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

                ADDI.W  #640,D3
                CMPI.W  #1540,D3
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
                ; 2) 4x Animated Flapping Birds soaring across the sky (prio $38)
                ; --------------------------------------------------------------
                LEA     BirdTable,A2
                MOVEQ   #3,D7
.bird_loop:
                MOVE.W  (A2),D2                 ; bird X (0..1535)
                MOVE.W  2(A2),D3                ; bird base Y (64..104)
                MOVE.W  4(A2),D4                ; speed + phase
                ADD.W   D4,D2
                CMPI.W  #1520,D2
                BLT.S   .bird_x_ok
                MOVE.W  #120,D2
.bird_x_ok:
                MOVE.W  D2,(A2)
                ; 4-frame smooth wingbeat cycle (every 6 frames, offset per bird)
                MOVE.L  FrameCnt,D0
                ADD.W   D4,D0
                LSR.L   #2,D0
                ANDI.W  #3,D0
                MOVE.W  D0,D1
                LSL.W   #2,D1
                LEA     BirdFramePtrs,A0
                MOVE.L  (A0,D1.W),D5
                ; Gentle vertical bob synced with wingbeat
                CMPI.W  #0,D0
                BNE.S   .b_chk2
                SUBQ.W  #2,D3
                BRA.S   .bird_emit
.b_chk2:
                CMPI.W  #2,D0
                BNE.S   .bird_emit
                ADDQ.W  #2,D3
.bird_emit:
                MOVE.W  D3,(A4)+                ; vpos
                MOVE.W  D2,(A4)+                ; hpos
                MOVE.L  D5,(A4)+                ; data_ptr
                MOVE.W  #32,(A4)+               ; height
                MOVE.B  #8,(A4)+                ; width_b (64 px)
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$38,(A4)+              ; prio = $38 (in front of sky, behind trees)
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$061B,(A4)+            ; ctrl = BLEND=11 + 1/2x scale (32x16 graceful birds)
                ADDQ.W  #1,EmittedSprCnt
                ADDQ.L  #6,A2
                DBF     D7,.bird_loop

                ; --------------------------------------------------------------
                ; 3) Forked Lightning Bolt in Sky during BoltFlash > 0 (prio $D8)
                ; --------------------------------------------------------------
                TST.W   BoltFlash
                BEQ.S   .no_bolt
                MOVE.W  BoltFlash,D0
                ANDI.W  #3,D0
                CMPI.W  #3,D0
                BNE.S   .bolt_idx_ok
                MOVEQ   #0,D0
.bolt_idx_ok:
                LSL.W   #2,D0
                LEA     BoltFramePtrs,A0
                MOVE.L  (A0,D0.W),D5
.bolt_emit:
                MOVE.W  #56,(A4)+               ; vpos (top of sky down into mountains)
                MOVE.W  BoltX,(A4)+             ; hpos
                MOVE.L  D5,(A4)+                ; data_ptr
                MOVE.W  #128,(A4)+              ; height
                MOVE.B  #8,(A4)+                ; width_b = 8 (64 px)
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$D8,(A4)+              ; prio = $D8 (bright foreground flash)
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0601,(A4)+            ; ctrl = BLEND=11 + 2x X-scale (128 ticks wide)
                ADDQ.W  #1,EmittedSprCnt
.no_bolt:
                ; --------------------------------------------------------------
                ; 4) 80x Smooth Curved Road Depth Slices (400x2 = 640B Pattern-Cache fit!)
                ;    vpos = 140..298, height = 2 @ 1x Y-scale, 4x X-scale (= 1600 ticks!)
                ;    Clamped shift [-155..+155] guarantees 100% screen coverage -> ZERO edge strips!
                ; --------------------------------------------------------------
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #3,D0
                LSL.W   #2,D0
                LEA     RoadPhasePtrs,A0
                MOVE.L  (A0,D0.W),A2
                MOVE.L  RoadPhasePtrs+16,A3

                LEA     SliceCurveWTab,A0
                MOVE.W  #140,D2
                MOVEQ   #0,D7
.road_loop:
                MOVE.W  (A0)+,D3
                MOVE.W  CurCurve,D4
                MULS.W  D3,D4
                ASR.L   #6,D4                   ; Smooth +/-240 max curve
                SUB.W   PlayerOffX,D4
                CMPI.W  #-65,D4
                BGE.S   .rc_hi
                MOVE.W  #-65,D4
.rc_hi:
                CMPI.W  #65,D4
                BLE.S   .rc_ok
                MOVE.W  #65,D4
.rc_ok:
                MOVE.W  #-10,D5                 ; Centered: covers 55..1525 at ALL curve angles!
                ADD.W   D4,D5

                MOVE.L  A2,D6
                MOVE.W  TrackPos,D0
                ANDI.W  #63,D0                  ; Checkered finish line across slices 0..3 when TrackPos==0..3
                CMP.W   D7,D0
                BNE.S   .use_norm_slice
                CMPI.W  #4,TrackPos
                BGE.S   .use_norm_slice
                MOVE.L  A3,D6
.use_norm_slice:
                MOVE.W  D2,(A4)+
                MOVE.W  D5,(A4)+
                MOVE.L  D6,(A4)+
                MOVE.W  #2,(A4)+                ; height = 2 (2*40 = 80 words = 640B!)
                MOVE.B  #40,(A4)+               ; width_b = 40 (400 px @ 4x = 1600 ticks)
                MOVE.B  #22,(A4)+               ; fmt = 22
                MOVE.B  #$40,(A4)+              ; prio = $40
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0002,(A4)+            ; ctrl = 4x X-scale, 1x Y-scale!

                ADDQ.W  #2,D2                   ; +2 scanlines (butter-smooth!)
                ADDA.W  #640,A2
                ADDA.W  #640,A3
                ADDQ.W  #1,D7
                CMPI.W  #NUM_ROAD_SLICES,D7
                BLT.S   .road_loop
                ADDI.W  #NUM_ROAD_SLICES,EmittedSprCnt

                ; --------------------------------------------------------------
                ; 5) Roadside Scenery + Rival Car
                ; --------------------------------------------------------------
                LEA     ObjTable,A2
                LEA     PerspTableSmooth,A3
                MOVEQ   #0,D0
                MOVE.W  StressStage,D0
                ANDI.W  #3,D0
                ADD.W   D0,D0
                LEA     StageObjCounts,A0
                MOVE.W  (A0,D0.W),D7
                SUBQ.W  #1,D7
.obj_loop:
                CMPA.L  #ObjTableEnd,A2
                BLO.S   .obj_ptr_ok
                LEA     ObjTable,A2
.obj_ptr_ok:
                MOVEQ   #0,D0
                MOVE.W  (A2),D0
                TST.W   StressStage
                BEQ.S   .t_ready
                MOVE.W  D7,D1
                MULU.W  #23,D1
                ADD.W   D1,D0
                ANDI.W  #$00FF,D0
.t_ready:
                MOVE.W  D0,D1
                LSL.W   #4,D1
                LEA     (A3,D1.W),A1

                MOVE.W  (A1)+,D2
                MOVE.W  (A1)+,D3
                MOVE.W  (A1)+,D4
                MOVE.W  (A1)+,D5

                MOVE.W  4(A1),D1
                MOVE.W  CurCurve,D6
                MULS.W  D1,D6
                ASR.L   #6,D6                   ; Matches road curve scale!
                SUB.W   PlayerOffX,D6
                CMPI.W  #-65,D6
                BGE.S   .oc_hi
                MOVE.W  #-65,D6
.oc_hi:
                CMPI.W  #65,D6
                BLE.S   .oc_ok
                MOVE.W  #65,D6
.oc_ok:
                ADDI.W  #820,D6

                MOVE.W  2(A2),D1
                BEQ.S   .side_l
                CMPI.W  #1,D1
                BEQ.S   .side_r
                LSR.W   #2,D3
                ADD.W   D3,D6
                BRA.S   .center_done
.side_l:
                SUB.W   D3,D6
                BRA.S   .center_done
.side_r:
                ADD.W   D3,D6
.center_done:
                SUB.W   D4,D6

                MOVE.L  4(A2),A0
                TST.W   StressStage
                BNE.S   .emit_cached_tiles

                MOVEQ   #0,D1
                MOVE.B  3(A1),D1
                LSL.W   #2,D1
                MOVE.W  D2,(A4)+
                MOVE.W  D6,(A4)+
                MOVE.L  (A0,D1.W),(A4)+
                MOVE.W  (A1)+,(A4)+
                MOVE.B  (A1)+,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$C0,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  D5,(A4)+
                ADDQ.W  #1,EmittedSprCnt
                BRA.S   .obj_next

.emit_cached_tiles:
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
                TST.W   StressStage
                BEQ.S   .adv_t
                CMPI.W  #NUM_OBJS,D7
                BGE.S   .skip_adv
.adv_t:
                MOVE.W  (A2),D0
                CMPI.W  #2,2(A2)
                BNE.S   .adv_scenery
                ADDQ.W  #1,D0
                BRA.S   .adv_store
.adv_scenery:
                MOVE.W  CarSpeed,D1
                LSR.W   #6,D1
                ADD.W   D1,D0
.adv_store:
                ANDI.W  #$00FF,D0
                MOVE.W  D0,(A2)
.skip_adv:
                ADDQ.L  #8,A2
                DBF     D7,.obj_loop

                ; --------------------------------------------------------------
                ; 6) 6-Frame Animated Metallic Ferrari split into 8 x (128x8 = 1024B EXACT Pattern Cache!)
                ;    Emitted at vpos = 236, 244, ..., 292 AFTER Road Slices (stable sort keeps Car ON TOP!)
                ; --------------------------------------------------------------
                MOVE.W  SteerDir,D0
                ADDQ.W  #1,D0                   ; 0=L, 1=C, 2=R
                ADD.W   D0,D0
                MOVE.L  FrameCnt,D1
                LSR.L   #1,D1
                ANDI.W  #1,D1
                ADD.W   D1,D0
                LSL.W   #2,D0
                LEA     CarPosePtrs,A0
                MOVE.L  (A0,D0.W),D4            ; Base ptr to 128x64 car

                MOVE.W  #692,D2                 ; Centered: 820 - 128 = 692
                MOVE.W  SteerDir,D3
                ASL.W   #3,D3
                ADD.W   D3,D2

                MOVE.W  #236,D1                 ; Matches Road Slice 12..19 vpos!
                MOVEQ   #7,D7                   ; 8 strips x 8 lines (1024B each!)
.car_strip_loop:
                MOVE.W  D1,(A4)+                ; vpos (236, 244, ..., 292)
                MOVE.W  D2,(A4)+                ; hpos
                MOVE.L  D4,(A4)+                ; data_ptr (+1024B per strip)
                MOVE.W  #8,(A4)+                ; height = 8 (8*16 = 128 words = 1024B Pattern Cache!)
                MOVE.B  #16,(A4)+               ; width_b = 16 (128 px)
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$F0,(A4)+              ; prio = $F0
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0601,(A4)+            ; BLEND=11 + 2x X-scale
                ADDQ.W  #8,D1
                ADDI.L  #1024,D4
                DBF     D7,.car_strip_loop
                ADDQ.W  #8,EmittedSprCnt

                ; Animated Rear-Tire Water Spray Mist during Storm (vpos=268, 276, 284, 292)!
                TST.W   StormActive
                BEQ.S   .chk_flame
                MOVE.L  Spray0Ptr,D5
                BTST    #1,FrameCnt+3
                BEQ.S   .spray_emit
                MOVE.L  Spray1Ptr,D5
.spray_emit:
                MOVE.W  #268,D6
                MOVEQ   #3,D7                   ; 4 strips x 8 lines (512B each -> Pattern Cache!)
.sp_strip_loop:
                MOVE.W  D6,(A4)+
                MOVE.W  D2,(A4)+                ; Covers rear tires at 2x X-scale (128 ticks, saves RMW cycles!)
                MOVE.L  D5,(A4)+
                MOVE.W  #8,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$F2,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0601,(A4)+            ; BLEND=11 + 2x X-scale (saves 128 cycles/line!)
                ADDQ.W  #8,D6
                ADDI.L  #512,D5
                DBF     D7,.sp_strip_loop
                ADDQ.W  #4,EmittedSprCnt
.chk_flame:
                ; Twin Blue/Orange Turbo Exhaust Flames when CarSpeed >= 245 (vpos=276, 284, 292)!
                CMPI.W  #245,CarSpeed
                BLT.S   .no_flame
                MOVE.L  Flame0Ptr,D5
                BTST    #1,FrameCnt+3
                BEQ.S   .flame_emit
                MOVE.L  Flame1Ptr,D5
.flame_emit:
                ADDI.W  #64,D2                  ; Centered behind quad exhausts
                MOVE.W  #276,D6
                MOVEQ   #2,D7                   ; 3 strips x 8 lines (512B each!)
.fl_strip_loop:
                MOVE.W  D6,(A4)+
                MOVE.W  D2,(A4)+
                MOVE.L  D5,(A4)+
                MOVE.W  #8,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$F4,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0601,(A4)+            ; BLEND=11 + 2x X-scale
                ADDQ.W  #8,D6
                ADDI.L  #512,D5
                DBF     D7,.fl_strip_loop
                ADDQ.W  #3,EmittedSprCnt
.no_flame:
                ; --------------------------------------------------------------
                ; 7) Lightweight 3-Sheet Staggered Rain during Storm (0 OVR fillrate budget!)
                ;    64x64 @ 2x X-scale x 2x Y-scale = 128x128 each, staggered -> max 256 px/line!
                ; --------------------------------------------------------------
                TST.W   StormActive
                BEQ.S   .rain_done
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #3,D0
                CMPI.W  #3,D0
                BNE.S   .r_idx_ok
                MOVEQ   #0,D0
.r_idx_ok:
                LSL.W   #2,D0
                LEA     RainFramePtrs,A0
                MOVE.L  (A0,D0.W),D5

                MOVE.L  FrameCnt,D0
                MOVE.W  D0,D2
                MULU.W  #14,D2
                ANDI.W  #$003F,D2               ; 0..63 Y-drift
                MOVE.W  D0,D3
                MULU.W  #6,D3
                ANDI.W  #$003F,D3               ; 0..63 X-drift

                ; 2 lightweight diagonal rain sheets (1x X-scale = 64 px wide, zero OVR!)
                MOVE.W  #64,D4
                ADD.W   D2,D4
                MOVE.W  #380,D1
                SUB.W   D3,D1
                MOVEQ   #1,D7
.rain_col:
                MOVE.W  D4,(A4)+                ; vpos
                MOVE.W  D1,(A4)+                ; hpos
                MOVE.L  D5,(A4)+                ; data_ptr
                MOVE.W  #64,(A4)+               ; height = 64 @ 2x Y-scale = 128 lines
                MOVE.B  #8,(A4)+                ; width_b = 8 (64 px @ 1x X-scale = 64 ticks!)
                MOVE.B  #33,(A4)+               ; fmt = 33
                MOVE.B  #$FC,(A4)+              ; prio = $FC
                MOVE.B  #$FF,(A4)+              ; alpha
                MOVE.W  #$0608,(A4)+            ; ctrl = BLEND=11 + 1x X-scale + 2x Y-scale!
                ADDQ.W  #1,EmittedSprCnt
                ADDI.W  #560,D1
                ADDI.W  #32,D4
                DBF     D7,.rain_col
.rain_done:
                ; Sentinel (height = 0)
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+

                MOVE.W  EmittedSprCnt,D7
                MOVE.W  D7,CurTotalSpr
                BSR     Sort_Descriptors

                MOVE.L  A5,D0
                TST.W   UseDDR3
                BEQ.S   .main_ptr_rdy
                BSR     UploadDescList_DDR3
.main_ptr_rdy:
                MOVE.L  D0,-(SP)
                BSR     WaitField
                MOVE.L  (SP)+,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL
                EORI.W  #1,BufToggle
                ADDQ.L  #1,FrameCnt

                BSR     Update_Storm_Audio

                MOVE.L  FrameCnt,D0
                ANDI.W  #7,D0
                BNE.S   .chk_exit
                BSR     Draw_Top_Bar

.chk_exit:
                BTST    #2,POTGOR
                BEQ     .done_demo

                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$45,D0                 ; ESC = Exit
                BEQ     .done_demo
                CMPI.B  #$11,D0                 ; W = Toggle Storm ON/OFF
                BNE.S   .w_rel
                TST.W   WKeyLock
                BNE.S   .chk_tab
                MOVE.W  #1,WKeyLock
                MOVE.W  #1,StormManual
                EORI.W  #1,StormActive
                BRA.S   .chk_tab
.w_rel:
                CLR.W   WKeyLock
.chk_tab:
                CMPI.B  #$42,D0                 ; TAB = Stress Stage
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
; Photorealistic 7-Second Cinematic Intro ("STORM RUN") + 32ch Cinema Audio
; Skippable anytime via SPACE ($40), RETURN ($44) or LMB!
; ==============================================================================
Run_Cinematic_Intro:
                MOVEM.L D2-D7/A2-A5,-(SP)

                ; Draw crisp intro header bar
                MOVE.L  ScreenPtr,A2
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
                MOVEQ   #48,D0
                MOVEQ   #11,D1
                JSR     _LVOMove(A6)
                LEA     sc_RastPort(A2),A1
                LEA     TxtIntroBar,A0
                MOVEQ   #TxtIntroBarEnd-TxtIntroBar,D0
                JSR     _LVOText(A6)

                ; Mute race lead/engine/arp initially; keep 24dB Moog Sub-Drone + Pad Swell
                LEA     AUDIO_EXT_BASE,A0
                MOVE.W  #$0000,AUD_VOL(A0)                      ; V0 Lead mute
                MOVE.W  #$0000,VOICE_STRIDE+AUD_VOL(A0)         ; V1 Lead mute
                MOVE.W  #5320,(2*VOICE_STRIDE)+AUD_PER(A0)      ; V2 Deep D2 drone
                MOVE.W  #$0000,(11*VOICE_STRIDE)+AUD_VOL(A0)    ; V11 mute until rev
                MOVE.W  #$0000,(12*VOICE_STRIDE)+AUD_VOL(A0)    ; V12 mute until rev
                MOVE.W  #$0000,(13*VOICE_STRIDE)+AUD_VOL(A0)    ; V13 turbo mute
                MOVE.W  #$0000,(15*VOICE_STRIDE)+AUD_VOL(A0)    ; V15 echo mute
                MOVE.W  #$0000,(20*VOICE_STRIDE)+AUD_VOL(A0)    ; V20 arp mute
                MOVE.W  #$0000,(21*VOICE_STRIDE)+AUD_VOL(A0)    ; V21 arp mute

                MOVEQ   #0,D7                   ; D7 = intro frame (0..349 = 7.0s)
.intro_loop:
                ; Select double buffer
                TST.W   BufToggle
                BNE.S   .in_buf_b
                MOVE.L  DescPtrA,A5
                BRA.S   .in_buf_ok
.in_buf_b:
                MOVE.L  DescPtrB,A5
.in_buf_ok:
                MOVE.L  A5,A4
                CLR.W   EmittedSprCnt

                ; 1) Full-screen photorealistic storm-sunset highway backdrop (2x 320x120 @ 2x X, 2x Y)
                MOVE.W  #60,(A4)+               ; vpos (y=16..255)
                MOVE.W  #180,(A4)+              ; hpos left
                MOVE.L  IntroBgLPtr,(A4)+
                MOVE.W  #120,(A4)+              ; 120 * 2 = 240 screen lines!
                MOVE.B  #32,(A4)+
                MOVE.B  #22,(A4)+
                MOVE.B  #$20,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0009,(A4)+            ; 2x X-scale ($0001) + 2x Y-scale ($0008)

                MOVE.W  #60,(A4)+
                MOVE.W  #820,(A4)+              ; hpos right
                MOVE.L  IntroBgRPtr,(A4)+
                MOVE.W  #120,(A4)+
                MOVE.B  #32,(A4)+
                MOVE.B  #22,(A4)+
                MOVE.B  #$20,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0009,(A4)+
                ADDQ.W  #2,EmittedSprCnt

                ; 2) 4x Animated Flapping Sunset Birds soaring across backdrop
                LEA     BirdTable,A2
                MOVEQ   #3,D6
.in_bird_loop:
                MOVE.W  (A2),D2
                MOVE.W  2(A2),D3
                MOVE.W  4(A2),D4
                ADD.W   D4,D2
                CMPI.W  #1520,D2
                BLT.S   .in_bx_ok
                MOVE.W  #120,D2
.in_bx_ok:
                MOVE.W  D2,(A2)
                MOVE.W  D7,D0
                ADD.W   D4,D0
                LSR.W   #2,D0
                ANDI.W  #3,D0
                LSL.W   #2,D0
                LEA     BirdFramePtrs,A0
                MOVE.L  (A0,D0.W),D5
                MOVE.W  D3,(A4)+
                MOVE.W  D2,(A4)+
                MOVE.L  D5,(A4)+
                MOVE.W  #32,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$50,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$061B,(A4)+
                ADDQ.W  #1,EmittedSprCnt
                ADDQ.L  #6,A2
                DBF     D6,.in_bird_loop

                ; 3) Jagged Plasma Lightning Bolt on frames 115..123 and 240..247
                MOVEQ   #0,D0
                CMPI.W  #115,D7
                BLT.S   .in_no_bolt
                CMPI.W  #124,D7
                BLT.S   .in_do_bolt
                CMPI.W  #240,D7
                BLT.S   .in_no_bolt
                CMPI.W  #248,D7
                BGE.S   .in_no_bolt
.in_do_bolt:
                MOVE.W  D7,D0
                ANDI.W  #1,D0
                LSL.W   #2,D0
                LEA     BoltFramePtrs,A0
                MOVE.L  (A0,D0.W),D5
                MOVE.W  #56,(A4)+
                MOVE.W  #680,(A4)+
                MOVE.L  D5,(A4)+
                MOVE.W  #128,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$D0,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$0602,(A4)+            ; 4x X-scale massive bolt!
                ADDQ.W  #1,EmittedSprCnt
.in_no_bolt:
                ; 4) Photorealistic Chrome 3D "STORM RUN" Logo Zoom-In (256x64 @ 2x X-scale = 512 Hires px!)
                CMPI.W  #15,D7
                BGE.S   .logo_s1
                MOVE.W  #98,D2                  ; 1/4x zoom
                MOVE.W  #756,D3
                MOVE.W  #$0624,D4
                BRA.S   .logo_emit
.logo_s1:
                CMPI.W  #32,D7
                BGE.S   .logo_s2
                MOVE.W  #90,D2                  ; 1/2x zoom
                MOVE.W  #692,D3
                MOVE.W  #$061B,D4
                BRA.S   .logo_emit
.logo_s2:
                CMPI.W  #52,D7
                BGE.S   .logo_full
                MOVE.W  #78,D2                  ; 1x zoom
                MOVE.W  #564,D3
                MOVE.W  #$0600,D4
                BRA.S   .logo_emit
.logo_full:
                ; Full 2x X-scale (512 ticks wide, centered at 820 - 256 = 564 -> 308..1332? 256*2=512 ticks -> hpos=564!)
                MOVE.W  #74,D2
                MOVE.W  D7,D0
                LSR.W   #3,D0
                ANDI.W  #3,D0
                CMPI.W  #2,D0
                BLT.S   .logo_bob
                NEG.W   D0
                ADDQ.W  #3,D0
.logo_bob:
                ADD.W   D0,D2                   ; Gentle hover
                MOVE.W  #564,D3
                MOVE.W  #$0601,D4               ; BLEND=11 + 2x X-scale
.logo_emit:
                MOVE.W  D2,(A4)+
                MOVE.W  D3,(A4)+
                MOVE.L  IntroLogoPtr,(A4)+
                MOVE.W  #64,(A4)+
                MOVE.B  #32,(A4)+               ; 32 * 8 = 256 px wide!
                MOVE.B  #33,(A4)+               ; ID 33 HAM_Alpha_3_6464
                MOVE.B  #$E0,(A4)+              ; Foreground title
                MOVE.B  #$FF,(A4)+
                MOVE.W  D4,(A4)+
                ADDQ.W  #1,EmittedSprCnt

                ; 5) Massive Hero Ferrari Close-Up (128x64 @ 4x X-scale x 2x Y-scale = 512x128!)
                ;    Rolls smoothly up from vpos=260 to vpos=172 over frames 0..88!
                MOVE.W  #260,D2
                MOVE.W  D7,D0
                CMPI.W  #88,D0
                BLE.S   .car_roll
                MOVE.W  #88,D0
.car_roll:
                SUB.W   D0,D2                   ; 260 -> 172
                ; Subtle engine idle shake after rev (frame >= 130)
                CMPI.W  #130,D7
                BLT.S   .car_no_shk
                MOVE.W  D7,D1
                ANDI.W  #1,D1
                ADD.W   D1,D2
.car_no_shk:
                MOVE.W  D7,D0
                LSR.W   #1,D0
                ANDI.W  #1,D0
                ADDQ.W  #2,D0                   ; CarPosePtrs[2..3] = center wheel 0/1
                LSL.W   #2,D0
                LEA     CarPosePtrs,A0
                MOVE.L  (A0,D0.W),D5

                MOVE.W  D2,(A4)+                ; vpos
                MOVE.W  #564,(A4)+              ; centered: 820 - 256 = 564 (128*4=512 ticks wide!)
                MOVE.L  D5,(A4)+
                MOVE.W  #64,(A4)+
                MOVE.B  #16,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$F0,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$060A,(A4)+            ; BLEND=11 + 4x X-scale + 2x Y-scale!
                ADDQ.W  #1,EmittedSprCnt

                ; Twin Afterburner Flames ignite on V12 Rev (frame >= 132)!
                CMPI.W  #132,D7
                BLT.S   .in_no_flame
                MOVE.L  Flame0Ptr,D5
                BTST    #1,D7
                BEQ.S   .in_fl_ok
                MOVE.L  Flame1Ptr,D5
.in_fl_ok:
                ADDI.W  #88,D2                  ; Exhausts at 2x Y-scale
                MOVE.W  D2,(A4)+
                MOVE.W  #692,(A4)+              ; Centered behind quad pipes
                MOVE.L  D5,(A4)+
                MOVE.W  #32,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$F4,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$060A,(A4)+            ; 4x X-scale + 2x Y-scale massive afterburner!
                ADDQ.W  #1,EmittedSprCnt
.in_no_flame:
                ; 6) Driving Rain starts after first thunderclap (frame >= 120)
                CMPI.W  #120,D7
                BLT.S   .in_rain_done
                MOVE.W  D7,D0
                LSR.W   #1,D0
                ANDI.W  #1,D0
                LSL.W   #2,D0
                LEA     RainFramePtrs,A0
                MOVE.L  (A0,D0.W),D5
                MOVE.W  D7,D2
                MULU.W  #14,D2
                ANDI.W  #$003F,D2
                ADDI.W  #60,D2
                MOVEQ   #3,D6
                MOVE.W  #200,D1
.in_r_col:
                MOVE.W  D2,(A4)+
                MOVE.W  D1,(A4)+
                MOVE.L  D5,(A4)+
                MOVE.W  #64,(A4)+
                MOVE.B  #8,(A4)+
                MOVE.B  #33,(A4)+
                MOVE.B  #$FC,(A4)+
                MOVE.B  #$FF,(A4)+
                MOVE.W  #$060A,(A4)+
                ADDQ.W  #1,EmittedSprCnt
                ADDI.W  #320,D1
                DBF     D6,.in_r_col
.in_rain_done:
                ; Sentinel
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+
                CLR.L   (A4)+

                ; Y-Sort descriptors & swap in VBlank
                MOVE.W  D7,-(SP)
                MOVE.W  EmittedSprCnt,D7
                BSR     Sort_Descriptors
                MOVE.W  (SP)+,D7

                MOVE.L  A5,D0
                TST.W   UseDDR3
                BEQ.S   .intro_ptr_rdy
                BSR     UploadDescList_DDR3
.intro_ptr_rdy:
                MOVE.L  D0,-(SP)
                BSR     WaitField
                MOVE.L  (SP)+,D0
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_HI
                SWAP    D0
                MOVE.W  D0,SPR_LIST_PTR_LO
                MOVE.W  #$0009,SPR_CTRL
                EORI.W  #1,BufToggle

                ; --- Cinematic 32-Channel Audio Choreography ---
                ; Smooth 24dB Moog Sub-Drone filter opening (frames 0..180: index 4 -> 48)
                MOVE.W  D7,D0
                LSR.W   #2,D0
                CMPI.W  #44,D0
                BLE.S   .in_bq_ok
                MOVE.W  #44,D0
.in_bq_ok:
                ADDQ.W  #4,D0
                MOVE.W  D0,D2
                LEA     AUDIO_EXT_BASE+(2*VOICE_STRIDE),A0
                BSR     SetVoiceBiquad
                LEA     AUDIO_EXT_BASE+(3*VOICE_STRIDE),A0
                MOVE.W  D2,D0
                BSR     SetVoiceBiquad

                ; Frame 115 & 240: Electric Sky Flash + Massive Stereo Thunder Boom!
                CMPI.W  #115,D7
                BEQ.S   .in_trig_th
                CMPI.W  #240,D7
                BNE.S   .in_chk_th_end
.in_trig_th:
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #10,D1
                MOVEQ   #15,D2
                MOVEQ   #15,D3
                JSR     _LVOSetRGB4(A6)
                LEA     AUDIO_EXT_BASE+(18*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
                LEA     VOICE_STRIDE(A0),A0
                MOVE.W  #$0001,AUD_CMD(A0)
                ; Fade in Stereo Rain Ambience
                LEA     AUDIO_EXT_BASE+(16*VOICE_STRIDE),A0
                MOVE.W  #$381C,AUD_VOL(A0)
                MOVE.W  #$1C38,VOICE_STRIDE+AUD_VOL(A0)
                BRA.S   .in_chk_rev
.in_chk_th_end:
                CMPI.W  #122,D7
                BEQ.S   .in_rest_bg
                CMPI.W  #246,D7
                BNE.S   .in_chk_rev
.in_rest_bg:
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #1,D1
                MOVEQ   #1,D2
                MOVEQ   #4,D3
                JSR     _LVOSetRGB4(A6)

.in_chk_rev:
                ; Frame 130 & 255: Dramatic 16-Bit BE V12 Engine Ignition & Rev Roar!
                CMPI.W  #130,D7
                BEQ.S   .in_do_rev
                CMPI.W  #255,D7
                BNE.S   .in_chk_arp
.in_do_rev:
                LEA     AUDIO_EXT_BASE+(11*VOICE_STRIDE),A0
                MOVE.L  RevSfxPtr,D1
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #4096,AUD_LENL(A0)
                MOVE.W  #2083,AUD_PER(A0)       ; 12 kHz V12 roar
                MOVE.W  #$B0B0,AUD_VOL(A0)
                MOVE.W  #$0183,AUD_CTRL(A0)     ; 16-bit + One-Shot + Biquad
                MOVEQ   #40,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

.in_chk_arp:
                ; Frames 210..349: Synthwave Arpeggio Riser + 80s Drum Build-Up!
                CMPI.W  #210,D7
                BLT.S   .in_chk_skip
                MOVE.W  D7,D0
                ANDI.W  #7,D0
                BNE.S   .in_chk_skip
                ; Kick on every 8 frames (building tension!)
                LEA     AUDIO_EXT_BASE+(8*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
                ; Rising arpeggio on V20-V21
                MOVE.W  D7,D1
                SUBI.W  #210,D1
                LSR.W   #3,D1
                ANDI.W  #3,D1
                ADD.W   D1,D1
                LEA     PadChords,A0
                MOVE.W  (A0,D1.W),D2
                LSR.W   #1,D2
                LEA     AUDIO_EXT_BASE+(20*VOICE_STRIDE),A0
                MOVE.W  D2,AUD_PER(A0)
                MOVE.W  #$3814,AUD_VOL(A0)
                ADDQ.W  #3,D2
                MOVE.W  D2,VOICE_STRIDE+AUD_PER(A0)
                MOVE.W  #$1438,VOICE_STRIDE+AUD_VOL(A0)

.in_chk_skip:
                ; Allow instant skip with LMB, SPACE ($40), RETURN ($44)
                BTST    #6,$BFE001
                BEQ.S   .intro_done
                CMPI.W  #15,D7
                BLT.S   .in_next
                MOVE.B  CIAA_SDR,D0
                NOT.B   D0
                ROR.B   #1,D0
                CMPI.B  #$40,D0                 ; SPACE
                BEQ.S   .intro_done
                CMPI.B  #$44,D0                 ; RETURN
                BEQ.S   .intro_done
                CMPI.B  #$45,D0                 ; ESC -> skip straight out
                BEQ.S   .intro_done
.in_next:
                ADDQ.W  #1,D7
                CMPI.W  #350,D7
                BLT     .intro_loop

.intro_done:
                ; Restore dark navy COLOR00 & grass green below horizon
                MOVE.L  ScreenPtr,A2
                MOVE.L  GfxBase,A6
                LEA     sc_ViewPort(A2),A0
                MOVEQ   #0,D0
                MOVEQ   #1,D1
                MOVEQ   #1,D2
                MOVEQ   #4,D3
                JSR     _LVOSetRGB4(A6)
                MOVEM.L (SP)+,D2-D7/A2-A5
                RTS

; ==============================================================================
; Fast Comb-Sort + Insertion-Sort on 16-Byte Descriptors (by +0.W vpos)
; ==============================================================================
Sort_Descriptors:
                MOVEM.L D0-D7/A0-A3,-(SP)
                CMPI.W  #2,D7
                BLT     .sd_done
                MOVE.W  D7,D6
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
                MOVE.W  (A0),D5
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
; Top Telemetry & Weather HUD Bar
; ==============================================================================
FmtDec2:
                EXT.L   D0
                DIVU.W  #10,D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                SWAP    D0
                ADDI.B  #'0',D0
                MOVE.B  D0,(A0)+
                RTS

FmtDec3:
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

FmtDec5:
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

                LEA     HudWth,A0
                TST.W   StormActive
                BEQ.S   .w_sun
                MOVE.B  #'S',(A0)+
                MOVE.B  #'T',(A0)+
                MOVE.B  #'R',(A0)+
                MOVE.B  #'M',(A0)+
                BRA.S   .w_done
.w_sun:
                MOVE.B  #'S',(A0)+
                MOVE.B  #'U',(A0)+
                MOVE.B  #'N',(A0)+
                MOVE.B  #' ',(A0)+
.w_done:
                MOVE.W  CurTotalSpr,D0
                LEA     HudSpr,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_SPR,D0
                ANDI.W  #$03FF,D0
                LEA     HudMax,A0
                BSR     FmtDec3

                MOVE.W  SPR_PERF_CYC,D0
                CMP.W   PeakCyc,D0
                BLS.S   .no_peak_cyc
                MOVE.W  D0,PeakCyc
.no_peak_cyc:
                LEA     HudCyc,A0
                BSR     FmtDec5

                MOVE.W  PeakCyc,D0
                LEA     HudMaxCyc,A0
                BSR     FmtDec5

                MOVE.W  SPR_STATUS,D0
                LSR.W   #8,D0
                ANDI.W  #$00FF,D0
                CMP.W   PeakOvr,D0
                BLS.S   .no_peak_ovr
                MOVE.W  D0,PeakOvr
.no_peak_ovr:
                LEA     HudOvr,A0
                BSR     FmtDec3

                MOVE.W  PeakOvr,D0
                LEA     HudMaxOvr,A0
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
                MOVEQ   #8,D0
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
; 22-Voice 32-Channel Hardware Audio Engine ($DFF400) — Synthwave + Storm + V12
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

SetVoiceBiquad:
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

Init_Storm_Audio:
                MOVE.W  #$000F,CUSTOM_BASE+DMACON
                BSR     Silence_All_Voices

                ; V0 & V1: Stereo Detuned Lead
                LEA     AUDIO_EXT_BASE,A0
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1330,AUD_PER(A0)
                MOVE.W  #$5424,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #38,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V1
                MOVE.L  SawPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1336,AUD_PER(A0)
                MOVE.W  #$2454,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #42,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V2 -> V3: 24dB Moog-Cascaded Acid Bassline
                LEA     VOICE_STRIDE(A0),A0     ; V2
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #5320,AUD_PER(A0)
                MOVE.W  #$B0B0,AUD_VOL(A0)
                MOVE.W  #$2181,AUD_CTRL(A0)
                MOVEQ   #20,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V3
                MOVE.W  #0,AUD_PTRH(A0)
                MOVE.W  #0,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  #0,AUD_LENL(A0)
                MOVE.W  #521,AUD_PER(A0)
                MOVE.W  #$9494,AUD_VOL(A0)
                MOVE.W  #$0581,AUD_CTRL(A0)
                MOVEQ   #20,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V4..V7: 4-Voice Stereo Warm Pad Chords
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

                ; V8..V10: One-Shot 16-bit BE PCM Drum Kit
                LEA     VOICE_STRIDE(A0),A0     ; V8 Kick
                MOVE.L  KickPtr,D1
                MOVE.W  #2048,D2
                BSR     .set_ptr_len
                MOVE.W  #1562,AUD_PER(A0)
                MOVE.W  #$9494,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V9 Snare
                MOVE.L  SnarePtr,D1
                MOVE.W  #2560,D2
                BSR     .set_ptr_len
                MOVE.W  #1562,AUD_PER(A0)
                MOVE.W  #$7C7C,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V10 Hi-Hat
                MOVE.L  HiHatPtr,D1
                MOVE.W  #1024,D2
                BSR     .set_ptr_len
                MOVE.W  #1136,AUD_PER(A0)
                MOVE.W  #$4450,AUD_VOL(A0)
                MOVE.W  #$0003,AUD_CTRL(A0)

                ; V11..V13: V12 Engine + Sub-Exhaust + Ring-Mod Turbo
                LEA     VOICE_STRIDE(A0),A0     ; V11
                MOVE.L  EnginePtr,D1
                MOVE.W  #256,D2
                BSR     .set_ptr_len
                MOVE.W  #2200,AUD_PER(A0)
                MOVE.W  #$4848,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #18,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V12
                MOVE.L  SawPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #4400,AUD_PER(A0)
                MOVE.W  #$2828,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #14,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V13 Ring-Mod Turbo
                MOVE.L  TriPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #680,AUD_PER(A0)
                MOVE.W  #$1616,AUD_VOL(A0)
                MOVE.W  #$1181,AUD_CTRL(A0)
                MOVEQ   #48,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V14: Tire Screech (Slew-Rate Volume)
                LEA     VOICE_STRIDE(A0),A0     ; V14
                MOVE.L  ScreechPtr,D1
                MOVE.W  #512,D2
                BSR     .set_ptr_len
                MOVE.W  #1400,AUD_PER(A0)
                MOVE.W  #$0000,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #52,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V15: Stereo Lead Echo Tail
                LEA     VOICE_STRIDE(A0),A0     ; V15
                MOVE.L  PulsePtr,D1
                BSR     .set_ptr_128
                MOVE.W  #1330,AUD_PER(A0)
                MOVE.W  #$162E,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #30,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V16 & V17: Stereo Continuous Rain Ambience (Biquad LP, Slew-Rate Vol!)
                LEA     VOICE_STRIDE(A0),A0     ; V16 Rain L
                MOVE.L  RainSfxPtr,D1
                MOVE.W  #2048,D2
                BSR     .set_ptr_len
                MOVE.W  #1180,AUD_PER(A0)
                MOVE.W  #$0000,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #36,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V17 Rain R (slightly detuned for wide stereo)
                MOVE.L  RainSfxPtr,D1
                MOVE.W  #2048,D2
                BSR     .set_ptr_len
                MOVE.W  #1290,AUD_PER(A0)
                MOVE.W  #$0000,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #34,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                ; V18 & V19: Stereo Rolling Thunder Boom (5120B One-Shot + Deep Biquad LP)
                LEA     VOICE_STRIDE(A0),A0     ; V18 Thunder L
                MOVE.L  ThunderPtr,D1
                MOVE.W  #5120,D2
                BSR     .set_ptr_len
                MOVE.W  #3125,AUD_PER(A0)       ; ~8 kHz deep rumble
                MOVE.W  #$C878,AUD_VOL(A0)
                MOVE.W  #$0183,AUD_CTRL(A0)     ; 16-bit + One-Shot + Biquad!
                MOVEQ   #22,D0
                BSR     SetVoiceBiquad

                LEA     VOICE_STRIDE(A0),A0     ; V19 Thunder R (deeper sub-octave stereo)
                MOVE.L  ThunderPtr,D1
                MOVE.W  #5120,D2
                BSR     .set_ptr_len
                MOVE.W  #3520,AUD_PER(A0)
                MOVE.W  #$78C8,AUD_VOL(A0)
                MOVE.W  #$0183,AUD_CTRL(A0)
                MOVEQ   #18,D0
                BSR     SetVoiceBiquad

                ; V20 & V21: Stereo High-Octave Synthwave Arpeggio Shimmer!
                LEA     VOICE_STRIDE(A0),A0     ; V20 Arp L
                MOVE.L  TriPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #665,AUD_PER(A0)
                MOVE.W  #$2A0E,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #48,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)

                LEA     VOICE_STRIDE(A0),A0     ; V21 Arp R
                MOVE.L  TriPtr,D1
                BSR     .set_ptr_128
                MOVE.W  #668,AUD_PER(A0)
                MOVE.W  #$0E2A,AUD_VOL(A0)
                MOVE.W  #$0181,AUD_CTRL(A0)
                MOVEQ   #46,D0
                BSR     SetVoiceBiquad
                MOVE.W  #$0001,AUD_CMD(A0)
                RTS

.set_ptr_128:
                MOVE.W  #128,D2
.set_ptr_len:
                SWAP    D1
                MOVE.W  D1,AUD_PTRH(A0)
                SWAP    D1
                MOVE.W  D1,AUD_PTRL(A0)
                MOVE.W  #0,AUD_LENH(A0)
                MOVE.W  D2,AUD_LENL(A0)
                RTS

Update_Storm_Audio:
                MOVEM.L D0-D5/A0-A2,-(SP)

                ADDQ.W  #1,SeqTick
                CMPI.W  #6,SeqTick
                BLT     .upd_continuous
                CLR.W   SeqTick

                MOVE.W  SeqStep,D4
                MOVE.W  D4,D0
                ADD.W   D0,D0

                ; Lead V0-V1
                LEA     LeadNotes,A2
                MOVE.W  (A2,D0.W),D1
                BEQ.S   .lead_rest
                LEA     AUDIO_EXT_BASE,A0
                MOVE.W  D1,AUD_PER(A0)
                MOVE.W  #$5022,AUD_VOL(A0)
                ADDQ.W  #5,D1
                MOVE.W  D1,VOICE_STRIDE+AUD_PER(A0)
                MOVE.W  #$2250,VOICE_STRIDE+AUD_VOL(A0)
                BRA.S   .upd_echo
.lead_rest:
                LEA     AUDIO_EXT_BASE,A0
                MOVE.W  #$160A,AUD_VOL(A0)
                MOVE.W  #$0A16,VOICE_STRIDE+AUD_VOL(A0)
.upd_echo:
                MOVE.W  D4,D2
                SUBQ.W  #3,D2
                ANDI.W  #63,D2
                ADD.W   D2,D2
                MOVE.W  (A2,D2.W),D1
                BEQ.S   .upd_arp
                LEA     AUDIO_EXT_BASE+(15*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)

.upd_arp:
                ; V20-V21 Fast 16th-Note Stereo Arpeggio Shimmer (half period of current bar chord!)
                MOVE.W  D4,D1
                LSR.W   #4,D1                   ; bar 0..3
                LSL.W   #2,D1
                MOVE.W  D4,D2
                ANDI.W  #3,D2                   ; chord tone 0..3
                ADD.W   D2,D1
                ADD.W   D1,D1
                LEA     PadChords,A2
                MOVE.W  (A2,D1.W),D3
                LSR.W   #1,D3                   ; +1 octave sparkle!
                LEA     AUDIO_EXT_BASE+(20*VOICE_STRIDE),A0
                MOVE.W  D3,AUD_PER(A0)
                ADDQ.W  #3,D3
                MOVE.W  D3,VOICE_STRIDE+AUD_PER(A0)

                ; Bass V2->V3
                LEA     BassNotes,A2
                MOVE.W  (A2,D0.W),D1
                LEA     AUDIO_EXT_BASE+(2*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)

                ; Pad Chords V4..V7
                MOVE.W  D4,D1
                ANDI.W  #15,D1
                BNE.S   .upd_drums
                MOVE.W  D4,D1
                LSR.W   #4,D1
                LSL.W   #3,D1
                LEA     PadChords,A2
                LEA     (A2,D1.W),A2
                LEA     AUDIO_EXT_BASE+(4*VOICE_STRIDE),A0
                MOVE.W  (A2)+,AUD_PER(A0)
                MOVE.W  (A2)+,VOICE_STRIDE+AUD_PER(A0)
                MOVE.W  (A2)+,(2*VOICE_STRIDE)+AUD_PER(A0)
                MOVE.W  (A2)+,(3*VOICE_STRIDE)+AUD_PER(A0)

.upd_drums:
                MOVE.W  D4,D1
                ANDI.W  #3,D1
                BNE.S   .chk_snare
                LEA     AUDIO_EXT_BASE+(8*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
.chk_snare:
                MOVE.W  D4,D1
                ANDI.W  #7,D1
                CMPI.W  #4,D1
                BNE.S   .trig_hh
                LEA     AUDIO_EXT_BASE+(9*VOICE_STRIDE),A0
                MOVE.W  #$0001,AUD_CMD(A0)
.trig_hh:
                LEA     AUDIO_EXT_BASE+(10*VOICE_STRIDE),A0
                MOVE.W  D4,D1
                ANDI.W  #1,D1
                BEQ.S   .hh_soft
                MOVE.W  #$4854,AUD_VOL(A0)
                BRA.S   .hh_go
.hh_soft:
                MOVE.W  #$2028,AUD_VOL(A0)
.hh_go:
                MOVE.W  #$0001,AUD_CMD(A0)

                ADDQ.W  #1,D4
                ANDI.W  #63,D4
                MOVE.W  D4,SeqStep

.upd_continuous:
                ; 24dB Moog Acid Bass LFO Sweep (V2 & V3)
                MOVE.L  FrameCnt,D0
                LSR.L   #1,D0
                ANDI.W  #$007F,D0
                CMPI.W  #64,D0
                BLT.S   .lfo_ok
                MOVE.W  #127,D1
                SUB.W   D0,D1
                MOVE.W  D1,D0
.lfo_ok:
                LSR.W   #1,D0
                ADDI.W  #10,D0
                LEA     AUDIO_EXT_BASE+(2*VOICE_STRIDE),A0
                MOVE.W  D0,D2
                BSR     SetVoiceBiquad
                LEA     AUDIO_EXT_BASE+(3*VOICE_STRIDE),A0
                MOVE.W  D2,D0
                BSR     SetVoiceBiquad

                ; V12 Engine 5-Speed RPM + Ring-Mod Turbo
                MOVE.W  CarSpeed,D0
                SUBI.W  #110,D0
                ANDI.W  #$003F,D0
                MOVE.W  #2900,D1
                MOVE.W  D0,D2
                MULU.W  #24,D2
                SUB.W   D2,D1
                LEA     AUDIO_EXT_BASE+(11*VOICE_STRIDE),A0
                MOVE.W  D1,AUD_PER(A0)
                MOVE.W  D0,D2
                LSR.W   #1,D2
                ADDI.W  #12,D2
                MOVE.W  D2,D0
                BSR     SetVoiceBiquad

                LEA     AUDIO_EXT_BASE+(12*VOICE_STRIDE),A0
                ADD.W   D1,D1
                MOVE.W  D1,AUD_PER(A0)

                LEA     AUDIO_EXT_BASE+(13*VOICE_STRIDE),A0
                MOVE.W  #1150,D1
                MOVE.W  CarSpeed,D2
                ADD.W   D2,D2
                SUB.W   D2,D1
                MOVE.W  D1,AUD_PER(A0)

                ; Slew-Rate-Limited Tire Screech (V14, max +/-4 per frame)
                MOVE.W  CurCurve,D0
                BPL.S   .sc_abs
                NEG.W   D0
.sc_abs:
                MOVEQ   #0,D1
                CMPI.W  #32,D0
                BLT.S   .sc_slew
                MOVEQ   #48,D1
.sc_slew:
                MOVE.W  ScreechVol,D2
                CMP.W   D1,D2
                BEQ.S   .upd_rain_vol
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
                OR.W    D2,D3
                LEA     AUDIO_EXT_BASE+(14*VOICE_STRIDE),A0
                MOVE.W  D3,AUD_VOL(A0)

.upd_rain_vol:
                ; Slew-Rate-Limited Stereo Rain Ambience (V16-V17, max +/-2 per frame)
                MOVEQ   #0,D1
                TST.W   StormActive
                BEQ.S   .rv_slew
                MOVEQ   #54,D1                  ; Smooth rain swell during storm
.rv_slew:
                MOVE.W  RainVol,D2
                CMP.W   D1,D2
                BEQ.S   .ua_done
                BGT.S   .rv_down
                ADDQ.W  #2,D2
                CMP.W   D1,D2
                BLE.S   .rv_apply
                MOVE.W  D1,D2
                BRA.S   .rv_apply
.rv_down:
                SUBQ.W  #2,D2
                BPL.S   .rv_apply
                MOVEQ   #0,D2
.rv_apply:
                MOVE.W  D2,RainVol
                MOVE.W  D2,D3
                LSL.W   #8,D3                   ; V16: L=RainVol, R=RainVol/2
                MOVE.W  D2,D4
                LSR.W   #1,D4
                OR.W    D4,D3
                LEA     AUDIO_EXT_BASE+(16*VOICE_STRIDE),A0
                MOVE.W  D3,AUD_VOL(A0)
                MOVE.W  D4,D3
                LSL.W   #8,D3                   ; V17: L=RainVol/2, R=RainVol
                OR.W    D2,D3
                MOVE.W  D3,VOICE_STRIDE+AUD_VOL(A0)
.ua_done:
                MOVEM.L (SP)+,D0-D5/A0-A2
                RTS

WaitField:
                MOVE.L  A6,-(SP)
                MOVE.L  GfxBase,A6
                JSR     _LVOWaitTOF(A6)
                MOVE.L  (SP)+,A6
                RTS

; ------------------------------------------------------------------------------
; Option-B DDR3 Upload Helpers ($DFF83C addr, $DFF83E data, SPR_STATUS[3/4])
; ------------------------------------------------------------------------------
UL_SetAddr:
                TST.W   SPR_UL_ADDR             ; Read resets ul_phase <= 0
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR          ; High word (addr[29:16])
                SWAP    D0
                MOVE.W  D0,SPR_UL_ADDR          ; Low word  (addr[15:0])
                RTS

UL_WaitDone:
                MOVE.W  #4095,D1
.ul_poll:
                MOVE.W  SPR_STATUS,D2
                BTST    #3,D2                   ; ul_busy?
                BNE.S   .ul_next
                BTST    #4,D2                   ; ul_done?
                BNE.S   .ul_ok
.ul_next:
                DBF     D1,.ul_poll
                ADDQ.W  #1,ULTimeouts
.ul_ok:
                RTS

; Upload entire SpriteBlob (ChipBase offset 0..size) to DDR3 offset 0..size
; Audio waveforms stay in Chip-RAM for audio_ext.v; sprite offsets match 1:1.
UploadBlob_DDR3:
                MOVEM.L D0-D4/A0,-(SP)
                MOVE.L  #DDR3_BASE,D0
                BSR     UL_SetAddr
                MOVE.L  ChipBase,A0
                MOVE.L  #(SpriteBlobEnd-SpriteBlobStart)/8,D3
.ub_loop:
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                BSR     UL_WaitDone
                SUBQ.L  #1,D3
                BNE.S   .ub_loop
                MOVEM.L (SP)+,D0-D4/A0
                RTS

; Upload sorted descriptor buffer A5 (EmittedSprCnt + zero sentinel) to DDR3
; Translates each descriptor's data_ptr by -ChipBase.
; Returns D0.L = DDR3 byte address of uploaded descriptor list.
UploadDescList_DDR3:
                MOVEM.L D1-D5/A0,-(SP)
                MOVE.L  ChipBase,D4
                SUB.L   #DDR3_BASE,D4           ; D4 = ChipBase - DDR3_BASE
                MOVE.L  A5,D5
                SUB.L   D4,D5                   ; D5 = DDR3 dest offset (>= $1000, non-zero!)
                MOVE.L  D5,D0
                BSR     UL_SetAddr
                MOVE.L  A5,A0
                MOVE.W  EmittedSprCnt,D3
                BEQ.S   .ud_sentinel
                SUBQ.W  #1,D3
.ud_loop:
                ; Qword 0: y(16), x(16), (data_ptr - ChipBase)(32)
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.L  (A0)+,D0
                SUB.L   D4,D0                   ; translate Chip-RAM -> DDR3 offset
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA
                SWAP    D0
                MOVE.W  D0,SPR_UL_DATA
                BSR     UL_WaitDone
                ; Qword 1: height(16), width_b/fmt(16), prio/alpha(16), ctrl(16)
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                MOVE.W  (A0)+,SPR_UL_DATA
                BSR     UL_WaitDone
                DBF     D3,.ud_loop
.ud_sentinel:
                ; 16-byte zero sentinel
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
                MOVE.L  D5,D0                   ; return DDR3 list address
                MOVEM.L (SP)+,D1-D5/A0
                RTS

; ==============================================================================
                SECTION Data,DATA
; ==============================================================================

IntName:        DC.B    "intuition.library",0
GfxName:        DC.B    "graphics.library",0
TxtIntroBar:    DC.B    "NANOMIG 85MHz HAM TRUECOLOR + 32CH AUDIO  [SPACE/LMB = RACE NOW]"
TxtIntroBarEnd:
                EVEN

StatusBuf:      DC.B    "L"
HudLap:         DC.B    "01 "
HudSpd:         DC.B    "230K "
HudWth:         DC.B    "STRM S:"
HudSpr:         DC.B    "048 M:"
HudMax:         DC.B    "000 C:"
HudCyc:         DC.B    "00000 MC:"
HudMaxCyc:      DC.B    "00000 O:"
HudOvr:         DC.B    "000 MO:"
HudMaxOvr:      DC.B    "000 [W=Stm TAB]"
StatusBufEnd:
                EVEN

IntBase:        DC.L    0
GfxBase:        DC.L    0
ScreenPtr:      DC.L    0
RawChipPtr:     DC.L    0
ChipBase:       DC.L    0
UseDDR3:        DC.W    0
ULTimeouts:     DC.W    0

FrameCnt:       DC.L    0
BufToggle:      DC.W    0
StressStage:    DC.W    0
TabLock:        DC.W    0
WKeyLock:       DC.W    0
TrackPos:       DC.W    0
TrackSub:       DC.W    0
LapNum:         DC.W    1
CarSpeed:       DC.W    230
CurCurve:       DC.W    0
PlayerOffX:     DC.W    0
SteerDir:       DC.W    0
SkyScroll:      DC.W    0
EmittedSprCnt:  DC.W    0
CurTotalSpr:    DC.W    48
PeakCyc:        DC.W    0
PeakOvr:        DC.W    0
SeqStep:        DC.W    0
SeqTick:        DC.W    0
ScreechVol:     DC.W    0
RainVol:        DC.W    0
StormActive:    DC.W    1
StormManual:    DC.W    0
BoltTimer:      DC.W    120
BoltFlash:      DC.W    0
BoltX:          DC.W    520

NewScreenDef:
                DC.W    0,0,640,256,2
                DC.B    0,1
                DC.W    $8000
                DC.W    $000F
                DC.L    0,0,0,0

; All Chip-RAM pointers relocated in one loop at startup!
RelocPtrsStart:
DescPtrA:       DC.L    DescBufA
DescPtrB:       DC.L    DescBufB
SkyLPtr:        DC.L    SprSkyL
SkyRPtr:        DC.L    SprSkyR
RoadPhasePtrs:  DC.L    SprRoadP0,SprRoadP1,SprRoadP2,SprRoadP3,SprRoadP4
CarPosePtrs:    DC.L    SprCarL0,SprCarL1,SprCarC0,SprCarC1,SprCarR0,SprCarR1
PalmMipPtrs:    DC.L    SprPalm64,SprPalm96,SprPalm128
BillMipPtrs:    DC.L    SprBill64,SprBill96,SprBill128
ChevMipPtrs:    DC.L    SprChev64,SprChev96,SprChev128
RivalMipPtrs:   DC.L    SprRival64,SprRival96,SprRival128
BirdFramePtrs:  DC.L    SprBird0,SprBird1,SprBird2,SprBird3
BoltFramePtrs:  DC.L    SprBolt0,SprBolt1,SprBolt2
RainFramePtrs:  DC.L    SprRain0,SprRain1,SprRain2
Spray0Ptr:      DC.L    SprSpray0
Spray1Ptr:      DC.L    SprSpray1
Flame0Ptr:      DC.L    SprFlame0
Flame1Ptr:      DC.L    SprFlame1
IntroBgLPtr:    DC.L    SprIntroBgL
IntroBgRPtr:    DC.L    SprIntroBgR
IntroLogoPtr:   DC.L    SprIntroLogo
SawPtr:         DC.L    WaveSawBE
PulsePtr:       DC.L    WavePulseBE
TriPtr:         DC.L    WaveTriBE
EnginePtr:      DC.L    WaveEngineBE
KickPtr:        DC.L    SfxKickBE
SnarePtr:       DC.L    SfxSnareBE
HiHatPtr:       DC.L    SfxHiHatBE
ScreechPtr:     DC.L    SfxScreechBE
RainSfxPtr:     DC.L    SfxRainBE
ThunderPtr:     DC.L    SfxThunderBE
RevSfxPtr:      DC.L    SfxRevBE
RelocPtrsEnd:

; 4 Sunset Birds: (x_hpos, y_vpos, speed/phase)
BirdTable:
                DC.W    280,68,3
                DC.W    620,82,2
                DC.W    940,74,4
                DC.W    1180,90,3

; 80-entry quadratic depth curve weights (256 at horizon -> 0 at bottom)
SliceCurveWTab:
                DC.W    256,250,243,237,231,225,219,213,207,202
                DC.W    196,190,185,180,174,169,164,159,154,149
                DC.W    144,139,134,130,125,121,117,112,108,104
                DC.W    100,96,92,88,85,81,77,74,71,67
                DC.W    64,61,58,55,52,49,46,44,41,38
                DC.W    36,34,31,29,27,25,23,21,19,17
                DC.W    16,14,13,11,10,9,7,6,5,4
                DC.W    4,3,2,1,1,1,0,0,0,0

StageObjCounts: DC.W    8,4,6,7
StripStepYTab:  DC.W    16,32,64,8,4,2,1,1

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
                DC.W    110,2
                DC.L    RivalMipPtrs
ObjTableEnd:

PadInitVols:    DC.W    $2616,$1626,$2212,$1222

LeadNotes:
                DC.W    1330,0,1118,0,888,0,1118,0, 746,0,888,0,665,0,888,0
                DC.W    838,0,888,0,1118,0,838,0, 888,0,1118,0,1330,0,1118,0
                DC.W    746,0,996,0,1185,0,996,0, 888,0,996,0,746,0,996,0
                DC.W    888,0,996,0,1185,0,888,0, 996,0,1185,0,1330,0,1185,0

BassNotes:
                DC.W    5320,2660,5320,2660,5320,2660,5320,2660
                DC.W    5320,2660,5320,2660,5320,2660,4474,2237
                DC.W    3352,1676,3352,1676,3352,1676,3352,1676
                DC.W    3352,1676,3352,1676,3352,1676,3352,1676
                DC.W    2986,1493,2986,1493,2986,1493,2986,1493
                DC.W    2986,1493,2986,1493,2986,1493,2986,1493
                DC.W    3551,1776,3551,1776,3551,1776,3551,1776
                DC.W    3551,1776,3551,1776,3986,1993,3551,1776

PadChords:
                DC.W    2660,2237,1776,1493
                DC.W    3352,2660,2237,1776
                DC.W    2986,2370,1993,1493
                DC.W    3551,2986,2370,1993

PerspTableSmooth: INCBIN "bins_v2/persp_table_smooth.bin"
CircuitTable:     INCBIN "bins_v2/circuit_table.bin"
PaletteData:      INCBIN "bins_storm_hd/palette.bin"
BiquadLPTab:      INCBIN "bins_v2/biquad_lp_tab.bin"

                CNOP    0,8
SpriteBlobStart:
DescBufA:       DS.B    (MAX_SPRITES+2)*16
DescBufB:       DS.B    (MAX_SPRITES+2)*16

SprSkyL:        INCBIN  "bins_storm_hd/sky_left.bin"
SprSkyR:        INCBIN  "bins_storm_hd/sky_right.bin"
SprRoadP0:      INCBIN  "bins_storm_hd/road_slices_p0.bin"
SprRoadP1:      INCBIN  "bins_storm_hd/road_slices_p1.bin"
SprRoadP2:      INCBIN  "bins_storm_hd/road_slices_p2.bin"
SprRoadP3:      INCBIN  "bins_storm_hd/road_slices_p3.bin"
SprRoadP4:      INCBIN  "bins_storm_hd/road_slices_p4.bin"

SprCarL0:       INCBIN  "bins_storm_hd/car_left_0.bin"
SprCarL1:       INCBIN  "bins_storm_hd/car_left_1.bin"
SprCarC0:       INCBIN  "bins_storm_hd/car_center_0.bin"
SprCarC1:       INCBIN  "bins_storm_hd/car_center_1.bin"
SprCarR0:       INCBIN  "bins_storm_hd/car_right_0.bin"
SprCarR1:       INCBIN  "bins_storm_hd/car_right_1.bin"

SprPalm64:      INCBIN  "bins_storm_hd/palm_64.bin"
SprPalm96:      INCBIN  "bins_storm_hd/palm_96.bin"
SprPalm128:     INCBIN  "bins_storm_hd/palm_128.bin"

SprBill64:      INCBIN  "bins_storm_hd/billboard_64.bin"
SprBill96:      INCBIN  "bins_storm_hd/billboard_96.bin"
SprBill128:     INCBIN  "bins_storm_hd/billboard_128.bin"

SprChev64:      INCBIN  "bins_storm_hd/chevron_64.bin"
SprChev96:      INCBIN  "bins_storm_hd/chevron_96.bin"
SprChev128:     INCBIN  "bins_storm_hd/chevron_128.bin"

SprRival64:     INCBIN  "bins_storm_hd/rival_64.bin"
SprRival96:     INCBIN  "bins_storm_hd/rival_96.bin"
SprRival128:    INCBIN  "bins_storm_hd/rival_128.bin"

SprBird0:       INCBIN  "bins_storm_hd/bird_0.bin"
SprBird1:       INCBIN  "bins_storm_hd/bird_1.bin"
SprBird2:       INCBIN  "bins_storm_hd/bird_2.bin"
SprBird3:       INCBIN  "bins_storm_hd/bird_3.bin"
SprBolt0:       INCBIN  "bins_storm_hd/lightning_0.bin"
SprBolt1:       INCBIN  "bins_storm_hd/lightning_1.bin"
SprBolt2:       INCBIN  "bins_storm_hd/lightning_2.bin"
SprRain0:       INCBIN  "bins_storm_hd/rain_0.bin"
SprRain1:       INCBIN  "bins_storm_hd/rain_1.bin"
SprRain2:       INCBIN  "bins_storm_hd/rain_2.bin"
SprSpray0:      INCBIN  "bins_storm_hd/spray_0.bin"
SprSpray1:      INCBIN  "bins_storm_hd/spray_1.bin"
SprFlame0:      INCBIN  "bins_storm_hd/flame_0.bin"
SprFlame1:      INCBIN  "bins_storm_hd/flame_1.bin"

                CNOP    0,8
WaveSawBE:      INCBIN  "bins_v2/wave_saw_be.bin"
WavePulseBE:    INCBIN  "bins_v2/wave_pulse_be.bin"
WaveTriBE:      INCBIN  "bins_v2/wave_tri_be.bin"
WaveEngineBE:   INCBIN  "bins_v2/wave_engine_be.bin"
SfxKickBE:      INCBIN  "bins_v2/sfx_kick_be.bin"
SfxSnareBE:     INCBIN  "bins_v2/sfx_snare_be.bin"
SfxHiHatBE:     INCBIN  "bins_v2/sfx_hihat_be.bin"
SfxScreechBE:   INCBIN  "bins_v2/sfx_screech_be.bin"
SfxRainBE:      INCBIN  "bins_storm/sfx_rain_be.bin"
SfxThunderBE:   INCBIN  "bins_storm/sfx_thunder_be.bin"
SfxRevBE:       INCBIN  "bins_storm_hd/sfx_rev_be.bin"
SprIntroBgL:    INCBIN  "bins_storm_hd/intro_bg_l.bin"
SprIntroBgR:    INCBIN  "bins_storm_hd/intro_bg_r.bin"
SprIntroLogo:   INCBIN  "bins_storm_hd/intro_logo.bin"
SpriteBlobEnd:

                END
