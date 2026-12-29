#pragma once
#include <stdint.h>

// Main thread only. Fill the reusable 96 x 96 RGBA buffer before kad_add(1, ...).
void kad_reset(void);
uint8_t * _Nonnull kad_pixels(void);
void kad_add(uint32_t image, uint32_t locked, uint32_t burst);
void kad_add_day(uint32_t image, uint32_t locked, uint32_t burst, uint32_t day);
void kad_prepare(void);
uint32_t kad_group(uint32_t index);
uint32_t kad_analyzed(uint32_t index);
uint32_t kad_focus(uint32_t index);
uint32_t kad_light(uint32_t index);
uint32_t kad_score(uint32_t index);
uint32_t kad_best(uint32_t index);
uint32_t kad_state(uint32_t index);
uint32_t kad_current(void);
uint32_t kad_mark(uint32_t index, uint32_t state);
uint32_t kad_choose(uint32_t index);
// Keep bit 1 for the first image, bit 2 for the second or both (3).
uint32_t kad_pair(uint32_t first, uint32_t second, uint32_t keep);
uint32_t kad_can_undo(void);
void kad_undo(void);
void kad_commit(void);
