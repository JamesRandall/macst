; Bounce: a ball, turning and bouncing, as a rival machine's did to show
; itself off to the world in 1984. (It wasn't the only one that could.)
;
; The ball's worked out dot by dot at the start: each belongs to one of 56
; slices round it, in one of eight bands, and gets one of fourteen colours.
; Nothing's drawn again to turn it: only the colours go round.
;
; The ST has nothing to move a picture sideways a dot at a time, so there are
; sixteen of the ball, each a dot further along than the last. Whichever suits
; is copied to the screen, margins and all, which rubs out where it was.
;
; Press Esc to stop.

BOXW	equ	8			; the ball and its margins: eight words of 16 dots…
BOXH	equ	114			; …by 114 lines
ROW	equ	BOXW*10			; a word of mask and four of picture, for each
WIDE	equ	40			; bytes across the wall

	include	"hardware.i"

	section	main,code
Start:	bsr	Take
	move.w	#$555,PALETTE.w
	bsr	Grid
	bsr	Ball
	bsr	Shift
	move.l	#Screen+255,d0
	clr.b	d0
	move.l	d0,Picture
	bsr	Show
	bsr	Wall
	bsr	Frame
	move.w	#$505,PALETTE+2.w

; (It's all drawn before the picture gets there, so one screen's enough.)
Loop:	bsr	Frame
	bsr	Turn
	bsr	Draw
	bsr	Move
	bsr	Fade
	bsr	Escape
	tst.w	d0
	beq	Loop
	bra	Give

; Its colours go round: seven red, seven white.
Turn:	move.w	Angle,d0
	tst.w	SpeedX
	bmi	.left
	addq.w	#1,d0
	cmp.w	#14,d0
	bcs	.ok
	moveq	#0,d0
	bra	.ok
.left:	subq.w	#1,d0
	bpl	.ok
	moveq	#13,d0
.ok:	move.w	d0,Angle
	lea	PALETTE+4.w,a0
	moveq	#13,d7
.c:	move.w	#$700,d1
	cmp.w	#7,d0
	bcs	.red
	move.w	#WHITE,d1
.red:	move.w	d1,(a0)+
	addq.w	#1,d0
	cmp.w	#14,d0
	bne	.n
	moveq	#0,d0
.n:	dbra	d7,.c
	rts

; It falls, and bounces off the floor and the walls.
Move:	move.w	PlaceX,d0
	add.w	SpeedX,d0
	bpl	.a
	moveq	#0,d0
	neg.w	SpeedX
	bsr	Hit
.a:	cmp.w	#207,d0
	bls	.b
	move.w	#207,d0
	neg.w	SpeedX
	bsr	Hit
.b:	move.w	d0,PlaceX
	move.w	SpeedY,d0
	addq.w	#3,d0
	move.w	d0,SpeedY
	add.w	PlaceY,d0
	cmp.w	#(200-BOXH)*16,d0
	bcs	.c
	move.w	#(200-BOXH)*16,d0
	move.w	#-90,SpeedY
	bsr	Hit
.c:	move.w	d0,PlaceY
	rts

; A thud: a low note, falling, with a bit of noise at the front.
Hit:	move.w	#15*16,Volume
	move.w	#900,Period
	rts
Fade:	moveq	#7,d0
	move.w	#%11111110,d1
	cmp.w	#13*16,Volume
	bcs	.note
	move.w	#%11110110,d1
.note:	bsr	Psg
	moveq	#6,d0
	moveq	#31,d1
	bsr	Psg
	add.w	#40,Period
	moveq	#0,d0
	move.w	Period,d1
	bsr	Psg
	moveq	#1,d0
	lsr.w	#8,d1
	bsr	Psg
	move.w	Volume,d1
	subq.w	#7,d1
	bpl	.on
	moveq	#0,d1
.on:	move.w	d1,Volume
	lsr.w	#4,d1
	moveq	#8,d0
	bra	Psg

; Copies the ball to where it is. The wall's only in the first plane, so it's
; let through the mask there, and there's nothing behind the other three.
Draw:	move.w	PlaceY,d0
	lsr.w	#4,d0
	move.w	d0,d1
	mulu	#160,d0
	mulu	#WIDE,d1
	move.l	Picture,a1
	add.l	d0,a1
	lea	Back,a2
	add.l	d1,a2
	move.w	PlaceX,d0
	move.w	d0,d1
	lsr.w	#4,d1
	add.w	d1,d1
	add.w	d1,a2
	lsl.w	#2,d1
	add.w	d1,a1
	and.w	#15,d0
	mulu	#ROW*BOXH,d0
	lea	BallPic,a0
	add.l	d0,a0
	moveq	#BOXH-1,d7
.row:
	rept	BOXW
	move.w	(a2)+,d0
	and.w	(a0)+,d0
	or.w	(a0)+,d0
	move.w	d0,(a1)+
	move.w	(a0)+,(a1)+
	move.l	(a0)+,(a1)+
	endr
	lea	WIDE-BOXW*2(a2),a2
	lea	160-BOXW*8(a1),a1
	dbra	d7,.row
	rts

; Makes the other fifteen, each from the one before.
Shift:	lea	BallPic,a0
	lea	ROW*BOXH(a0),a1
	move.w	#15*BOXH-1,d7
.row:	moveq	#4,d6			; the mask, and four planes
.plane:	moveq	#0,d0
	cmp.w	#4,d6
	bne	.in
	moveq	#1,d0			; (more wall comes in at the edge)
.in:	lsr.w	#1,d0			; what's shifted in is in X
word	set	0
	rept	BOXW
	move.w	word(a0),d1
	roxr.w	#1,d1
	move.w	d1,word(a1)
word	set	word+10
	endr
	addq.l	#2,a0
	addq.l	#2,a1
	dbra	d6,.plane
	lea	ROW-10(a0),a0
	lea	ROW-10(a1),a1
	dbra	d7,.row
	rts

; The wall, on the screen.
Wall:	lea	Back,a0
	move.l	Picture,a1
	move.w	#200*20-1,d7
.w:	move.w	(a0)+,(a1)
	addq.l	#8,a1
	dbra	d7,.w
	rts

; Works out the ball: 48 dots from its middle to its edge.
Ball:	lea	BallPic,a0
	move.w	#BOXH*BOXW-1,d7
.clear:	move.w	#$ffff,(a0)+
	clr.l	(a0)+
	clr.l	(a0)+
	dbra	d7,.clear
	moveq	#-48,d7			; down
.row:	moveq	#-48,d6			; across
.dot:	move.w	d6,d0
	muls	d0,d0
	move.w	d7,d1
	muls	d1,d1
	add.w	d1,d0
	cmp.w	#48*48,d0
	bhi	.next			; outside it
	move.w	d6,d0			; lean it over by 15 degrees
	muls	#247,d0
	move.w	d7,d1
	muls	#66,d1
	add.l	d1,d0
	asr.l	#8,d0			; d0: across it, as it leans
	move.w	d7,d1
	muls	#247,d1
	move.w	d6,d2
	muls	#66,d2
	sub.l	d2,d1
	asr.l	#8,d1			; d1: down it
	move.w	d1,d2
	bpl	.south
	neg.w	d2
.south:	lea	HalfWidth(pc),a0
	moveq	#0,d3
	move.b	(a0,d2.w),d3		; how wide it is there
	move.w	d0,d4
	bpl	.east
	neg.w	d4
.east:	lsl.w	#6,d4
	ext.l	d4
	divu	d3,d4
	cmp.w	#64,d4
	bls	.in
	moveq	#64,d4
.in:	lea	Slice(pc),a0
	moveq	#0,d5
	move.b	(a0,d4.w),d5		; how far round, 0 to 28
	tst.w	d0
	bpl	.r
	neg.w	d5
.r:	add.w	#28,d5
	lea	Band(pc),a0
	btst	#0,48(a0,d1.w)		; the bands take turns
	beq	.even
	addq.w	#7,d5
.even:	ext.l	d5
	divu	#14,d5
	swap	d5
	addq.w	#2,d5			; its colour, 2 to 15
	move.w	d7,d0
	add.w	#57,d0
	mulu	#ROW,d0
	move.w	d6,d1
	add.w	#51,d1			; (three dots in from the left)
	move.w	d1,d2
	lsr.w	#4,d2
	mulu	#10,d2
	add.l	d2,d0
	not.w	d1
	and.w	#15,d1
	moveq	#0,d2
	bset	d1,d2
	lea	BallPic,a0
	add.l	d0,a0
	not.w	d2			; what's behind doesn't show here
	and.w	d2,(a0)+
	not.w	d2
	moveq	#3,d3
.bit:	lsr.w	#1,d5
	bcc	.no
	or.w	d2,(a0)
.no:	addq.l	#2,a0
	dbra	d3,.bit
.next:	addq.w	#1,d6
	cmp.w	#48,d6
	ble	.dot
	addq.w	#1,d7
	cmp.w	#48,d7
	ble	.row
	rts

; Half its width, so far from its middle.
HalfWidth:	dc.b	48,48,48,48,48,48,48,47,47,47,47,47,46,46,46,46,45,45,44,44,44,43,43,42
	dc.b	42,41,40,40,39,38,37,37,36,35,34,33,32,31,29,28,27,25,23,21,19,17,14,10
	dc.b	1,1
; How far round is so far across, in 64ths.
Slice:	dc.b	0,0,1,1,1,1,2,2,2,3,3,3,3,4,4,4,5,5,5,5,6,6,6,7
	dc.b	7,7,7,8,8,8,9,9,9,10,10,10,11,11,11,12,12,12,13,13,14,14,14,15
	dc.b	15,16,16,16,17,17,18,18,19,20,20,21,22,23,24,25,28
; Which band of eight each line down it is in.
Band:	dc.b	0,0,0,0,1,1,1,1,1,1,1,1,1,1,1,2,2,2,2,2,2,2,2,2
	dc.b	2,2,2,2,2,2,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3,3
	dc.b	4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,5,5,5,5,5
	dc.b	5,5,5,5,5,5,5,5,5,5,6,6,6,6,6,6,6,6,6,6,6,7,7,7
	dc.b	7,7
	even

; The wall behind, and the floor.
Grid:	lea	Back,a0
	moveq	#10,d7			; lines across, sixteen apart
.across: lea	4(a0),a1
	moveq	#31,d6
.dash:	move.b	#$ff,(a1)+
	dbra	d6,.dash
	move.b	#$80,(a1)
	lea	WIDE*16(a0),a0
	dbra	d7,.across
	lea	Back+4,a0		; and down
	move.w	#160,d7
.down:	moveq	#15,d6
	move.l	a0,a1
.post:	or.b	#$80,(a1)
	addq.l	#2,a1
	dbra	d6,.post
	or.b	#$80,(a1)
	lea	WIDE(a0),a0
	dbra	d7,.down
	lea	Back+WIDE*160,a0		; the floor spreads out towards us
	moveq	#0,d7
.floor:	moveq	#-8,d6
.spoke:	move.w	d6,d0
	move.w	d7,d1
	add.w	#128,d1
	muls	d1,d0
	asr.w	#3,d0
	add.w	#160,d0
	cmp.w	#319,d0
	bhi	.off
	move.w	d0,d1
	lsr.w	#3,d1
	not.w	d0
	bset	d0,(a0,d1.w)
.off:	addq.w	#1,d6
	cmp.w	#8,d6
	ble	.spoke
	cmp.w	#8,d7
	beq	.line
	cmp.w	#20,d7
	beq	.line
	cmp.w	#39,d7
	bne	.no
.line:	move.w	d7,d0			; from the first spoke to the last
	add.w	#128,d0
	move.w	d0,d2
	neg.w	d0
	add.w	#160,d0
	add.w	#160,d2
.along:	move.w	d0,d1
	lsr.w	#3,d1
	move.w	d0,d3
	not.w	d3
	bset	d3,(a0,d1.w)
	addq.w	#1,d0
	cmp.w	d2,d0
	bne	.along
.no:	lea	WIDE(a0),a0
	addq.w	#1,d7
	cmp.w	#40,d7
	bne	.floor
	rts

	section	places,data
PlaceX:	dc.w	10
PlaceY:	dc.w	2*16
SpeedX:	dc.w	2
SpeedY:	dc.w	0
Angle:	dc.w	0

	section	pictures,bss
Picture: ds.l	1
Volume:	ds.w	1
Period:	ds.w	1
Back:	ds.b	WIDE*202
BallPic: ds.b	ROW*BOXH*16
Screen:	ds.b	32000+256

	include	"system.i"
	end
