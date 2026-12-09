// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only
//
// 主机端单元测试：不依赖 ESP-IDF，用系统编译器即可运行。
//   make -C test run
// 覆盖：SHA-1 / AES-128 / KDF / 明文帧 / 会话加密帧 / 篡改检测 / 帧重组。

#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>

#include "nb_crypto.h"
#include "nb_framer.h"

static int g_pass;
static int g_fail;

#define CHECK(cond, fmt, ...)                                              \
    do {                                                                   \
        if (cond) {                                                        \
            g_pass++;                                                      \
        } else {                                                           \
            g_fail++;                                                      \
            printf("  FAIL %s:%d  " fmt "\n", __FILE__, __LINE__,          \
                   ##__VA_ARGS__);                                         \
        }                                                                  \
    } while (0)

static void to_hex(char *out, const uint8_t *p, size_t n)
{
    static const char h[] = "0123456789ABCDEF";
    size_t o = 0;

    for (size_t i = 0; i < n; i++) {
        out[o++] = h[p[i] >> 4];
        out[o++] = h[p[i] & 0x0F];
    }
    out[o] = '\0';
}

static void from_hex(uint8_t *out, size_t cap, const char *hex, size_t *outlen)
{
    size_t n = strlen(hex) / 2;
    size_t i;

    if (n > cap) {
        n = cap;
    }
    for (i = 0; i < n; i++) {
        unsigned v;
        sscanf(hex + i * 2, "%2x", &v);
        out[i] = (uint8_t)v;
    }
    *outlen = n;
}

/* ------------------------------------------------------------------ */

static void test_sha1(void)
{
    uint8_t d[20];
    char hex[41];

    printf("[SHA-1]\n");

    nb_sha1((const uint8_t *)"abc", 3, d);
    to_hex(hex, d, 20);
    CHECK(strcmp(hex, "A9993E364706816ABA3E25717850C26C9CD0D89D") == 0,
          "SHA1(\"abc\") = %s", hex);

    nb_sha1((const uint8_t *)"", 0, d);
    to_hex(hex, d, 20);
    CHECK(strcmp(hex, "DA39A3EE5E6B4B0D3255BFEF95601890AFD80709") == 0,
          "SHA1(\"\") = %s", hex);

    /* 跨块边界（> 55 字节会多一个填充块） */
    nb_sha1((const uint8_t *)
                "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            56, d);
    to_hex(hex, d, 20);
    CHECK(strcmp(hex, "84983E441C3BD26EBAAE4AA1F95129E5E54670F1") == 0,
          "SHA1(56B) = %s", hex);
}

static void test_aes(void)
{
    uint8_t key[16], in[16], out[16];
    char hex[33];
    size_t n;

    printf("[AES-128 ECB]\n");

    /* FIPS-197 附录 C.1 */
    from_hex(key, sizeof(key), "000102030405060708090A0B0C0D0E0F", &n);
    from_hex(in, sizeof(in), "00112233445566778899AABBCCDDEEFF", &n);
    nb_aes128_encrypt_block(key, in, out);
    to_hex(hex, out, 16);
    CHECK(strcmp(hex, "69C4E0D86A7B0430D8CDB78070B4C55A") == 0,
          "AES-128 FIPS197 = %s", hex);

    /* 附录 B：全零密钥 + 全零明文 */
    memset(key, 0, sizeof(key));
    memset(in, 0, sizeof(in));
    nb_aes128_encrypt_block(key, in, out);
    to_hex(hex, out, 16);
    CHECK(strcmp(hex, "66E94BD4EF8A2C3B884CFA59CA342B2E") == 0,
          "AES-128 zero = %s", hex);
}

static void test_kdf(void)
{
    uint8_t a[16], b[16];
    uint8_t k1[16], k2[16], k3[16];

    printf("[KDF]\n");

    /* 名字恰好 16 字节：原样作为材料 */
    nb_name_key16("N2GZ1234ABCD5678", a);
    CHECK(memcmp(a, "N2GZ1234ABCD5678", 16) == 0,
          "name_key16(16B) 未原样返回");

    /* 名字 20 字节：取后 16 字节 */
    nb_name_key16("XXN2GZ1234ABCD5678", a);
    CHECK(memcmp(a, "N2GZ1234ABCD5678", 16) == 0,
          "name_key16 未取后 16 字节");

    /* 短名字：零填充 */
    nb_name_key16("ABC", a);
    CHECK(a[0] == 'A' && a[3] == 0x00 && a[15] == 0x00, "name_key16 未零填充");

    /* 派生结果确定、且随输入变化 */
    memset(a, 0x11, sizeof(a));
    memset(b, 0x22, sizeof(b));
    nb_derive_key(a, 16, b, 16, k1);
    nb_derive_key(a, 16, b, 16, k2);
    CHECK(memcmp(k1, k2, 16) == 0, "KDF 不确定");

    b[0] ^= 0x01;
    nb_derive_key(a, 16, b, 16, k3);
    CHECK(memcmp(k1, k3, 16) != 0, "KDF 对输入不敏感");

    /* b 为 NULL 时应使用固定种子，且与空材料不同 */
    nb_derive_key(a, 16, NULL, 0, k3);
    CHECK(memcmp(k1, k3, 16) != 0, "KDF 种子分支未生效");
}

/* 0x5B 明文帧：构造 → 解析 */
static void test_precomm_frame(void)
{
    static const char *name = "N2GZ1234ABCD5678";
    nb_cipher_t v;
    uint8_t payload[16 + 8];
    uint8_t wire[NB_MAX_FRAME];
    uint8_t ap[16], sn[32], sn_len = 0, idx = 0;
    char hex[2 * NB_MAX_FRAME + 1];
    int n, rc;

    printf("[明文帧 0x5B]\n");

    for (int i = 0; i < 16; i++) {
        payload[i] = (uint8_t)(0xA0 + i);          /* authParam */
    }
    memcpy(payload + 16, "SN123456", 8);           /* 车辆 SN */

    nb_cipher_precomm(&v, name);
    n = nb_frame_build(&v, 0x3E, 0x5B, 1, payload, sizeof(payload),
                       wire, sizeof(wire));
    CHECK(n == (int)sizeof(payload) + 13, "0x5B 帧长 %d", n);
    CHECK(wire[0] == 0x5A && wire[1] == 0xA5, "同步头错误");
    CHECK(wire[2] == sizeof(payload), "LEN 字段 %u", wire[2]);
    /* serial==0 帧的尾部形态：00 00 sumLo sumHi 00 00 */
    CHECK(wire[n - 6] == 0 && wire[n - 5] == 0 && wire[n - 1] == 0,
          "明文帧尾部不是 00 00 xx xx 00 00");

    to_hex(hex, wire, (size_t)n);
    printf("  frame = %s\n", hex);

    rc = nb_precomm_parse(wire, (size_t)n, name, ap, sn, &sn_len, &idx);
    CHECK(rc == 0, "precomm_parse rc=%d", rc);
    CHECK(memcmp(ap, payload, 16) == 0, "authParam 不一致");
    CHECK(sn_len == 8 && memcmp(sn, "SN123456", 8) == 0,
          "SN 不一致 len=%u", sn_len);
    CHECK(idx == 1, "idx=%u 应为 1", idx);

    /* 名字不匹配必须失败 */
    rc = nb_precomm_parse(wire, (size_t)n, "WRONGNAME0000000", ap, sn, &sn_len, &idx);
    CHECK(rc != 0, "广播名不匹配却解析成功 rc=%d", rc);
}

/* 会话加密帧：构造 → 解析 → 重放 → 篡改 */
static void test_session_frame(void)
{
    uint8_t key[32], ap[16];
    nb_cipher_t tx, rx;
    uint8_t payload[2] = { 0x01, 0x2C };   /* 车速 30.0 km/h */
    uint8_t wire[NB_MAX_FRAME];
    nb_resp_t r;
    int n, rc;

    printf("[会话加密帧]\n");

    memset(key, 0x5A, sizeof(key));
    for (int i = 0; i < 16; i++) {
        ap[i] = (uint8_t)(0x10 + i);
    }

    nb_cipher_session(&tx, key, sizeof(key), ap, 1);
    nb_cipher_session(&rx, key, sizeof(key), ap, 1);

    /* 第一帧：serial 应为 2 */
    n = nb_frame_build(&tx, 0x01, 0x01, 0x26, payload, sizeof(payload),
                       wire, sizeof(wire));
    CHECK(n == (int)sizeof(payload) + 13, "会话帧长 %d", n);
    CHECK(tx.tx == 2, "首帧 serial=%u 应为 2", (unsigned)tx.tx);
    CHECK(wire[n - 1] == 0x02 && wire[n - 2] == 0x00, "尾部 serial 字段错误");

    rc = nb_frame_parse(&rx, wire, (size_t)n, &r);
    CHECK(rc == 0, "parse rc=%d", rc);
    CHECK(r.src == 0x3E, "src=0x%02X", r.src);
    CHECK(r.dst == 0x01, "dst=0x%02X", r.dst);
    CHECK(r.cmd == 0x01, "cmd=0x%02X", r.cmd);
    CHECK(r.idx == 0x26, "idx=0x%02X", r.idx);
    CHECK(r.len == 2 && r.payload[0] == 0x01 && r.payload[1] == 0x2C,
          "payload 不一致");
    CHECK(r.serial == 2, "serial=%u", (unsigned)r.serial);

    /* 重放同一帧必须被拒绝（-2） */
    rc = nb_frame_parse(&rx, wire, (size_t)n, &r);
    CHECK(rc == -2, "重放未被拒绝 rc=%d", rc);

    /* 第二帧 serial=3，篡改 1 bit 必须被拒绝（-3） */
    n = nb_frame_build(&tx, 0x01, 0x01, 0x26, payload, sizeof(payload),
                       wire, sizeof(wire));
    CHECK(tx.tx == 3, "第二帧 serial=%u 应为 3", (unsigned)tx.tx);
    wire[4] ^= 0x01;
    rc = nb_frame_parse(&rx, wire, (size_t)n, &r);
    CHECK(rc == -3, "篡改未被检出 rc=%d", rc);

    /* 不同 authParam 必须解不出来 */
    {
        nb_cipher_t other;
        uint8_t ap2[16];
        memcpy(ap2, ap, sizeof(ap));
        ap2[0] ^= 0xFF;
        nb_cipher_session(&other, key, sizeof(key), ap2, 1);
        n = nb_frame_build(&tx, 0x01, 0x01, 0x26, payload, sizeof(payload),
                           wire, sizeof(wire));
        rc = nb_frame_parse(&other, wire, (size_t)n, &r);
        CHECK(rc == -3, "错误的 authParam 未被拒绝 rc=%d", rc);
    }

    /* 明文帧降级攻击：已进入加密会话后不得接受 serial==0 帧 */
    {
        nb_cipher_t plain;
        uint8_t w2[NB_MAX_FRAME];
        int m;

        nb_cipher_precomm(&plain, "N2GZ1234ABCD5678");
        m = nb_frame_build(&plain, 0x3E, 0x5B, 1, payload, sizeof(payload),
                           w2, sizeof(w2));
        rc = nb_frame_parse(&rx, w2, (size_t)m, &r);
        CHECK(rc == -2, "明文降级未被拒绝 rc=%d", rc);
    }
}

/* 帧重组：任意切分 + 垃圾字节重同步 */
static void test_framer(void)
{
    uint8_t key[32], ap[16];
    nb_cipher_t tx;
    nb_framer_t f;
    uint8_t wire[NB_MAX_FRAME];
    uint8_t out[NB_MAX_FRAME];
    uint8_t payload[10];
    int n, got, total = 0;

    printf("[帧重组]\n");

    memset(key, 0x33, sizeof(key));
    memset(ap, 0x44, sizeof(ap));
    memset(payload, 0x77, sizeof(payload));
    nb_cipher_session(&tx, key, sizeof(key), ap, 1);
    n = nb_frame_build(&tx, 0x01, 0x01, 0xB5, payload, sizeof(payload),
                       wire, sizeof(wire));

    /* 3 字节一片送入 */
    nb_framer_init(&f);
    for (int i = 0; i < n; i += 3) {
        int chunk = (n - i < 3) ? (n - i) : 3;
        nb_framer_feed(&f, wire + i, (size_t)chunk);
        got = nb_framer_pop(&f, out, sizeof(out));
        if (got > 0) {
            CHECK(got == n, "重组长度 %d 应为 %d", got, n);
            CHECK(memcmp(out, wire, (size_t)n) == 0, "重组内容不一致");
            total++;
        }
    }
    CHECK(total == 1, "分片重组得到 %d 帧，应为 1", total);
    CHECK(f.len == 0, "重组后缓冲残留 %u 字节", (unsigned)f.len);

    /* 前置垃圾 + 半帧 */
    nb_framer_init(&f);
    {
        uint8_t junk[5] = { 0x00, 0x11, 0x22, 0x33, 0x44 };
        nb_framer_feed(&f, junk, sizeof(junk));
    }
    nb_framer_feed(&f, wire, (size_t)n);
    got = nb_framer_pop(&f, out, sizeof(out));
    CHECK(got == n && memcmp(out, wire, (size_t)n) == 0,
          "垃圾前缀后重组失败 got=%d", got);

    /* 假同步头：5A A5 FF ... 应被跳过 */
    nb_framer_init(&f);
    {
        uint8_t fake[4] = { 0x5A, 0xA5, 0xFF, 0x00 };
        nb_framer_feed(&f, fake, sizeof(fake));
    }
    nb_framer_feed(&f, wire, (size_t)n);
    got = nb_framer_pop(&f, out, sizeof(out));
    CHECK(got == n && memcmp(out, wire, (size_t)n) == 0,
          "假同步头后重组失败 got=%d", got);
    CHECK(f.resync_count >= 1, "未记录重同步次数");

    /* 两帧连发 */
    nb_framer_init(&f);
    n = nb_frame_build(&tx, 0x01, 0x01, 0x26, payload, sizeof(payload),
                       wire, sizeof(wire));
    nb_framer_feed(&f, wire, (size_t)n);
    nb_framer_feed(&f, wire, (size_t)n);
    got = nb_framer_pop(&f, out, sizeof(out));
    CHECK(got == n, "双帧第一帧 got=%d", got);
    got = nb_framer_pop(&f, out, sizeof(out));
    CHECK(got == n, "双帧第二帧 got=%d", got);
    got = nb_framer_pop(&f, out, sizeof(out));
    CHECK(got == 0, "多余帧 got=%d", got);
}

/* ------------------------------------------------------------------ */

int main(void)
{
    printf("=== ESP32-NBDASH 主机端单元测试 ===\n");

    test_sha1();
    test_aes();
    test_kdf();
    test_precomm_frame();
    test_session_frame();
    test_framer();

    printf("\n----------------------------------\n");
    printf("PASS %d / %d", g_pass, g_pass + g_fail);
    if (g_fail) {
        printf("   FAIL %d\n", g_fail);
        return 1;
    }
    printf("\nALL TESTS PASSED\n");
    return 0;
}
