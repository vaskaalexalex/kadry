#pragma once
#include <stdint.h>

// Main thread only. Fill the reusable 96 x 96 RGBA buffer before kad_add(1, ...).
void kad_reset(void);
uint8_t * _Nonnull kad_pixels(void);
void kad_add(uint32_t image, uint32_t locked, uint32_t burst);
void kad_prepare(void);
uint32_t kad_group(uint32_t index);
uint32_t kad_score(uint32_t index);
uint32_t kad_best(uint32_t index);
uint32_t kad_state(uint32_t index);
uint32_t kad_current(void);
uint32_t kad_mark(uint32_t index, uint32_t state);
uint32_t kad_choose(uint32_t index);
uint32_t kad_can_undo(void);
void kad_undo(void);
void kad_commit(void);
