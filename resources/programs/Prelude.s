; Prelude: the first of Bach's Well-Tempered Clavier, in C, on the sound
; chip's three voices.
;
; Each bar's five notes, and all of them are played twice in the same order:
; the first two are held, and the other three go round over them. So the held
; ones have a voice each, and the rest share the last. Every note's drawn as
; it's played, low at the bottom, coloured by which it was.
;
; Press Esc to stop.

SPEED	equ	11			; frames to a semiquaver

	include	"hardware.i"

	section	main,code
Start:	bsr	Take
	move.l	#Screen+255,d0
	clr.b	d0
	move.l	d0,Picture
	bsr	Show
	bsr	Wipe
	move.l	Picture,a4
	lea	160*184+4(a4),a4
	lea	Title,a3
	moveq	#3,d5
	bsr	Print
	bsr	Frame
	lea	Colours,a0
	lea	PALETTE.w,a1
	moveq	#7,d7
.c:	move.w	(a0)+,(a1)+
	dbra	d7,.c
	moveq	#7,d0			; three notes, and no noise
	move.w	#%11111000,d1
	bsr	Psg
	move.w	#25,Beat

Loop:	bsr	Frame
	bsr	Fade
	bsr	Play
	bsr	Escape
	tst.w	d0
	beq	Loop
	bra	Give

; What's sounding dies away, slower for the held notes. The chip's volumes
; are steps of a ratio, not of an amount: going down them evenly is what a
; string does.
Fade:	lea	Volumes,a0
	moveq	#8,d0
.v:	move.w	(a0),d1
	subq.w	#1,d1
	cmp.w	#10,d0
	bne	.held
	subq.w	#2,d1
.held:	tst.w	d1
	bpl	.ok
	moveq	#0,d1
.ok:	move.w	d1,(a0)+
	lsr.w	#4,d1
	bsr	Psg
	addq.w	#1,d0
	cmp.w	#11,d0
	bne	.v
	rts

Play:	subq.w	#1,Beat
	bpl	.x
	move.w	Slow,Beat
	move.w	Step,d6
	move.w	Bar,d5
	tst.w	d6
	bne	.same
	btst	#0,d5			; a clean page every other bar
	bne	.same
	bsr	Wipe
.same:	move.w	d5,d0
	lsl.w	#4,d0
	lea	Music,a0
	add.w	d0,a0
	moveq	#0,d4
	move.b	(a0,d6.w),d4		; the note
	addq.w	#1,Step
	cmp.w	#16,Step
	bne	.go
	clr.w	Step
	addq.w	#1,Bar
	cmp.w	#BARS,Bar
	bne	.late
	clr.w	Bar
	move.w	#SPEED,Slow
	bra	.go
.late:	cmp.w	#BARS-3,Bar		; it slows down to the end
	bcs	.go
	addq.w	#3,Slow
.go:	tst.b	d4
	beq	.x
	bsr	Note
	bra	Mark
.x:	rts

; Plays note d4 (60 is middle C), which is number d6 in bar d5: the first two
; of the half bar on voices 0 and 1, the others on 2.
Note:	move.w	d6,d2
	and.w	#7,d2
	cmp.w	#2,d2
	bcs	.held
	moveq	#2,d2
.held:	move.w	d4,d0
	bsr	Pitch
	lea	Volumes,a0
	move.w	d2,d0
	add.w	d0,d0
	move.w	#14*16+15,(a0,d0.w)
	rts

; Draws it, in colour d2+1: ten dots for each, two bars across, and three
; lines for each semitone.
Mark:	move.w	d5,d0
	and.w	#1,d0
	lsl.w	#4,d0
	add.w	d6,d0
	mulu	#10,d0
	move.w	#84,d1
	sub.w	d4,d1
	mulu	#3*160,d1
	move.l	Picture,a0
	add.l	d1,a0
	lea	160*20(a0),a0
	move.w	d0,d1
	lsr.w	#4,d1
	lsl.w	#3,d1
	add.w	d1,a0
	and.w	#15,d0
	move.l	#$ff800000,d1		; nine of them
	lsr.l	d0,d1
	addq.w	#1,d2
	moveq	#2,d7
.line:	btst	#0,d2
	beq	.two
	or.w	d1,8(a0)
	swap	d1
	or.w	d1,(a0)
	swap	d1
.two:	btst	#1,d2
	beq	.on
	or.w	d1,10(a0)
	swap	d1
	or.w	d1,2(a0)
	swap	d1
.on:	lea	160(a0),a0
	dbra	d7,.line
	rts

; A clean page, with a line for each C.
Wipe:	move.l	Picture,a0
	move.w	#180*20-1,d0
.w:	clr.l	(a0)+
	clr.l	(a0)+
	dbra	d0,.w
	move.l	Picture,a0
	lea	160*(20+1)+4(a0),a0
	moveq	#4,d1
.c:	moveq	#19,d0
.l:	move.w	#$8888,(a0)
	addq.l	#8,a0
	dbra	d0,.l
	lea	160*35(a0),a0
	dbra	d1,.c
	rts

	section	tables,data
Title:	dc.b	"J. S. BACH: PRELUDE IN C, BWV 846",0
	even
Colours: dc.w	$001,$762,$257,$734,$446,$762,$257,$734
Slow:	dc.w	SPEED
Music:
	dc.b	60,64,67,72,76,67,72,76,60,64,67,72,76,67,72,76
	dc.b	60,62,69,74,77,69,74,77,60,62,69,74,77,69,74,77
	dc.b	59,62,67,74,77,67,74,77,59,62,67,74,77,67,74,77
	dc.b	60,64,67,72,76,67,72,76,60,64,67,72,76,67,72,76
	dc.b	60,64,69,76,81,69,76,81,60,64,69,76,81,69,76,81
	dc.b	60,62,66,69,74,66,69,74,60,62,66,69,74,66,69,74
	dc.b	59,62,67,74,79,67,74,79,59,62,67,74,79,67,74,79
	dc.b	59,60,64,67,72,64,67,72,59,60,64,67,72,64,67,72
	dc.b	57,60,64,67,72,64,67,72,57,60,64,67,72,64,67,72
	dc.b	50,57,62,66,72,62,66,72,50,57,62,66,72,62,66,72
	dc.b	55,59,62,67,71,62,67,71,55,59,62,67,71,62,67,71
	dc.b	55,58,64,67,73,64,67,73,55,58,64,67,73,64,67,73
	dc.b	53,57,62,69,74,62,69,74,53,57,62,69,74,62,69,74
	dc.b	53,56,62,65,71,62,65,71,53,56,62,65,71,62,65,71
	dc.b	52,55,60,67,72,60,67,72,52,55,60,67,72,60,67,72
	dc.b	52,53,57,60,65,57,60,65,52,53,57,60,65,57,60,65
	dc.b	50,53,57,60,65,57,60,65,50,53,57,60,65,57,60,65
	dc.b	43,50,55,59,65,55,59,65,43,50,55,59,65,55,59,65
	dc.b	48,52,55,60,64,55,60,64,48,52,55,60,64,55,60,64
	dc.b	48,55,58,60,64,58,60,64,48,55,58,60,64,58,60,64
	dc.b	41,53,57,60,64,57,60,64,41,53,57,60,64,57,60,64
	dc.b	42,48,57,60,63,57,60,63,42,48,57,60,63,57,60,63
	dc.b	44,53,59,60,62,59,60,62,44,53,59,60,62,59,60,62
	dc.b	43,53,55,59,62,55,59,62,43,53,55,59,62,55,59,62
	dc.b	43,52,55,60,64,55,60,64,43,52,55,60,64,55,60,64
	dc.b	43,50,55,60,65,55,60,65,43,50,55,60,65,55,60,65
	dc.b	43,50,55,59,65,55,59,65,43,50,55,59,65,55,59,65
	dc.b	43,51,57,60,66,57,60,66,43,51,57,60,66,57,60,66
	dc.b	43,52,55,60,67,55,60,67,43,52,55,60,67,55,60,67
	dc.b	43,50,55,60,65,55,60,65,43,50,55,60,65,55,60,65
	dc.b	43,50,55,59,65,55,59,65,43,50,55,59,65,55,59,65
	dc.b	36,48,55,58,64,55,58,64,36,48,55,58,64,55,58,64
	dc.b	36,48,53,57,60,65,60,57,60,57,53,57,53,50,53,50
	dc.b	36,47,67,71,74,77,74,71,74,71,67,71,62,65,64,62
	dc.b	36,48,64,67,72,0,0,0,0,0,0,0,0,0,0,0
BARS	equ	35
	even


	section	state,bss
Picture: ds.l	1
Beat:	ds.w	1
Step:	ds.w	1
Bar:	ds.w	1
Volumes: ds.w	3
Screen:	ds.b	32000+256

	include	"system.i"
	end
