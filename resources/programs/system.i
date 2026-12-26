; What the programs here share: borrowing the machine from the system and
; giving it back, writing in the system's font, the sound chip, and chance.

	section	main,code

; Takes the machine over: supervisor mode, low resolution, no pointer, and
; the joystick reporting to Stick. Doesn't come back if the monitor's mono.
Take:	move.l	(sp)+,a6		; (the stack's about to be another one)
	clr.l	-(sp)
	move.w	#32,-(sp)		; Super
	trap	#1
	addq.l	#6,sp
	lea	Saved,a4
	move.l	d0,(a4)+
	move.w	#4,-(sp)		; Getrez
	trap	#14
	addq.l	#2,sp
	cmp.w	#2,d0
	beq	Mono
	move.w	d0,(a4)+
	move.w	#3,-(sp)		; Logbase
	trap	#14
	addq.l	#2,sp
	move.l	d0,(a4)+
	move.w	#2,-(sp)		; Physbase
	trap	#14
	addq.l	#2,sp
	move.l	d0,(a4)+
	movem.l	PALETTE.w,d0-d7
	movem.l	d0-d7,(a4)
	lea	32(a4),a4
	move.b	$484.w,(a4)+		; the keys' click
	bclr	#0,$484.w
	move.b	IMRB.w,(a4)+
	pea	Quiet
	move.w	#1,-(sp)		; two bytes to the keyboard: Ikbdws
	move.w	#25,-(sp)
	trap	#14
	addq.l	#8,sp
	move.w	#34,-(sp)		; Kbdvbase
	trap	#14
	addq.l	#2,sp
	move.l	d0,a0
	move.l	24(a0),(a4)+
	move.l	#Moved,24(a0)
	dc.w	$a000			; line A, for the system's fonts
	move.l	4(a1),a1		; (the one that's 8 by 8)
	move.l	76(a1),FontPtr
	clr.w	-(sp)			; low resolution, please: Setscreen
	pea	-1.w
	pea	-1.w
	move.w	#5,-(sp)
	trap	#14
	lea	12(sp),sp
	move.l	VBLVEC.w,OldVbl
	move.l	#Vbl,VBLVEC.w
	jmp	(a6)

Mono:	pea	Sorry
	move.w	#9,-(sp)		; Cconws
	trap	#1
	addq.l	#6,sp
	move.w	#7,-(sp)		; Crawcin
	trap	#1
	addq.l	#2,sp
	bra	Leave

; Gives it back as it was, and stops.
Give:	bsr	Hush
	bsr	Frame
	move.l	OldVbl,VBLVEC.w
	lea	Saved+4,a4
	move.w	(a4)+,-(sp)
	move.l	4(a4),-(sp)
	move.l	(a4),-(sp)
	addq.l	#8,a4
	move.w	#5,-(sp)
	trap	#14
	lea	12(sp),sp
	movem.l	(a4)+,d0-d7
	movem.l	d0-d7,PALETTE.w
	move.b	(a4)+,$484.w
	move.b	(a4)+,IMRB.w
	move.w	#34,-(sp)
	trap	#14
	addq.l	#2,sp
	move.l	d0,a0
	move.l	(a4)+,24(a0)
	pea	Loud
	move.w	#1,-(sp)
	move.w	#25,-(sp)
	trap	#14
	addq.l	#8,sp
Leave:	move.l	Saved,-(sp)
	move.w	#32,-(sp)
	trap	#1
	addq.l	#6,sp
	clr.w	-(sp)			; Pterm0
	trap	#1

; What the keyboard says of the joystick: up, down, left, right and fire in
; bits 0 to 3, and 7.
Moved:	move.b	2(a0),Stick
	rts

; Fifty times a second. The system's own goes on after it.
Vbl:	addq.w	#1,Ticks
	move.l	OldVbl,-(sp)
	rts

; Waits for the next picture.
Frame:	move.w	Ticks,d0
.w:	cmp.w	Ticks,d0
	beq	.w
	rts

; Sets d0 to 0 unless Esc's been pressed.
Escape:	move.w	#2,-(sp)		; Bconstat
	move.w	#1,-(sp)
	trap	#13
	addq.l	#4,sp
	tst.w	d0
	beq	.no
	move.w	#2,-(sp)		; Bconin
	move.w	#2,-(sp)
	trap	#13
	addq.l	#4,sp
	cmp.b	#27,d0
	beq	.yes
	moveq	#0,d0
.no:	rts
.yes:	moveq	#1,d0
	rts

; Shows the screen at d0, which has to be a multiple of 256, from the next
; picture on.
Show:	lsr.l	#8,d0
	move.b	d0,SHIFTMID.w
	lsr.w	#8,d0
	move.b	d0,SHIFTBASE+1.w
	rts

; Puts d1 in the sound chip's register d0.
Psg:	move.w	sr,-(sp)
	or.w	#$0700,sr		; (the system uses it too, for the drives)
	move.b	d0,PSGSEL.w
	move.b	d1,PSGDATA.w
	move.w	(sp)+,sr
	rts

; Voice d2 plays note d0, where 60 is middle C.
Pitch:	movem.l	d0-d3/a0,-(sp)
	sub.w	#24,d0
	add.w	d0,d0
	lea	Periods,a0
	move.w	(a0,d0.w),d3
	move.w	d2,d0
	add.w	d0,d0
	move.w	d3,d1
	bsr	Psg
	addq.w	#1,d0
	lsr.w	#8,d1
	bsr	Psg
	movem.l	(sp)+,d0-d3/a0
	rts

; Silence. (Its top two bits are which way its ports go, and stay on.)
Hush:	moveq	#7,d0
	move.w	#$ff,d1
	bsr	Psg
	moveq	#8,d0
	moveq	#0,d1
	bsr	Psg
	moveq	#9,d0
	bsr	Psg
	moveq	#10,d0
	bra	Psg

; Writes the text at a3 from column d5 on, in the plane of a screen whose
; word is at a4. Two columns are a word, and there's one from each of the four
; planes before the next two.
Print:	moveq	#0,d0
	move.b	(a3)+,d0
	beq	.done
	move.l	FontPtr,a0
	add.w	d0,a0
	move.w	d5,d0
	lsr.w	#1,d0
	lsl.w	#3,d0
	lea	(a4,d0.w),a1
	btst	#0,d5
	beq	.even
	addq.l	#1,a1
.even:	moveq	#7,d3
.row:	move.b	(a0),(a1)
	lea	256(a0),a0
	lea	160(a1),a1
	dbra	d3,.row
	addq.w	#1,d5
	bra	Print
.done:	rts

; A number to chance on, in d0.
Random:	move.l	Seed,d0
	move.l	d0,d1
	lsl.l	#7,d1
	eor.l	d1,d0
	move.l	d0,d1
	lsr.l	#8,d1
	lsr.l	#1,d1
	eor.l	d1,d0
	move.l	d0,d1
	lsl.l	#8,d1
	eor.l	d1,d0
	move.l	d0,Seed
	rts

	section	shared,data
Seed:	dc.l	$2f6e2b1
Quiet:	dc.b	$12,$14			; no mouse; say when the joystick moves
Loud:	dc.b	$14,$08			; the mouse again
Sorry:	dc.b	27,"E","This needs a colour monitor.",13,10,"Press a key.",13,10,0
	even
; From the C three below middle C, up.
Periods:
	dc.w	3827,3613,3410,3218,3038,2867,2706,2554,2411,2276,2148,2027
	dc.w	1914,1806,1705,1609,1519,1434,1353,1277,1206,1138,1074,1014
	dc.w	957,903,852,805,759,717,677,639,603,569,537,507
	dc.w	478,452,426,402,380,358,338,319,301,284,269,253
	dc.w	239,226,213,201,190,179,169,160,151,142,134,127
	dc.w	120,113,107,101,95,90,85,80,75,71,67,63
	dc.w	60,56,53,50,47,45,42,40,38,36,34,32

	section	sharedspace,bss
Saved:	ds.l	1			; the stack
	ds.w	1			; resolution
	ds.l	2			; the screens
	ds.l	8			; colours
	ds.b	2			; the click, and the MFP's mask
	ds.l	1			; who the joystick told
OldVbl:	ds.l	1
FontPtr: ds.l	1
Ticks:	ds.w	1
Stick:	ds.b	1
	even
