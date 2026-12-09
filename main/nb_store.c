// Copyright (c) 2026 ESP32-NBDASH contributors
// SPDX-License-Identifier: GPL-3.0-only

#include "nb_store.h"

#include <string.h>

#include "esp_log.h"
#include "nvs.h"
#include "nvs_flash.h"

#define TAG "NB_STORE"

#define NB_NVS_NAMESPACE "nbcred"
#define NB_NVS_KEY       "cred"
#define NB_CRED_MAGIC    0x4E424431u   /* "NBD1" */
#define NB_CRED_VERSION  1

typedef struct {
    uint32_t magic;
    uint16_t version;
    uint16_t ble_board;
    char     name[33];
    uint8_t  sn[32];
    uint8_t  sn_len;
    uint8_t  key[32];
    uint8_t  key_len;
    uint8_t  mac[6];
    uint8_t  mac_valid;
} nb_cred_blob_t;

esp_err_t nb_store_init(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_LOGW(TAG, "NVS 需要重新初始化（0x%x），擦除后重试", err);
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    return err;
}

bool nb_store_load(nb_credentials_t *cred)
{
    nvs_handle_t h;
    nb_cred_blob_t blob;
    size_t len = sizeof(blob);
    esp_err_t err;

    if (!cred) {
        return false;
    }
    err = nvs_open(NB_NVS_NAMESPACE, NVS_READONLY, &h);
    if (err != ESP_OK) {
        return false;
    }
    err = nvs_get_blob(h, NB_NVS_KEY, &blob, &len);
    nvs_close(h);
    if (err != ESP_OK || len != sizeof(blob) || blob.magic != NB_CRED_MAGIC) {
        return false;
    }
    if (blob.version != NB_CRED_VERSION) {
        ESP_LOGW(TAG, "凭证版本不支持：%u", blob.version);
        return false;
    }

    memset(cred, 0, sizeof(*cred));
    memcpy(cred->ble_name, blob.name, sizeof(cred->ble_name) - 1);
    cred->ble_name[sizeof(cred->ble_name) - 1] = '\0';
    memcpy(cred->sn, blob.sn, sizeof(cred->sn));
    cred->sn_len = blob.sn_len;
    memcpy(cred->key, blob.key, sizeof(cred->key));
    cred->key_len = blob.key_len;
    cred->ble_board = (uint8_t)(blob.ble_board ? blob.ble_board : 0x04);
    memcpy(cred->mac, blob.mac, sizeof(cred->mac));
    cred->mac_valid = blob.mac_valid != 0;

    if (cred->sn_len > sizeof(cred->sn) || cred->key_len > sizeof(cred->key)) {
        ESP_LOGW(TAG, "凭证长度异常，判定无效");
        return false;
    }
    return cred->ble_name[0] != '\0' && cred->key_len != 0;
}

esp_err_t nb_store_save(const nb_credentials_t *cred)
{
    nvs_handle_t h;
    nb_cred_blob_t blob;
    esp_err_t err;

    if (!cred || cred->ble_name[0] == '\0') {
        return ESP_ERR_INVALID_ARG;
    }

    memset(&blob, 0, sizeof(blob));
    blob.magic = NB_CRED_MAGIC;
    blob.version = NB_CRED_VERSION;
    blob.ble_board = cred->ble_board ? cred->ble_board : 0x04;
    memcpy(blob.name, cred->ble_name, sizeof(blob.name) - 1);
    blob.sn_len = cred->sn_len > sizeof(blob.sn) ? (uint8_t)sizeof(blob.sn) : cred->sn_len;
    memcpy(blob.sn, cred->sn, blob.sn_len);
    blob.key_len = cred->key_len > sizeof(blob.key) ? (uint8_t)sizeof(blob.key) : cred->key_len;
    memcpy(blob.key, cred->key, blob.key_len);
    memcpy(blob.mac, cred->mac, sizeof(blob.mac));
    blob.mac_valid = cred->mac_valid ? 1 : 0;

    err = nvs_open(NB_NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err != ESP_OK) {
        return err;
    }
    err = nvs_set_blob(h, NB_NVS_KEY, &blob, sizeof(blob));
    if (err == ESP_OK) {
        err = nvs_commit(h);
    }
    nvs_close(h);

    if (err == ESP_OK) {
        ESP_LOGI(TAG, "凭证已保存：name=%s snLen=%u keyLen=%u",
                 cred->ble_name, cred->sn_len, cred->key_len);
    } else {
        ESP_LOGE(TAG, "凭证保存失败 0x%x", err);
    }
    return err;
}

esp_err_t nb_store_erase(void)
{
    nvs_handle_t h;
    esp_err_t err = nvs_open(NB_NVS_NAMESPACE, NVS_READWRITE, &h);

    if (err != ESP_OK) {
        return err;
    }
    err = nvs_erase_all(h);
    if (err == ESP_OK) {
        err = nvs_commit(h);
    }
    nvs_close(h);
    ESP_LOGW(TAG, "凭证已清除");
    return err;
}
