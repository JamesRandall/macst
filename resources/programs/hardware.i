; The ST's hardware, by the names it's usually given.

SHIFTBASE equ	$ffff8200		; the picture's address: its top byte…
SHIFTMID equ	$ffff8203		; …and its middle one
PALETTE	equ	$ffff8240		; sixteen colours, a word each
SHIFTMODE equ	$ffff8260		; 0 low, 1 medium, 2 high
PSGSEL	equ	$ffff8800		; the sound chip: which register,
PSGDATA	equ	$ffff8802		; and what's to go in it
IERA	equ	$fffffa07		; the MFP: which interrupts are on,
IERB	equ	$fffffa09
ISRA	equ	$fffffa0f		; being served,
IMRA	equ	$fffffa13		; and let through
IMRB	equ	$fffffa15
TBCR	equ	$fffffa1b		; timer B: what it counts,
TBDR	equ	$fffffa21		; and how many of them

VBLVEC	equ	$70
TBVEC	equ	$120

BLACK	equ	$000
WHITE	equ	$777
