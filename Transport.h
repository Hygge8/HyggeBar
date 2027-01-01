#import <Foundation/Foundation.h>

// Keep the button responsive while older playback samples are still arriving.
// Owned by the main thread and reset whenever the current track/player changes.
typedef struct {
    BOOL pending;
    BOOL target;
    double issued, timeout;
} HBTransport;

static void requestPlayback(HBTransport *state, BOOL target, double now, double timeout) {
    *state = (HBTransport){YES, target, now, timeout};
}

static BOOL displayedPlayback(HBTransport *state, BOOL reported, double now) {
    if (!state->pending) return reported;
    double elapsed = now - state->issued;
    // A single in-flight callback can match a rapid double tap by coincidence.
    if (elapsed >= state->timeout || elapsed < 0 || (elapsed >= 0.45 && reported == state->target)) {
        state->pending = NO;
        return reported;
    }
    return state->target;
}
