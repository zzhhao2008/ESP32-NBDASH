# Copyright (c) 2026 ESP32-NBDASH contributors
# SPDX-License-Identifier: GPL-3.0-only
#
# 顶层工程文件。用法：
#   idf.py set-target esp32s3
#   idf.py build
#   idf.py -p COMx flash monitor

cmake_minimum_required(VERSION 3.16)

include($ENV{IDF_PATH}/tools/cmake/project.cmake)

project(esp32_nbdash)
