; Lines: a window on the desktop, with lines dancing in it.
;
; This one asks the system for everything: it can be dragged, sized and put
; behind others, and the rest carries on. Close it to stop.
;
; GEM has two halves, and one trap for both. The AES does windows and what
; happens to them; the VDI draws. Each takes its orders in arrays, and says
; what it thinks in others.

TRAIL	equ	24			; how many lines there are at once
PARTS	equ	%101111			; name, close, full, move, and size

; An AES call: which, and how many words and addresses go in and out.
aes	macro
	move.l	#(\1<<16)|\2,Control
	move.l	#(\3<<16)|\4,Control+4
	clr.w	Control+8
	bsr	Aes
	endm

; A VDI call: which, how many points, and how many words.
vdi	macro
	move.w	#\1,Contrl
	move.w	#\2,Contrl+2
	move.w	#\3,Contrl+6
	bsr	Vdi
	endm

	section	main,code
Start:	move.l	4(sp),a5		; gives back the memory it won't need
	move.l	12(a5),d0
	add.l	20(a5),d0
	add.l	28(a5),d0
	add.l	#$100,d0
	lea	Stack,sp
	move.l	d0,-(sp)
	move.l	a5,-(sp)
	clr.w	-(sp)
	move.w	#$4a,-(sp)		; Mshrink
	trap	#1
	lea	12(sp),sp

	aes	10,0,1,0		; appl_init
	aes	77,0,5,0		; graf_handle
	move.w	IntOut,Handle
	lea	IntIn,a0		; v_opnvwk
	moveq	#9,d0
.ones:	move.w	#1,(a0)+
	dbra	d0,.ones
	move.w	#2,(a0)
	vdi	100,0,11
	move.w	Contrl+12,Handle
	move.w	#3,IntIn		; what's drawn twice isn't there:
	vdi	32,0,1			; vswr_mode, exclusive or
	clr.w	IntIn			; a pointer that's an arrow
	aes	78,1,1,1		; graf_mouse

	clr.w	IntIn			; how big the desktop is
	move.w	#4,IntIn+2
	aes	104,2,5,0		; wind_get
	movem.w	IntOut+2,d0-d3
	movem.w	d0-d3,Desk
	move.w	#PARTS,IntIn
	movem.w	d0-d3,IntIn+2
	aes	100,5,1,0		; wind_create
	move.w	IntOut,Window
	bmi	None
	move.w	Window,IntIn
	move.w	#2,IntIn+2		; its name
	move.l	#Name,IntIn+4
	aes	105,6,1,0		; wind_set
	movem.w	Desk,d0-d3
	lsr.w	#3,d2			; three quarters of it, in the middle
	add.w	d2,d0
	mulu	#6,d2
	lsr.w	#3,d3
	add.w	d3,d1
	mulu	#6,d3
	move.w	Window,IntIn
	movem.w	d0-d3,IntIn+2
	aes	101,5,1,0		; wind_open
	bsr	Size

Loop:	move.w	#%110000,IntIn		; a message, or a moment
	move.w	#20,IntIn+28
	clr.w	IntIn+30
	move.l	#Message,AddrIn
	aes	25,16,7,1		; evnt_multi
	btst	#4,IntOut+1
	beq	Time
	bsr	Told
	tst.w	Stop
	bne	Close
Time:	btst	#5,IntOut+1
	beq	Loop
	bsr	Tick
	bra	Loop

Close:	move.w	Window,IntIn
	aes	102,1,1,0		; wind_close
	move.w	Window,IntIn
	aes	103,1,1,0		; wind_delete
None:	vdi	101,0,0			; v_clsvwk
	aes	19,0,1,0		; appl_exit
	clr.w	-(sp)
	trap	#1

; Something's happened to the window.
Told:	move.w	IntOut,-(sp)
	move.w	Message,d0
	cmp.w	#20,d0
	beq	.redraw
	cmp.w	#21,d0
	beq	.top
	cmp.w	#22,d0
	beq	.closed
	cmp.w	#23,d0
	beq	.full
	cmp.w	#27,d0			; sized, or moved
	beq	.place
	cmp.w	#28,d0
	bne	.done
.place:	movem.w	Message+8,d0-d3
	cmp.w	#120,d2
	bge	.wide
	move.w	#120,d2
.wide:	cmp.w	#60,d3
	bge	.set
	moveq	#60,d3
.set:	movem.w	d0-d3,IntIn+4
	move.w	Window,IntIn
	move.w	#5,IntIn+2
	aes	105,6,1,0
	bsr	Size
	bra	.done
.full:	movem.w	Desk,d0-d3
	bra	.set
.top:	move.w	Window,IntIn
	move.w	#10,IntIn+2
	aes	105,6,1,0
	bra	.done
.closed: move.w	#1,Stop
	bra	.done
.redraw: movem.w Message+8,d0-d3
	movem.w	d0-d3,Dirty
	move.w	#1,Whole
	bsr	Draw
.done:	move.w	(sp)+,IntOut
	rts

; Where the inside of it is, now.
Size:	move.w	Window,IntIn
	move.w	#4,IntIn+2
	aes	104,2,5,0
	movem.w	IntOut+2,d0-d3
	movem.w	d0-d3,Inside
	rts

; Moves the ends on, and draws the new line and the oldest: which rubs it out.
Tick:	lea	Ends,a0
	lea	Speeds,a1
	moveq	#3,d7
.e:	move.w	(a0),d0
	add.w	(a1),d0
	lea	Inside+4,a2		; as wide as it is, or as tall
	btst	#0,d7
	bne	.x
	addq.l	#2,a2
.x:	move.w	(a2),d1
	subq.w	#1,d1
	tst.w	d0
	bpl	.low
	moveq	#0,d0
	bra	.turn
.low:	cmp.w	d1,d0
	ble	.fine
	move.w	d1,d0
.turn:	neg.w	(a1)
.fine:	move.w	d0,(a0)+
	addq.l	#2,a1
	dbra	d7,.e
	movem.w	Desk,d0-d3
	movem.w	d0-d3,Dirty
	clr.w	Whole
	bsr	Draw
	move.w	Oldest,d0
	lsl.w	#3,d0
	lea	Trail,a0
	add.w	d0,a0
	move.l	Ends,(a0)+
	move.l	Ends+4,(a0)
	addq.w	#1,Oldest
	cmp.w	#TRAIL,Oldest
	bne	.done
	clr.w	Oldest
.done:	rts

; Draws in every part of the window that can be seen, and is in Dirty: all of
; it, or only what's changed.
Draw:	move.w	#1,IntIn
	aes	107,1,1,0		; wind_update: nobody else, please
	vdi	123,0,0			; v_hide_c
	move.w	#11,Which
.next:	move.w	Window,IntIn
	move.w	Which,IntIn+2
	aes	104,2,5,0		; the first, or next, of its rectangles
	move.w	#12,Which
	movem.w	IntOut+2,d0-d3
	tst.w	d2
	bne	.some
	tst.w	d3
	beq	.done
.some:	add.w	d0,d2			; to corners
	add.w	d1,d3
	subq.w	#1,d2
	subq.w	#1,d3
	movem.w	Dirty,d4-d7
	add.w	d4,d6
	add.w	d5,d7
	subq.w	#1,d6
	subq.w	#1,d7
	cmp.w	d4,d0			; what's in both
	bge	.a
	move.w	d4,d0
.a:	cmp.w	d5,d1
	bge	.b
	move.w	d5,d1
.b:	cmp.w	d6,d2
	ble	.c
	move.w	d6,d2
.c:	cmp.w	d7,d3
	ble	.d
	move.w	d7,d3
.d:	cmp.w	d0,d2
	blt	.next
	cmp.w	d1,d3
	blt	.next
	movem.w	d0-d3,PtsIn
	move.w	#1,IntIn
	vdi	129,2,1			; vs_clip
	tst.w	Whole
	beq	.change
	bsr	Everything
	bra	.next
.change: move.w	Oldest,d0
	lsl.w	#3,d0
	lea	Trail,a3
	add.w	d0,a3
	bsr	Line
	lea	Ends,a3
	bsr	Line
	bra	.next
.done:	vdi	122,0,1			; v_show_c
	clr.w	IntIn
	aes	107,1,1,0
	rts

; An empty window, and then all the lines.
Everything: move.w #1,IntIn		; (what's drawn stays, for once)
	vdi	32,0,1
	clr.w	IntIn
	vdi	25,0,1			; vsf_color
	move.w	#1,IntIn
	vdi	23,0,1			; vsf_interior
	vdi	114,2,0			; vr_recfl
	move.w	#3,IntIn
	vdi	32,0,1
	lea	Trail,a3
	moveq	#0,d6
.l:	bsr	Line
	addq.l	#8,a3
	addq.w	#1,d6
	cmp.w	#TRAIL,d6
	bne	.l
	rts

; The line whose ends are at a3, if there is one yet. (Drawn by turning over
; what's there, so that drawing it again takes it away.)
Line:	move.l	(a3),d0
	or.l	4(a3),d0
	beq	.x
	movem.w	(a3),d0-d3
	add.w	Inside,d0
	add.w	Inside+2,d1
	add.w	Inside,d2
	add.w	Inside+2,d3
	movem.w	d0-d3,PtsIn
	vdi	6,2,0			; v_pline
.x:	rts

Aes:	movem.l	d0-d2/a0-a2,-(sp)
	move.l	#AesArrays,d1
	move.w	#200,d0
	trap	#2
	movem.l	(sp)+,d0-d2/a0-a2
	rts
Vdi:	movem.l	d0-d2/a0-a2,-(sp)
	move.w	Handle,Contrl+12
	move.l	#VdiArrays,d1
	moveq	#115,d0
	trap	#2
	movem.l	(sp)+,d0-d2/a0-a2
	rts

	section	tables,data
AesArrays: dc.l	Control,Global,IntIn,IntOut,AddrIn,AddrOut
VdiArrays: dc.l	Contrl,IntIn,PtsIn,IntOut,PtsOut
Name:	dc.b	" Lines ",0
	even
Ends:	dc.w	40,30,160,80
Speeds:	dc.w	3,2,-4,3

	section	state,bss
Window:	ds.w	1
Handle:	ds.w	1
Desk:	ds.w	4
Inside:	ds.w	4
Dirty:	ds.w	4
Whole:	ds.w	1
Which:	ds.w	1
Stop:	ds.w	1
Oldest:	ds.w	1
Trail:	ds.w	4*TRAIL
Message: ds.w	8
Control: ds.w	5
Global:	ds.w	15
Contrl:	ds.w	12
IntIn:	ds.w	128
IntOut:	ds.w	128
PtsIn:	ds.w	128
PtsOut:	ds.w	128
AddrIn:	ds.l	3
AddrOut: ds.l	3
	ds.l	1024
Stack:	ds.l	1
	end
