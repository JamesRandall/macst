; Meteors: a game for a joystick in the second port.
;
; The ST has no sprites, so the ship, its shot and the six meteors are put on
; the screen by hand, with a hole cut for each first. That's three of the four
; planes; the fourth's for the words, which nothing else then touches.
;
; There are two screens. One's shown while the other's drawn.
;
; Press Esc to stop.

; A meteor, and what's known about it.
		rsreset
mX		rs.w	1		; in sixteenths of a dot
mY		rs.w	1
mDX		rs.w	1
mDY		rs.w	1
mBang		rs.w	1		; frames of falling apart still to go
mSize		rs.b	0

STARS	equ	60

	include	"hardware.i"

	section	main,code
Start:	bsr	Take
	move.l	#Screens+255,d0
	clr.b	d0
	move.l	d0,Shown
	add.l	#$7e00,d0
	move.l	d0,Drawn
	bsr	Stars
	bsr	Shower
	bsr	Title
	bsr	Frame
	lea	Colours,a0
	lea	PALETTE.w,a1
	moveq	#15,d7
.c:	move.w	(a0)+,(a1)+
	dbra	d7,.c
	moveq	#7,d0			; one voice of note, and one of noise
	move.w	#%11101110,d1
	bsr	Psg
	moveq	#6,d0
	moveq	#24,d1
	bsr	Psg

Loop:	bsr	Swap
	bsr	Frame
	bsr	Fades
	bsr	Erase
	bsr	Fly
	tst.w	Playing
	beq	.waiting
	bsr	Fire
	bsr	Fall
	bra	.on
.waiting: bsr	Fall			; the meteors come anyway
	tst.b	Stick
	bpl	.on
	bsr	NewGame
.on:	bsr	Sky
	bsr	Place
	bsr	Escape
	tst.w	d0
	beq	Loop
	bra	Give

; Shows what's been drawn, and draws on the other.
Swap:	move.l	Drawn,d0
	move.l	Shown,Drawn
	move.l	d0,Shown
	lea	Old1,a0			; (and what's to be rubbed out there)
	move.l	(a0),d1
	move.l	4(a0),(a0)
	move.l	d1,4(a0)
	bra	Show

NewGame: move.w	#1,Playing
	move.w	#3,Lives
	clr.w	Score
	move.w	#152*16,ShipX
	move.w	#170,ShipY
	move.w	#100,Safe
	clr.w	ShotOn
	bsr	Shower
	bsr	Clear
	bra	Status

Shower:	lea	Rocks,a4
	moveq	#5,d7
.r:	bsr	Launch
	lea	mSize(a4),a4
	dbra	d7,.r
	rts

Title:	bsr	Clear
	lea	Hello,a3
	moveq	#80,d4
	moveq	#16,d5
	bsr	Write
	lea	Press,a3
	moveq	#104,d4
	moveq	#10,d5
	bra	Write

; The score, and the lives there are left.
Status:	lea	Digits,a3
	move.w	Score,d0
	moveq	#4,d6
.d:	ext.l	d0
	divu	#10,d0
	swap	d0
	add.b	#"0",d0
	move.b	d0,(a3,d6.w)
	swap	d0
	dbra	d6,.d
	moveq	#4,d4
	moveq	#1,d5
	bsr	Write
	lea	LifeText,a3
	move.w	Lives,d0
	add.b	#"0",d0
	move.b	d0,6(a3)
	moveq	#4,d4
	moveq	#32,d5
	bra	Write

Fly:	move.b	Stick,d2
	move.w	ShipX,d0
	btst	#2,d2
	beq	.r
	sub.w	#48,d0
	bpl	.r
	moveq	#0,d0
.r:	btst	#3,d2
	beq	.u
	add.w	#48,d0
	cmp.w	#304*16,d0
	bls	.u
	move.w	#304*16,d0
.u:	move.w	d0,ShipX
	move.w	ShipY,d0
	btst	#0,d2
	beq	.d
	subq.w	#2,d0
	cmp.w	#90,d0
	bcc	.d
	moveq	#90,d0
.d:	btst	#1,d2
	beq	.ok
	addq.w	#2,d0
	cmp.w	#184,d0
	bls	.ok
	move.w	#184,d0
.ok:	move.w	d0,ShipY
	tst.w	Safe
	beq	.x
	subq.w	#1,Safe
.x:	rts

; The shot: one at a time, but quick.
Fire:	tst.w	ShotOn
	beq	.ready
	sub.w	#11,ShotY
	bpl	.x
	clr.w	ShotOn
.x:	rts
.ready:	tst.b	Stick
	bpl	.x
	move.w	#1,ShotOn
	move.w	ShipX,d0
	lsr.w	#4,d0
	move.w	d0,ShotX
	move.w	ShipY,d0
	sub.w	#10,d0
	move.w	d0,ShotY
	move.w	#14*4,Volumes		; and its noise
	move.w	#80,Zap
	rts

; The meteors fall, and hit things.
Fall:	lea	Rocks,a4
	moveq	#5,d7
.rock:	tst.w	mBang(a4)
	beq	.whole
	subq.w	#1,mBang(a4)
	bne	.next
	bsr	Launch
	bra	.next
.whole:	move.w	mDX(a4),d0
	add.w	d0,mX(a4)
	cmp.w	#304*16,mX(a4)		; they bounce off the sides
	bls	.inside
	neg.w	mDX(a4)
	add.w	d0,d0
	sub.w	d0,mX(a4)
.inside:
	move.w	mDY(a4),d0
	add.w	d0,mY(a4)
	cmp.w	#200*16,mY(a4)
	blt	.here
	bsr	Launch
.here:	tst.w	Playing
	beq	.next
	move.w	mX(a4),d2
	asr.w	#4,d2
	move.w	mY(a4),d3
	asr.w	#4,d3
	tst.w	ShotOn
	beq	.missed
	move.w	ShotX,d0
	sub.w	d2,d0
	add.w	#10,d0
	cmp.w	#20,d0
	bhi	.missed
	move.w	ShotY,d0
	sub.w	d3,d0
	add.w	#12,d0
	cmp.w	#26,d0
	bhi	.missed
	clr.w	ShotOn
	add.w	#10,Score
	bsr	Bang
	bsr	Status
	bra	.next
.missed: tst.w	Safe
	bne	.next
	move.w	ShipX,d0
	lsr.w	#4,d0
	sub.w	d2,d0
	add.w	#11,d0
	cmp.w	#22,d0
	bhi	.next
	move.w	ShipY,d0
	sub.w	d3,d0
	add.w	#11,d0
	cmp.w	#22,d0
	bhi	.next
	bsr	Bang			; it's hit the ship
	move.w	#$721,Flash
	move.w	#120,Safe
	subq.w	#1,Lives
	bsr	Status
	tst.w	Lives
	bne	.next
	clr.w	Playing
	clr.w	ShotOn
	lea	Over,a3
	move.l	d7,-(sp)
	moveq	#80,d4
	moveq	#15,d5
	bsr	Write
	lea	Press,a3
	moveq	#104,d4
	moveq	#10,d5
	bsr	Write
	move.l	(sp)+,d7
	rts
.next:	lea	mSize(a4),a4
	dbra	d7,.rock
	rts

Bang:	move.w	#14,mBang(a4)
	move.w	#15*4,Volumes+2
	rts

; Starts a meteor (a4) at the top, somewhere. They speed up with the score.
Launch:	bsr	Random
	move.w	d0,d1
	and.w	#255,d1
	add.w	#24,d1
	lsl.w	#4,d1
	move.w	d1,mX(a4)
	swap	d0
	move.w	d0,d1
	and.w	#$3ff,d1
	add.w	#16*16,d1
	neg.w	d1
	move.w	d1,mY(a4)
	move.w	d0,d1
	lsr.w	#8,d1
	and.w	#15,d1
	subq.w	#8,d1
	move.w	d1,mDX(a4)
	lsr.w	#5,d0
	and.w	#15,d0
	add.w	#16,d0
	move.w	Score,d1
	lsr.w	#5,d1
	cmp.w	#40,d1
	bls	.s
	moveq	#40,d1
.s:	add.w	d1,d0
	move.w	d0,mDY(a4)
	clr.w	mBang(a4)
	rts

; Writes a3's text on both screens, at column d5 of line d4.
Write:	mulu	#160,d4
	move.l	a3,-(sp)
	move.w	d5,-(sp)
	move.l	Shown,a4
	lea	6(a4,d4.l),a4
	bsr	Print
	move.w	(sp)+,d5
	move.l	(sp)+,a3
	move.l	Drawn,a4
	lea	6(a4,d4.l),a4
	bra	Print

; The words are all there is on the fourth plane.
Clear:	move.l	Shown,a0
	move.l	Drawn,a1
	move.w	#200*20-1,d0
.c:	clr.w	6(a0)
	clr.w	6(a1)
	addq.l	#8,a0
	addq.l	#8,a1
	dbra	d0,.c
	rts

; The noises die away, and so does the flash.
Fades:	move.w	Flash,d0
	move.w	d0,PALETTE.w
	lsr.w	#1,d0
	and.w	#$333,d0
	move.w	d0,Flash
	move.w	Volumes,d1
	beq	.a
	subq.w	#3,d1
	bpl	.v
	moveq	#0,d1
.v:	move.w	d1,Volumes
.a:	lsr.w	#2,d1
	moveq	#8,d0
	bsr	Psg
	add.w	#14,Zap
	move.w	Zap,d1
	moveq	#0,d0
	bsr	Psg
	lsr.w	#8,d1
	moveq	#1,d0
	bsr	Psg
	move.w	Volumes+2,d1
	beq	.b
	subq.w	#1,d1
	move.w	d1,Volumes+2
.b:	lsr.w	#2,d1
	moveq	#9,d0
	bra	Psg

; Rubs out what was drawn on this screen last time: it's kept a list.
Erase:	move.l	Old1,a2
	moveq	#0,d0
	bra	.next
.box:	move.l	d1,a0
	moveq	#15,d7
.line:	move.l	d0,(a0)
	move.w	d0,4(a0)
	move.l	d0,8(a0)
	move.w	d0,12(a0)
	lea	160(a0),a0
	dbra	d7,.line
.next:	move.l	(a2)+,d1
	bne	.box
	move.l	Old1,a2
	lea	36(a2),a2
.dot:	move.l	(a2)+,d1		; and the stars
	beq	.done
	move.l	d1,a0
	move.l	d0,(a0)
	move.w	d0,4(a0)
	bra	.dot
.done:	rts

; The stars come down, the bright ones faster.
Stars:	lea	Star,a2
	moveq	#STARS-1,d7
.s:	bsr	Random
	moveq	#0,d1
	move.w	d0,d1
	divu	#200,d1
	swap	d1
	move.w	d1,(a2)+		; which line
	clr.w	d0
	swap	d0
	divu	#320,d0
	swap	d0
	move.w	d0,(a2)+		; and which dot
	dbra	d7,.s
	rts
Sky:	addq.w	#1,Turn
	lea	Star,a2
	move.l	Old1,a3
	lea	36(a3),a3		; (after eight boxes, and a 0)
	moveq	#STARS-1,d7
.s:	move.w	(a2)+,d0
	move.w	d7,d1
	and.w	#3,d1
	beq	.near
	btst	#0,Turn+1
	beq	.still
	addq.w	#1,d0
	bra	.still
.near:	addq.w	#1,d0
.still:	cmp.w	#200,d0
	bcs	.on
	moveq	#0,d0
.on:	move.w	d0,-2(a2)
	mulu	#160,d0
	move.l	Drawn,a0
	add.l	d0,a0
	move.w	(a2)+,d0
	move.w	d0,d2
	lsr.w	#4,d2
	lsl.w	#3,d2
	add.w	d2,a0
	not.w	d0
	and.w	#15,d0
	moveq	#0,d2
	bset	d0,d2
	move.l	a0,(a3)+
	tst.w	d1
	beq	.bright
	or.w	d2,4(a0)		; colour 4
	bra	.next
.bright: or.w	d2,(a0)			; colour 1
.next:	dbra	d7,.s
	clr.l	(a3)
	rts

; Draws the ship, its shot and the meteors where they've got to.
Place:	move.l	Old1,a3
	lea	Rocks,a4
	lea	RockPics,a5
	moveq	#5,d7
.rock:	move.l	a5,a0			; whole, or in bits
	tst.w	mBang(a4)
	beq	.whole
	lea	64(a0),a0
.whole:	move.w	mX(a4),d0
	asr.w	#4,d0
	move.w	mY(a4),d1
	asr.w	#4,d1
	moveq	#-1,d5			; in browns
	bsr	Sprite
	lea	128(a5),a5
	lea	mSize(a4),a4
	dbra	d7,.rock
	moveq	#0,d5
	tst.w	ShotOn
	beq	.shot
	lea	ShotPic,a0
	move.w	ShotX,d0
	move.w	ShotY,d1
	bsr	Sprite
.shot:	tst.w	Playing
	beq	.ship
	btst	#2,Safe+1		; it flickers while it can't be hurt
	bne	.ship
	lea	ShipPic,a0
	move.w	ShipX,d0
	lsr.w	#4,d0
	move.w	ShipY,d1
	bsr	Sprite
.ship:	clr.l	(a3)
	rts

; Draws the picture at a0 at dot d0 of line d1, in colours 5 to 7 if d5's all
; ones and 1 to 3 if it's 0. Notes where, at a3, for it to be rubbed out.
Sprite:	moveq	#15,d6
	cmp.w	#184,d1			; not what's past the bottom
	ble	.above
	move.w	#199,d6
	sub.w	d1,d6
	bmi	.none
.above:	tst.w	d1			; nor above the top
	bpl	.here
	add.w	d1,d6
	bmi	.none
	add.w	d1,d1
	add.w	d1,d1
	sub.w	d1,a0
	moveq	#0,d1
.here:	mulu	#160,d1
	move.l	Drawn,a1
	add.l	d1,a1
	move.w	d0,d1
	lsr.w	#4,d1
	lsl.w	#3,d1
	add.w	d1,a1
	move.l	a1,(a3)+
	and.w	#15,d0
	moveq	#16,d4
	sub.w	d0,d4			; how far up a long it goes
.line:	moveq	#0,d1
	moveq	#0,d2
	move.w	(a0)+,d1
	move.w	(a0)+,d2
	lsl.l	d4,d1
	lsl.l	d4,d2
	move.l	d1,d3
	or.l	d2,d3
	not.l	d3			; the hole
	and.w	d3,8(a1)		; the right half
	and.w	d3,10(a1)
	and.w	d3,12(a1)
	or.w	d1,8(a1)
	or.w	d2,10(a1)
	move.w	d3,d0
	not.w	d0
	and.w	d5,d0
	or.w	d0,12(a1)
	swap	d1
	swap	d2
	swap	d3
	and.w	d3,(a1)			; and the left
	and.w	d3,2(a1)
	and.w	d3,4(a1)
	or.w	d1,(a1)
	or.w	d2,2(a1)
	not.w	d3
	and.w	d5,d3
	or.w	d3,4(a1)
	lea	160(a1),a1
	dbra	d6,.line
.none:	rts

	section	words,data
Hello:	dc.b	"METEORS",0
Press:	dc.b	"PRESS FIRE TO START",0
Over:	dc.b	"GAME  OVER",0
Digits:	dc.b	"00000",0
LifeText: dc.b	"SHIPS 3",0
	even
Colours: dc.w	$000,$777,$257,$721,$335,$654,$432,$221
	dc.w	$762,$762,$762,$762,$762,$762,$762,$762
Old1:	dc.l	OldA,OldB
ShipPic:
	dc.w	%0000000110000000,%0000000000000000
	dc.w	%0000000110000000,%0000000000000000
	dc.w	%0000001001000000,%0000000110000000
	dc.w	%0000001001000000,%0000000110000000
	dc.w	%0000001001000000,%0000000110000000
	dc.w	%0000011001100000,%0000000110000000
	dc.w	%0000011001100000,%0000000110000000
	dc.w	%0000111001110000,%0000000110000000
	dc.w	%0000111111110000,%0000000000000000
	dc.w	%0001101111011000,%0000010000100000
	dc.w	%0011001111001100,%0000110000110000
	dc.w	%0110001111000110,%0001110000111000
	dc.w	%1100011111100011,%0011000000001100
	dc.w	%1100011001100011,%0000000000000000
	dc.w	%0000011001100000,%0000011001100000
	dc.w	%0000001001000000,%0000001001000000
ShotPic:
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000110000000,%0000000010000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
; Six meteors, each with itself in bits after it.
RockPics:
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001111000000,%0000000000000000
	dc.w	%0000011110110000,%0000000001001000
	dc.w	%0000111010000000,%0000000101111100
	dc.w	%0000101111000000,%0000010000111100
	dc.w	%0011111000000000,%0000000111111100
	dc.w	%0111100000000000,%0000011111111100
	dc.w	%1111110000101000,%0000001111111000
	dc.w	%1111110000011000,%0000001111111100
	dc.w	%1111000011011100,%0000111111111100
	dc.w	%0100000000111100,%0011111111111100
	dc.w	%0000000001111110,%0001111111111110
	dc.w	%0000001111111100,%0000111111111100
	dc.w	%0000001011111000,%0000011111111000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001000000000,%0000001000000000
	dc.w	%0000001010000000,%0000000010000000
	dc.w	%0000000000000000,%0000010000100000
	dc.w	%0000100000000000,%0000100000100000
	dc.w	%0000101000010000,%0000001000000000
	dc.w	%0000001001101000,%0000001010100000
	dc.w	%0010101000000110,%0000100001100100
	dc.w	%1000000000000000,%1010000000010000
	dc.w	%0011000000000010,%0000000000100000
	dc.w	%0010111000100001,%0010101000001011
	dc.w	%0010000000100000,%0001000000110000
	dc.w	%0110010000000000,%0010000000001000
	dc.w	%0000010000000000,%0000001000000000
	dc.w	%0011000000000000,%0011010010010000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001000000000,%0000001000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000111100000000,%0000000000000000
	dc.w	%0000111111000000,%0000000000000000
	dc.w	%0001111110000000,%0000000001111000
	dc.w	%0001101101100000,%0000010010011000
	dc.w	%0001100000000000,%0000011111111100
	dc.w	%0001110000000100,%0000001111111100
	dc.w	%0011000000000100,%0000111111111100
	dc.w	%0111100000010110,%0000011111111110
	dc.w	%0111000000101110,%0000111111111110
	dc.w	%0100000011111110,%0011111111111110
	dc.w	%0000000011011110,%0011111111111110
	dc.w	%0000001111111100,%0001111111111100
	dc.w	%0000001110000000,%0000111110000000
	dc.w	%0000010000000000,%0000011100000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000001000000000
	dc.w	%0000000100100000,%0000000001000000
	dc.w	%0000000000001000,%0010000000001000
	dc.w	%0000000000010000,%0000000000110000
	dc.w	%0100010010100000,%0100010000100000
	dc.w	%0000000000101010,%0000000000100000
	dc.w	%0000101001000011,%0000001000001001
	dc.w	%0100000000010010,%0100000000010100
	dc.w	%0001010000110001,%0000010000010001
	dc.w	%0100000001100000,%0001000001010000
	dc.w	%0001010000000100,%0000000010110000
	dc.w	%0001000000000010,%0000000000001010
	dc.w	%0000010000100000,%0000001001100000
	dc.w	%0010110000110000,%0000000000100000
	dc.w	%0000000100000000,%0000000110000000
	dc.w	%0000000000000000,%0000000001000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000011111000000,%0000000000100000
	dc.w	%0000111110110000,%0000000001000000
	dc.w	%0000111111010000,%0000000000101000
	dc.w	%0001111110100000,%0000000001011000
	dc.w	%0001110000001000,%0000001111111000
	dc.w	%0011101000000000,%0000010111111000
	dc.w	%0111001100000100,%0000110011111100
	dc.w	%0100000000101110,%0011111111111110
	dc.w	%1111000000111110,%0000111111111110
	dc.w	%0000000000111110,%0111111111111110
	dc.w	%0111000110111110,%0000111111111110
	dc.w	%0000000011111100,%0001111111111100
	dc.w	%0000001011100000,%0000011111100000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001000000000,%0000000000000000
	dc.w	%0000000000100000,%0000000000000000
	dc.w	%0000010000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000001000
	dc.w	%0000000000011010,%0000000000001000
	dc.w	%0000100000100010,%0001000000000000
	dc.w	%1000000000010000,%1000010000010000
	dc.w	%0001000000000000,%1000000000001010
	dc.w	%1110000000000000,%1000000000000001
	dc.w	%0110000000000010,%0100000000000000
	dc.w	%0010001000100000,%0010001000100000
	dc.w	%0000000000100000,%0100100000100000
	dc.w	%0000000000010000,%0010010000010000
	dc.w	%0000000001100000,%0000001001100000
	dc.w	%0000010111000000,%0000010110000000
	dc.w	%0000000010000000,%0000000010000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000011000000,%0000000000000000
	dc.w	%0000001110000000,%0000000001110000
	dc.w	%0011111011000000,%0000000100111000
	dc.w	%0111101110100100,%0000010001011100
	dc.w	%0111101010000100,%0000010101111110
	dc.w	%0111111000000000,%0000000111111110
	dc.w	%0111110000010110,%0000001111111110
	dc.w	%0011110000011000,%0000001111111100
	dc.w	%0011000000101000,%0000111111111000
	dc.w	%0000000000111000,%0001111111111000
	dc.w	%0000001000111000,%0001111111111000
	dc.w	%0000010011111000,%0001111111111000
	dc.w	%0000010111110000,%0000111111110000
	dc.w	%0000000111110000,%0000000111110000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000001000000,%0000001001000000
	dc.w	%0000010100000000,%0000010000000000
	dc.w	%0001001000000000,%0000000000000000
	dc.w	%0010010000010000,%0000010001010100
	dc.w	%0000100000000000,%0000101000010000
	dc.w	%0000000001000100,%0010110001000100
	dc.w	%1001001001100000,%0001001001000000
	dc.w	%1010000000000000,%1010100000000000
	dc.w	%0100010000010100,%0100010000000100
	dc.w	%1000000000000001,%1000000000000101
	dc.w	%0000000000000000,%0000100000000000
	dc.w	%0001000001000100,%0000000000100100
	dc.w	%0000010000001000,%0000010000001000
	dc.w	%0000000000001100,%0000100000100000
	dc.w	%0000100011000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000100000000,%0000000000000000
	dc.w	%0000011111000000,%0000000000000000
	dc.w	%0001111111100000,%0000000000011100
	dc.w	%0111111101100010,%0000000010011110
	dc.w	%0111110100001110,%0000001011111110
	dc.w	%0111110000000000,%0000001111111110
	dc.w	%0111011000001010,%0000100111111110
	dc.w	%0001100000010000,%0010011111111100
	dc.w	%0000000001001000,%0001111111111000
	dc.w	%0000100000110000,%0001011111111000
	dc.w	%0000001001111000,%0001111111111000
	dc.w	%0000001000111000,%0001111111111000
	dc.w	%0000011111110000,%0000111111110000
	dc.w	%0000001010000000,%0000111110000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000000001000000,%0000000001000000
	dc.w	%0000000100000000,%0000001100000000
	dc.w	%0000011010001000,%0000000000001000
	dc.w	%0000000010001000,%0000000001000100
	dc.w	%0101000000101100,%0011000000000100
	dc.w	%0100001100010000,%0110000000000000
	dc.w	%0100010000100100,%0110000000000000
	dc.w	%0000000000000000,%0010000000000000
	dc.w	%0100000000100011,%0110000000100010
	dc.w	%0000001000000000,%0001100000001000
	dc.w	%0000000000011000,%0000000000100000
	dc.w	%0000000000000000,%0001001000100000
	dc.w	%0000000000000000,%0000000010000100
	dc.w	%0000001010000000,%0000001010000000
	dc.w	%0000000100100000,%0000000100000000
	dc.w	%0000000011000000,%0000000010000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001000000000,%0000000000000000
	dc.w	%0000111110000000,%0000000000000000
	dc.w	%0001111011000000,%0000000100111100
	dc.w	%0011110010000010,%0000001101111110
	dc.w	%0111111100000100,%0000000011111110
	dc.w	%0111111100000010,%0000000011111110
	dc.w	%0110111000011010,%0001000111111110
	dc.w	%0110010000001100,%0001101111111100
	dc.w	%0011000000111100,%0000111111111100
	dc.w	%0001000000011000,%0000111111111000
	dc.w	%0000000010111000,%0000111111111000
	dc.w	%0000000001111000,%0000111111111000
	dc.w	%0000000101110000,%0000111111110000
	dc.w	%0000001110000000,%0000011110000000
	dc.w	%0000000000000000,%0000000000000000
	dc.w	%0000001000000000,%0000000000000000
	dc.w	%0000001000100000,%0000001100100000
	dc.w	%0010000000000000,%0010000000000000
	dc.w	%0000100000010000,%0000100000000000
	dc.w	%0000100000000000,%0101100100000000
	dc.w	%0001100010000000,%0000001010000000
	dc.w	%0010010000000110,%0001110000000100
	dc.w	%0001010000001000,%0011010000011010
	dc.w	%0000000000000000,%0001000000000000
	dc.w	%0010000001000000,%0000000000000010
	dc.w	%0000000001000010,%0000100011001000
	dc.w	%0011001010000000,%0000010000000000
	dc.w	%0010000010010000,%0000000000010000
	dc.w	%0000100000100000,%0000000000100000
	dc.w	%0000010000000000,%0000000000000000
	dc.w	%0000000000000000,%0000000000000000

	section	state,bss
Shown:	ds.l	1
Drawn:	ds.l	1
Playing: ds.w	1
Score:	ds.w	1
Lives:	ds.w	1
Safe:	ds.w	1
ShipX:	ds.w	1
ShipY:	ds.w	1
ShotOn:	ds.w	1
ShotX:	ds.w	1
ShotY:	ds.w	1
Volumes: ds.w	2
Zap:	ds.w	1
Flash:	ds.w	1
Turn:	ds.w	1
Rocks:	ds.b	mSize*6
Star:	ds.w	STARS*2
OldA:	ds.l	9+STARS+1
OldB:	ds.l	9+STARS+1
Screens: ds.b	$7e00*2+3000+256

	include	"system.i"
	end
