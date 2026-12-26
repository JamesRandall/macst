; Rasters: colour bars, a message on a wave, and a tune.
;
; The ST has sixteen colours, and nothing to change them but the processor.
; So timer B counts the lines of the picture as they go by, and interrupts at
; the end of each: that's just long enough to put in two new ones. The rest of
; the time, the processor moves the message along and bends it.
;
; Press Esc to stop.

	include	"hardware.i"

	section	main,code
Start:	bsr	Take
	bsr	Build
	bsr	Frame
	move.l	#Screen+255,d0
	clr.b	d0
	move.l	d0,Picture
	bsr	Show
	move.w	#WHITE,PALETTE+4.w
	move.w	#WHITE,PALETTE+6.w
	move.l	Picture,a4
	lea	160*24+2(a4),a4
	lea	Title,a3
	moveq	#13,d5
	bsr	Print
	bclr	#5,IMRB.w		; the system's clock can wait
	move.l	TBVEC.w,OldLine
	move.l	#Line,TBVEC.w
	bset	#0,IERA.w
	bset	#0,IMRA.w
	move.l	#Bars1,Where
	move.l	#Top,VBLVEC.w

Loop:	bsr	Frame
	bsr	Tune
	bsr	Bars
	bsr	Scroll
	bsr	Wave
	addq.w	#1,Time
	bsr	Escape
	tst.w	d0
	beq	Loop

	move.l	#Vbl,VBLVEC.w
	bclr	#0,IMRA.w
	bclr	#0,IERA.w
	clr.b	TBCR.w
	move.l	OldLine,TBVEC.w
	bra	Give

; The top of a picture: from the first line's colours again.
Top:	move.l	#Bars1+4,Where
	move.l	Bars1,PALETTE.w
	clr.b	TBCR.w
	move.b	#1,TBDR.w
	move.b	#8,TBCR.w		; every line that's shown
	bra	Vbl

; The end of a line: the next one's colours, for the background and the
; message.
Line:	move.l	a0,-(sp)
	move.l	Where,a0
	move.l	(a0)+,PALETTE.w
	move.l	a0,Where
	move.l	(sp)+,a0
	bclr	#0,ISRA.w
	rte

; The message's colours don't change: from white, through yellow, to red.
Build:	lea	Bars1,a0
	moveq	#0,d6
.l:	move.w	d6,d0
	sub.w	#70,d0
	bpl	.a
	moveq	#0,d0
.a:	lsr.w	#3,d0
	cmp.w	#13,d0
	bls	.b
	moveq	#13,d0
.b:	add.w	d0,d0
	lea	Fire,a1
	move.w	#0,(a0)+
	move.w	(a1,d0.w),(a0)+
	addq.w	#1,d6
	cmp.w	#201,d6
	bne	.l
	rts

; Three bars, going up and down.
Bars:	lea	Bars1,a0
	moveq	#24,d7
.clear:
	rept	8
	clr.w	(a0)
	addq.l	#4,a0
	endr
	dbra	d7,.clear
	lea	Shades,a2
	lea	Sine,a1
	move.w	Time,d6
	add.w	d6,d6
	moveq	#2,d7
.bar:	and.w	#255,d6
	move.w	d6,d0
	add.w	d0,d0
	move.w	(a1,d0.w),d0
	muls	#90*4,d0
	swap	d0			; 90 lines each way
	add.w	#92,d0
	lsl.w	#2,d0
	lea	Bars1,a0
	add.w	d0,a0
	moveq	#15,d5
.shade:	move.w	(a2)+,(a0)
	addq.l	#4,a0
	dbra	d5,.shade
	add.w	#28,d6
	dbra	d7,.bar
	rts

; Moves the message two dots along, and brings a letter on every sixteen.
Scroll:	lea	Strip,a0
	moveq	#15,d7
.row:	lea	42(a0),a0
	move.l	a0,a1
	moveq	#1,d6
.dot:	move.l	a1,a0
	and.b	#$ef,ccr		; nothing comes in at the end
	rept	21
	roxl.w	-(a0)
	endr
	dbra	d6,.dot
	move.l	a1,a0
	dbra	d7,.row
	subq.w	#1,Wait
	bpl	.x
	move.w	#7,Wait
	move.l	Next,a3
	moveq	#0,d0
	move.b	(a3)+,d0
	bne	.more
	lea	Message,a3
	move.b	(a3)+,d0
.more:	move.l	a3,Next
	move.l	FontPtr,a1
	add.w	d0,a1
	lea	Strip+40,a0
	moveq	#7,d7
.glyph:	move.b	(a1),d0			; each dot twice across, and down
	lea	256(a1),a1
	moveq	#7,d6
.twice:	add.b	d0,d0
	scs	d2
	lsl.w	#2,d1
	and.w	#3,d2
	or.w	d2,d1
	dbra	d6,.twice
	move.w	d1,(a0)
	move.w	d1,42(a0)
	lea	84(a0),a0
	dbra	d7,.glyph
.x:	rts

; Puts it on the screen, eight dots at a time, each at its own height. (With
; two empty lines at both ends, which rub out where it was.)
Wave:	lea	Strip,a0
	move.l	Picture,a1
	lea	Sine,a2
	move.w	Time,d6
	mulu	#3,d6
	moveq	#39,d7
.column: and.w	#255,d6
	move.w	d6,d0
	add.w	d0,d0
	move.w	(a2,d0.w),d0
	muls	#24*4,d0
	swap	d0
	add.w	#120,d0
	mulu	#160,d0
	lea	(a1,d0.l),a3
	moveq	#0,d1
	move.b	d1,(a3)
	move.b	d1,160(a3)
line	set	320
from	set	0
	rept	16
	move.b	from(a0),line(a3)
line	set	line+160
from	set	from+42
	endr
	move.b	d1,line(a3)
	move.b	d1,line+160(a3)
	addq.l	#1,a0
	addq.l	#1,a1			; the word's other half, or the next one
	btst	#0,d7
	bne	.half
	addq.l	#6,a1
.half:	addq.w	#4,d6
	dbra	d7,.column
	rts

; Three voices: a bass, the chord a note at a time, and the melody. The bass
; lends its voice to the drums.
Tune:	lea	Volumes,a2
	lea	Falls,a3
	moveq	#8,d0
.fade:	move.w	(a2),d1			; they die away
	sub.w	(a3)+,d1
	bpl	.loud
	moveq	#0,d1
.loud:	move.w	d1,(a2)+
	lsr.w	#4,d1
	bsr	Psg
	addq.w	#1,d0
	cmp.w	#11,d0
	bne	.fade
	moveq	#7,d0			; the drum's only there for a moment
	move.w	#%11111000,d1
	tst.w	Drum
	beq	.off
	subq.w	#1,Drum
	move.w	#%11110000,d1
.off:	bsr	Psg
	subq.w	#1,Beat
	bpl	.done
	move.w	#6,Beat
	move.w	Step,d6
	addq.w	#1,Step
	and.w	#127,d6
	move.w	d6,d4
	lsr.w	#4,d4
	and.w	#3,d4
	lea	Roots,a0
	moveq	#0,d5
	move.b	(a0,d4.w),d5
	move.w	d6,d0
	and.w	#7,d0
	lea	BassLine,a0
	move.b	(a0,d0.w),d0
	bmi	.nobass
	ext.w	d0
	add.w	d5,d0
	add.w	#36,d0
	moveq	#0,d2
	bsr	Pitch
	move.w	#13*16,Volumes
.nobass: move.w	d6,d0
	and.w	#3,d0
	lsl.w	#2,d4
	add.w	d4,d0
	lea	Chord,a0
	move.b	(a0,d0.w),d0
	ext.w	d0
	add.w	d5,d0
	add.w	#48,d0
	moveq	#1,d2
	bsr	Pitch
	move.w	#10*16,Volumes+2
	lea	Melody,a0
	move.b	(a0,d6.w),d0
	bmi	.notune
	ext.w	d0
	add.w	#48,d0
	moveq	#2,d2
	bsr	Pitch
	move.w	#14*16,Volumes+4
.notune: move.w	d6,d0
	and.w	#3,d0
	bne	.done
	moveq	#6,d0
	moveq	#30,d1			; low, and then high
	btst	#2,d6
	beq	.drum
	moveq	#8,d1
.drum:	bsr	Psg
	move.w	#3,Drum
	move.w	#15*16,Volumes
.done:	rts

	section	tables,data
Falls:	dc.w	10,6,3			; how fast each voice dies away
Roots:	dc.b	9,5,0,7			; A minor, F, C and G
BassLine: dc.b	0,-1,0,12,-1,0,12,-1
Chord:	dc.b	0,3,7,12, 0,4,7,12, 12,16,19,24, 0,4,7,12
Melody:	dc.b	28,-1,-1,26,-1,-1,24,-1,21,-1,-1,-1,24,-1,26,-1
	dc.b	24,-1,-1,21,-1,-1,17,-1,21,-1,-1,-1,-1,-1,-1,-1
	dc.b	19,-1,-1,24,-1,-1,28,-1,26,-1,24,-1,28,-1,-1,-1
	dc.b	26,-1,-1,23,-1,-1,19,-1,26,-1,-1,-1,-1,-1,28,29
	dc.b	28,-1,-1,26,-1,-1,28,-1,33,-1,-1,-1,28,-1,26,-1
	dc.b	24,-1,-1,29,-1,-1,28,-1,24,-1,-1,-1,21,-1,-1,-1
	dc.b	31,-1,-1,28,-1,-1,24,-1,28,-1,26,-1,24,-1,-1,-1
	dc.b	23,-1,-1,26,-1,-1,31,-1,26,-1,-1,-1,23,-1,19,-1
Title:	dc.b	"R A S T E R S",0
Message: dc.b	"   HELLO FROM MACST!   "
	dc.b	"THIS IS 68000 CODE, RUNNING ON THE BARE MACHINE: TIMER B COUNTS THE LINES, THE PROCESSOR PAINTS THE BARS AND BENDS THESE WORDS, AND THE YAMAHA PLAYS THE TUNE.   "
	dc.b	"OPEN RASTERS.S IN THE DEBUGGER TO STOP IT, STEP THROUGH IT, AND SEND IT BACKWARDS...   "
	dc.b	"PRESS ESC TO GO BACK TO THE SYSTEM.      ",0
	even
Next:	dc.l	Message
Shades:	dc.w	$100,$200,$300,$400,$500,$611,$722,$744,$722,$611,$500,$400,$300,$200,$100,$000
	dc.w	$010,$020,$030,$040,$150,$161,$272,$474,$272,$161,$150,$040,$030,$020,$010,$000
	dc.w	$001,$002,$003,$014,$025,$136,$247,$467,$247,$136,$025,$014,$003,$002,$001,$000
Fire:	dc.w	$777,$776,$775,$774,$773,$772,$771,$770,$760,$750,$740,$730,$720,$710
	include	"sine.i"

	section	state,bss
Picture: ds.l	1
Where:	ds.l	1
OldLine: ds.l	1
Time:	ds.w	1
Wait:	ds.w	1
Beat:	ds.w	1
Step:	ds.w	1
Drum:	ds.w	1
Volumes: ds.w	3
Bars1:	ds.l	201+16
Strip:	ds.w	21*16+2
Screen:	ds.b	32000+256

	include	"system.i"
	end
