// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#include "nb_sink.h"

#include <stdio.h>
#include <stdarg.h>
#include <string.h>

static int add(char *out, size_t cap, size_t *o, const char *fmt, ...)
{
    va_list ap;
    int n;

    if (*o >= cap) {
        return -1;
    }
    va_start(ap, fmt);
    n = vsnprintf(out + *o, cap - *o, fmt, ap);
    va_end(ap);

    if (n < 0 || (size_t)n >= cap - *o) {
        return -1;
    }
    *o += (size_t)n;
    return 0;
}

int nb_sink_json(char *out, size_t cap, const nb_telemetry_t *t,
                 uint32_t now_ms, int bat_mv)
{
    size_t o = 0;
    bool first = true;

    if (!out || cap < 32 || !t) {
        return -1;
    }
    out[0] = '\0';

#define SEP()                       \
    do {                            \
        if (!first) {               \
            if (add(out, cap, &o, ",") != 0) return -1; \
        }                           \
        first = false;              \
    } while (0)

#define NUM(valid, fmt, val)                            \
    do {                                                \
        SEP();                                          \
        if (add(out, cap, &o, "\"%s\":", key) != 0) return -1; \
        if (valid) {                                    \
            if (add(out, cap, &o, fmt, val) != 0) return -1;   \
        } else {                                        \
            if (add(out, cap, &o, "null") != 0) return -1;     \
        }                                               \
    } while (0)

    if (add(out, cap, &o, "{") != 0) {
        return -1;
    }

    {
        const char *key = "t";
        NUM(true, "%lu", (unsigned long)(now_ms / 1000u));
    }
    {
        const char *key = "v";
        bool ok = nb_telemetry_fresh(t, NB_F_SPEED, now_ms);
        NUM(ok, "%.1f", (double)t->speed_kmh);
    }
    {
        const char *key = "p";
        bool ok = nb_telemetry_fresh(t, NB_F_POWER, now_ms);
        NUM(ok, "%.0f", (double)t->power_w);
    }
    {
        const char *key = "b";
        bool ok = nb_telemetry_fresh(t, NB_F_BATTERY, now_ms) && t->battery_pct >= 0;
        NUM(ok, "%d", t->battery_pct);
    }
    {
        const char *key = "u";
        bool ok = nb_telemetry_fresh(t, NB_F_VOLTAGE, now_ms);
        NUM(ok, "%.2f", (double)t->voltage_v);
    }
    {
        const char *key = "g";
        bool ok = nb_telemetry_fresh(t, NB_F_GEAR, now_ms) && t->gear >= 0;
        NUM(ok, "%d", t->gear);
    }
    {
        const char *key = "lk";
        bool ok = nb_telemetry_fresh(t, NB_F_DIS_STATUS, now_ms);
        NUM(ok, "%d", t->locked ? 1 : 0);
    }
    {
        const char *key = "on";
        bool ok = nb_telemetry_fresh(t, NB_F_MAIN_POWER, now_ms);
        NUM(ok, "%d", t->powered_on ? 1 : 0);
    }
    {
        const char *key = "r";
        bool ok = nb_telemetry_fresh(t, NB_F_RANGE_REMAIN, now_ms) ||
                  nb_telemetry_fresh(t, NB_F_RANGE_EST, now_ms);
        NUM(ok, "%.1f", (double)t->range_km);
    }
    {
        const char *key = "d";
        bool ok = nb_telemetry_fresh(t, NB_F_TRIP_DIST, now_ms);
        NUM(ok, "%.1f", (double)t->trip_km);
    }
    {
        const char *key = "tm";
        bool ok = nb_telemetry_fresh(t, NB_F_TRIP_TIME, now_ms);
        NUM(ok, "%lu", (unsigned long)t->trip_sec);
    }
    {
        const char *key = "tp";
        bool ok = nb_telemetry_fresh(t, NB_F_TIRE, now_ms);
        SEP();
        if (add(out, cap, &o, "\"%s\":", key) != 0) return -1;
        if (ok) {
            if (add(out, cap, &o, "[%.2f,%.2f]",
                    (double)t->tp_front_bar, (double)t->tp_rear_bar) != 0) return -1;
        } else {
            if (add(out, cap, &o, "null") != 0) return -1;
        }
    }
    {
        const char *key = "tt";
        bool ok = nb_telemetry_fresh(t, NB_F_TIRE, now_ms);
        SEP();
        if (add(out, cap, &o, "\"%s\":", key) != 0) return -1;
        if (ok) {
            if (add(out, cap, &o, "[%.0f,%.0f]",
                    (double)t->tt_front_c, (double)t->tt_rear_c) != 0) return -1;
        } else {
            if (add(out, cap, &o, "null") != 0) return -1;
        }
    }
    if (bat_mv >= 0) {
        const char *key = "mv";
        NUM(true, "%d", bat_mv);
    }

    if (add(out, cap, &o, "}") != 0) {
        return -1;
    }

#undef NUM
#undef SEP
    return (int)o;
}
