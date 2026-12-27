// Cordon's core, for the Mac app. Implemented in src/ffi.rs.
#ifndef CORDON_H
#define CORDON_H

typedef struct CordonHost CordonHost;

// One event, as a line of JSON:
//   {"event":"phone","key":"...","name":"Pixel 10 Pro","state":"found|asking|waiting|sharing|gone","app":"0.1.0"}
//   {"event":"traffic","up":1234,"down":5678}
// Called on a thread of the library.
typedef void (*CordonEventFn)(const char *json, void *context);

// Starts watching the USB ports. `allowed` is a JSON array of the keys of the phones to share
// with, or NULL to share with every phone. Returns NULL when it cannot start.
CordonHost *cordon_start(const char *allowed, CordonEventFn on_event, void *context);

// Shares with this phone from now on, starting now if it is plugged in.
void cordon_allow(CordonHost *host, const char *key);

// Stops sharing with this phone.
void cordon_forget(CordonHost *host, const char *key);

// Tells the phones to drop their tunnels, waits for that, and frees the host.
void cordon_stop(CordonHost *host);

#endif
