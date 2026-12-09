# Copyright (c) 2026 ESP32-NBDASH contributors
# SPDX-License-Identifier: GPL-3.0-only

idf_component_register(
    SRCS
        "main.c"
        "nb_crypto.c"
        "nb_framer.c"
        "nb_session.c"
        "nb_telemetry.c"
        "nb_poller.c"
        "nb_store.c"
        "nb_sink.c"
        "nb_ble.c"
        "nb_app.c"
    INCLUDE_DIRS
        "."
    REQUIRES
        nvs_flash
        bt
        driver
        esp_adc
        esp_timer
)
