#pragma once
/* Each tensor bicubic is 16 poles, v fastest. Each triangle is three corners. */
MCGStatus mcg_sculpt(const MCGPoint *net, size_t count, int stride, const char *seed, MCGShape **result);
