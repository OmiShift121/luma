#include <stdint.h>
#include <stdio.h>
#include "esp_cpu.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#if !defined(CONFIG_IDF_TARGET_ESP32S3) || !defined(CONFIG_APP_BUILD_TYPE_RAM)
#error "Build the RAM benchmark with IDF_TARGET=esp32s3 and sdkconfig.defaults"
#endif

typedef int16_t sample_fn(int16_t, int16_t, int16_t, int16_t);
extern sample_fn process16, portable16, c_clamp, c_overflow, c_asm;

enum { SIZE = 2048, TRIALS = 35, METHODS = 5 };
static sample_fn *const functions[METHODS] = {process16, portable16, c_clamp, c_overflow, c_asm};
static const char *const names[METHODS] = {"luma_s3", "luma_portable", "c_clamp", "c_overflow", "c_asm"};
static int16_t data[SIZE][4];
static volatile uint32_t seed = 0x43978d21;
static uint32_t cycles[METHODS][TRIALS];

static uint32_t next(void) {
    seed = seed * 1664525u + 1013904223u;
    return seed >> 16;
}

static int16_t reference(int32_t x) {
    if (x < INT16_MIN) return INT16_MIN;
    if (x > INT16_MAX) return INT16_MAX;
    return x;
}

// Keep a single timing loop with an indirect call for all implementations.
// Consume the checksum outside the timed region.
static __attribute__((noinline, noclone)) int32_t run(sample_fn *fn, uint32_t *elapsed) {
    int32_t sum = 0;
    __asm__ volatile ("" ::: "memory");
    uint32_t start = esp_cpu_get_cycle_count();
    for (int i = 0; i < SIZE; ++i)
        sum += fn(data[i][0], data[i][1], data[i][2], data[i][3]);
    *elapsed = esp_cpu_get_cycle_count() - start;
    __asm__ volatile ("" ::: "memory");
    return sum;
}

static int8_t ref8(int32_t x) {
    return x < INT8_MIN ? INT8_MIN : x > INT8_MAX ? INT8_MAX : x;
}

typedef int8_t op8(int8_t, int8_t);
typedef int16_t op16(int16_t, int16_t);
extern op8 add8, sub8, mul8;
extern op16 add16, sub16, mul16;

static int validate(void) {
    for (int a = INT8_MIN; a <= INT8_MAX; ++a) {
        for (int b = INT8_MIN; b <= INT8_MAX; ++b) {
            if (add8(a, b) != ref8(a + b) || sub8(a, b) != ref8(a - b)
                    || mul8(a, b) != ref8(a * b)) return 0;
        }
    }
    static const int16_t edge[] = {INT16_MIN, -32767, -1, 0, 1, 2, 32766, INT16_MAX};
    for (size_t i = 0; i < sizeof(edge) / sizeof(*edge); ++i) {
        for (size_t j = 0; j < sizeof(edge) / sizeof(*edge); ++j) {
            int32_t a = edge[i], b = edge[j];
            if (add16(a, b) != reference(a + b) || sub16(a, b) != reference(a - b)
                    || mul16(a, b) != reference(a * b)) return 0;
        }
    }
    return 1;
}

static void measure(void) {
    if (!validate()) {
        puts("MISMATCH saturation");
        return;
    }
    int32_t expected = 0;
    for (int i = 0; i < SIZE; ++i) {
        int16_t *x = data[i];
        x[0] = next();
        x[1] = (int)(next() % 9) - 4;
        x[2] = next();
        x[3] = next();
        int16_t want = reference(reference(reference((int32_t)x[0] * x[1]) + x[2]) - x[3]);
        for (int j = 0; j < METHODS; ++j) {
            if (functions[j](x[0], x[1], x[2], x[3]) != want) {
                printf("MISMATCH %s sample=%d\n", names[j], i);
                return;
            }
        }
        expected += want;
    }
    for (int round = 0; round < TRIALS; ++round) {
        for (int j = 0; j < METHODS; ++j) {
            int m = (round + j) % METHODS;
            if (run(functions[m], &cycles[m][round]) != expected) {
                printf("MISMATCH %s round=%d\n", names[m], round);
                return;
            }
        }
    }
    printf("LUMA_S3 samples=%d trials=%d checksum=%ld cpu_mhz=%d\n",
           SIZE, TRIALS, (long)expected, CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ);
    for (int m = 0; m < METHODS; ++m) {
        printf("cycles %s", names[m]);
        for (int i = 0; i < TRIALS; ++i) printf(" %lu", (unsigned long)cycles[m][i]);
        printf("\n");
    }
    printf("LUMA_S3_OK\n");
    fflush(stdout);
}

void app_main(void) {
    // Give the USB console time to reconnect after ROM download.
    vTaskDelay(pdMS_TO_TICKS(1800));
    measure();
}
