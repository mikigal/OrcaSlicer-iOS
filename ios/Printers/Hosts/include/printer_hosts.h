// Print hosts such as OctoPrint, PrusaLink and Moonraker, for the app. Upstream's own classes do the work.
//
// Rules that hold for every function:
// - Strings are UTF-8.
// - Functions that can fail return ph_status and, when `error` is not NULL, describe the failure there. Release it with
//   ph_error_clear(). On failure, output parameters are not written.
// - `char **` outputs are owned by the caller and released with ph_string_free().
// - A function with a ph_canceler talks to the printer and returns when that is over, which can take minutes. Call it from a
//   thread of its own, never from the main thread, a GCD queue of others or a Swift task.
// - Every function is safe from any thread, and calls for the same connection may overlap.
// - The secret is never in a log, a message or the JSON.
// - JSON objects can gain keys. Ignore keys you do not know.
#ifndef PRINTER_HOSTS_H
#define PRINTER_HOSTS_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// --- Errors ----------------------------------------------------------------------------------------------------------

typedef enum ph_status {
    PH_OK                    = 0,
    PH_INVALID_ARGUMENT      = 1,  // the caller passed something wrong; a bug in the app
    PH_UNREACHABLE           = 2,  // nobody answers at the address
    PH_WRONG_CREDENTIALS     = 3,
    PH_NOT_ALLOWED           = 4,  // the printer answers but refuses, or cannot do this at all
    PH_UNTRUSTED_CERTIFICATE = 5,  // unknown or changed; see `fingerprint`
    PH_BUSY                  = 6,
    PH_STORAGE_FULL          = 7,
    PH_INTERRUPTED           = 8,  // the connection broke off, so the file is not usable
    PH_REJECTED              = 9,  // the printer or this library does not take the request, for the reason in the message
    PH_CANCELED              = 10,
    PH_INTERNAL_ERROR        = 11, // unexpected; a bug here or in upstream's code
    PH_REFUSED               = 12, // by a person at the printer; only from ph_pair()
    PH_NO_ANSWER             = 13, // from a person at the printer; only from ph_pair()
} ph_status;

typedef struct ph_error {
    ph_status status;
    char     *message;     // for the user, in English; never NULL after a failure
    char     *fingerprint; // of the certificate the printer shows: SHA-256 as "A1:B2:...". Only for PH_UNTRUSTED_CERTIFICATE.
} ph_error;

void ph_error_clear(ph_error *error);
void ph_string_free(char *string);

// --- Connection ------------------------------------------------------------------------------------------------------

typedef struct ph_printer {
    const char *kind; // moonraker, octoprint, prusalink, duet, crealityprint, elegoolink, flashforge, ultimaker, repetier, mks,
                      // esp3d, flashair or astrobox
    // A name or an IP address, with a port when it is not the usual one. "https://" in front asks for a safe connection;
    // without it the connection is plain HTTP, as in the desktop app. A name and password in it are refused.
    const char *address;
    // These can be NULL.
    const char *user;
    const char *secret;      // an API key, a password or an access code
    const char *serial;
    const char *model;       // as ph_identify() told it. Only Elegoo's printers need it, and it saves them some requests.
    const char *certificate; // the fingerprint a person has confirmed
    const char *unit;        // which printer of a Repetier-Server: its "slug", see ph_list_units(). Not needed when there is only one.
    // Only for tests, where a printer cannot have its fixed ports and nobody wants to wait: "8080=51234,patience=0.1,approval=2".
    const char *test;
} ph_printer;

typedef struct ph_connection ph_connection;

// Checks what can be checked without the printer, and sends nothing. An UltiMaker can lack the user and the secret here, but only
// ph_pair() works without them.
ph_status ph_connection_create(const ph_printer *printer, ph_connection **connection, ph_error *error);

// Not while another call uses the connection.
void ph_connection_destroy(ph_connection *connection);

// Ends calls early. One can serve several calls, and stays canceled.
typedef struct ph_canceler ph_canceler;
ph_canceler *ph_canceler_create(void);
void         ph_canceler_cancel(ph_canceler *canceler);
void         ph_canceler_destroy(ph_canceler *canceler);

// Connects, and checks the address, the certificate and the credentials, as far as the host has any:
// {"model": "Elegoo Centauri Carbon 2", "serial": "...", "firmware": "OctoPrint 1.10.0"}
// Most hosts tell less. What is not known is null.
ph_status ph_identify(ph_connection *connection, ph_canceler *canceler, char **json, ph_error *error);

// --- For the form that adds a printer --------------------------------------------------------------------------------

typedef struct ph_applicant {
    // The printer shows both to the person who decides, so they should recognise them: the names of the app and of the device.
    const char *application;
    const char *user;
    void       *context;
    void (*asked)(void *context); // once, when the printer shows the question; on the calling thread; can be NULL
} ph_applicant;

// Asks an UltiMaker for access and waits until a person allows it on the printer's screen. Then `user` and `secret` are those for
// ph_printer. Release both with ph_string_free(). Other hosts fail with PH_NOT_ALLOWED.
//
// - PH_REFUSED when the person does not allow it, and PH_NO_ANSWER when nobody decides within five minutes. The printer can go on
//   showing the question then, also after PH_CANCELED, but an answer to it has no effect here.
// - While it waits, a connection that breaks off is no failure for about half a minute. And when iOS has stopped the app for a while,
//   it asks once more before it gives up, so what a person has decided meanwhile counts.
// - PH_REJECTED before anybody is asked when it is a model that ph_send() cannot use.
ph_status ph_pair(ph_connection *connection, const ph_applicant *applicant, ph_canceler *canceler, char **user, char **secret, ph_error *error);

// The printers of a Repetier-Server, for ph_printer.unit. There can be none. Other hosts fail with PH_NOT_ALLOWED.
// {"units": [{"unit": "Marlin_RAMPS", "name": "Marlin RAMPS", "online": true}]}
// "name" is for people. "online" is null when the server does not tell it.
ph_status ph_list_units(ph_connection *connection, ph_canceler *canceler, char **json, ph_error *error);

// --- Sending ---------------------------------------------------------------------------------------------------------

typedef struct ph_file {
    const char *path;
    // The name for the printer, without a folder. The ending of the file is added when it is missing, and spaces around the name
    // are left out. A name that the host
    // would change or could misread is refused with PH_REJECTED, but for two hosts:
    // - Creality's printers get "_" for each space, as from the desktop app.
    // - ESP3D stores names of eight letters or digits only. It gets a shortened one, so two files can have the same.
    const char *name;
    bool        start_print;
    // For a print that starts. Only Elegoo's and Flashforge's printers know them.
    bool        level_bed;
    bool        calibrate_flow; // Flashforge only
    bool        record_timelapse;
} ph_file;

typedef struct ph_progress {
    void *context;
    void (*changed)(void *context, double fraction); // from 0 to 1, on the calling thread; can be NULL
} ph_progress;

// Sends a file, and starts it when asked to. The file is read while it is sent and is never in memory as a whole.
// {"name": "cube.gcode", "started": true}
// "name" is what the printer calls the file.
//
// After PH_CANCELED and PH_INTERRUPTED no print has started and the file is incomplete. OctoPrint, Moonraker, Prusa's own
// firmware and Duet receive it under another name, so it never appears among their files. MKS, ESP3D and FlashAir write to
// their card directly, and a part of the file can stay there. What the others do is not documented. Canceling in the moment
// after the last byte can come too late.
ph_status ph_send(ph_connection *connection, const ph_file *file, const ph_progress *progress, ph_canceler *canceler, char **json,
                  ph_error *error);

// --- State and control, for Moonraker only ---------------------------------------------------------------------------

// What the printer is doing. Other hosts fail with PH_NOT_ALLOWED.
// {"activity": "printing", "message": null, "job": "cube.gcode", "progress": 0.42, "remaining": 1260, "layer": 12,
//  "layerCount": 100, "nozzle": {"current": 219.8, "target": 220}, "bed": {...}, "chamber": {...}}
// "activity" is offline, idle, preparing, printing, paused, finished or failed. "message" says more about it, for people.
// "offline" means that Moonraker answers, but Klipper does not run. What is not known is null.
ph_status ph_state(ph_connection *connection, ph_canceler *canceler, char **json, ph_error *error);

typedef enum ph_action {
    PH_PAUSE  = 0,
    PH_RESUME = 1,
    PH_STOP   = 2,
} ph_action;

// Fails with PH_REJECTED when there is nothing to pause, resume or stop.
ph_status ph_control(ph_connection *connection, ph_action action, ph_canceler *canceler, ph_error *error);

#ifdef __cplusplus
}
#endif

#endif
