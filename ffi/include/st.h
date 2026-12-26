// The emulator core (Rust) as C: see ffi/src/lib.rs.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// An ST with its debugger and rewind. Use it from one thread at a time.
typedef struct STSession STSession;

#define ST_THUMB_WIDTH 96
#define ST_THUMB_HEIGHT 72

typedef struct {
    /// RGBA, `width` to a row: the whole of a line, blanking and all. Good until it next runs.
    const uint32_t *pixels;
    /// 1024 (medium resolution's pixels, twice as tall as they're wide), or 896 of the mono monitor's square ones.
    uint32_t width;
    uint32_t rows;
    bool mono, ntsc;
    /// 0 low, 1 medium, 2 high: whichever most of it was in.
    uint8_t resolution;
    /// What a monitor shows of it: from where, across and down, and how much.
    uint16_t view[4];
    /// Where the picture starts, when its borders are as they should be.
    uint16_t origin[2];
    /// Where there's been a picture: left's more than right if nowhere.
    uint16_t left, right, top, bottom;
    uint64_t number;
} STFrame;

/// From a description as JSON: `model`, `rom`, `hardDiscs`, and whatever's different from how it was sold.
/// NULL if it can't be made, with why in `error` (free it with st_string_free).
STSession *st_new(const char *machine, char **error);
void st_free(STSession *s);
void st_string_free(char *s);
void st_bytes_free(uint8_t *p, size_t length);

/// Runs for at most so many of the ST's clocks: 0 it did, 1 a frame ended, 2 the debugger stopped it.
int32_t st_run(STSession *s, uint64_t clocks);
uint64_t st_now(const STSession *s);
/// Its clocks, a second: 8 MHz, whatever the processor's.
double st_hz(const STSession *s);
/// Frames a second, as things are.
double st_rate(const STSession *s);
void st_frame(const STSession *s, STFrame *out);
/// Takes the sound made since last time: 48 kHz, left and right. Says how many numbers.
size_t st_audio(STSession *s, float *out, size_t max);
/// The latest of each channel's sound, before it's mixed: 1024 samples each, the YM's three and then the DMA sound.
void st_scope(const STSession *s, int8_t *out);

/// A key going down or up, by its ST code.
void st_key(STSession *s, uint8_t code, bool down);
void st_mouse(STSession *s, double dx, double dy);
/// Where the pointer should go: the frame's pixels and lines.
void st_point(STSession *s, double x, double y);
/// What's held on a port (0 or 1): up, down, left, right, fire (left button), right button.
void st_port(STSession *s, uint8_t port, uint16_t bits);
/// Bits: 0 power, 1 and 2 drive motors, 5 writing, 6 hard disc, 7 typing, 8 Caps Lock, 9 halted.
uint32_t st_lights(STSession *s);
/// How often each drive's head has stepped.
void st_steps(const STSession *s, uint32_t *out);
/// Bits for each drive whose disc has been written to and not saved; bit 4 if a hard disc has.
uint32_t st_unsaved(const STSession *s);
/// How many characters have ever been printed.
uint64_t st_printed(const STSession *s);

/// Everything else, as JSON: {"ok": …} or {"error": "…"}. With no session, the few that don't need one.
char *st_command(STSession *s, const char *name, const char *arguments);
void st_peek(const STSession *s, uint32_t address, uint8_t *out, size_t length);
bool st_poke(STSession *s, uint32_t address, const uint8_t *data, size_t length);

uint8_t *st_save_state(STSession *s, size_t *length);
/// NULL if it worked, or why not.
char *st_load_state(STSession *s, const uint8_t *data, size_t length);

/// A rewind snapshot's picture, and when it was.
uint64_t st_thumbnail(const STSession *s, size_t index, uint32_t *out);
char *st_screen_text(const STSession *s);
