# Copyright (c) 2026 ESP32-NBDASH contributors
# SPDX-License-Identifier: GPL-3.0-only
#
# 主机端单元测试（不依赖 ESP-IDF）
#   make run        编译并运行
#   make clean      清理
# Windows 下用 Git Bash / MSYS2 / WSL 均可，需要 gcc 或 clang。

CC      ?= cc
CFLAGS  ?= -std=c11 -O2 -Wall -Wextra -Wno-unused-parameter
INC     := -I../main
SRCS    := test_nb_core.c ../main/nb_crypto.c ../main/nb_framer.c
BIN     := test_nb_core

.PHONY: all run clean

all: $(BIN)

$(BIN): $(SRCS) ../main/nb_crypto.h ../main/nb_framer.h
	$(CC) $(CFLAGS) $(INC) -o $@ $(SRCS)

run: $(BIN)
	./$(BIN)

clean:
	rm -f $(BIN) $(BIN).exe
