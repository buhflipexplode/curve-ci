/* SPDX-License-Identifier: 0BSD */
#include <pixman.h>
#include <stdio.h>
#include <stdlib.h>

#include "pool-buffer.h"
#include "render.h"
#include "slurp.h"

static pixman_color_t u32_to_pixman(uint32_t color) {
	uint32_t r = (color >> 24) & 0xFF;
	uint32_t g = (color >> 16) & 0xFF;
	uint32_t b = (color >> 8) & 0xFF;
	uint32_t a = color & 0xFF;
	/* Pixman uses premultiplied 16-bit channels */
	pixman_color_t c;
	c.alpha = (uint16_t)(a * 257);
	c.red   = (uint16_t)((r * a * 257) / 255);
	c.green = (uint16_t)((g * a * 257) / 255);
	c.blue  = (uint16_t)((b * a * 257) / 255);
	return c;
}

static void fill_box(pixman_image_t *img, int x, int y, int w, int h, uint32_t color) {
	if (w <= 0 || h <= 0) {
		return;
	}
	pixman_color_t pc = u32_to_pixman(color);
	pixman_box32_t box = {
		.x1 = (int32_t)x,
		.y1 = (int32_t)y,
		.x2 = (int32_t)(x + w),
		.y2 = (int32_t)(y + h),
	};
	pixman_image_fill_boxes(PIXMAN_OP_SRC, img, &pc, 1, &box);
}

static void box_layout_to_output(struct slurp_box *box, struct slurp_output *output) {
	box->x -= output->logical_geometry.x;
	box->y -= output->logical_geometry.y;
}

/* Minimal 5x7 bitmap glyphs for digits 0-9 and 'x' */
static const uint8_t glyph_5x7[11][7] = {
	{0x0E,0x11,0x13,0x15,0x19,0x11,0x0E}, /* 0 */
	{0x04,0x0C,0x04,0x04,0x04,0x04,0x0E}, /* 1 */
	{0x0E,0x11,0x01,0x02,0x04,0x08,0x1F}, /* 2 */
	{0x1F,0x02,0x04,0x02,0x01,0x11,0x0E}, /* 3 */
	{0x02,0x06,0x0A,0x12,0x1F,0x02,0x02}, /* 4 */
	{0x1F,0x10,0x1E,0x01,0x01,0x11,0x0E}, /* 5 */
	{0x06,0x08,0x10,0x1E,0x11,0x11,0x0E}, /* 6 */
	{0x1F,0x01,0x02,0x04,0x08,0x08,0x08}, /* 7 */
	{0x0E,0x11,0x11,0x0E,0x11,0x11,0x0E}, /* 8 */
	{0x0E,0x11,0x11,0x0F,0x01,0x02,0x0C}, /* 9 */
	{0x00,0x00,0x11,0x0A,0x04,0x0A,0x11}, /* x */
};

static void draw_dims(pixman_image_t *img, int ox, int oy, int scale, const char *s, uint32_t color) {
	int px = ox;
	for (; *s; ++s) {
		int idx = (*s >= '0' && *s <= '9') ? (*s - '0') : (*s == 'x' ? 10 : -1);
		if (idx >= 0) {
			for (int r = 0; r < 7; ++r) {
				uint8_t bits = glyph_5x7[idx][r];
				for (int c = 0; c < 5; ++c) {
					if (bits & (1u << (4 - c))) {
						fill_box(img, px + c * scale, oy + r * scale, scale, scale, color);
					}
				}
			}
		}
		px += 6 * scale;
	}
}

void render(struct slurp_output *output) {
	struct slurp_state *state = output->state;
	struct pool_buffer *buffer = output->current_buffer;
	pixman_image_t *img = buffer->image;
	int scale = output->scale > 0 ? output->scale : 1;

	/* Clear full output buffer */
	fill_box(img, 0, 0, (int)buffer->width, (int)buffer->height, state->colors.background);

	/* Draw option boxes */
	struct slurp_box *choice_box;
	wl_list_for_each(choice_box, &state->boxes, link) {
		if (box_intersect(&output->logical_geometry, choice_box)) {
			struct slurp_box b = *choice_box;
			box_layout_to_output(&b, output);
			fill_box(img, b.x * scale, b.y * scale, b.width * scale, b.height * scale, state->colors.choice);
		}
	}

	struct slurp_seat *seat;
	wl_list_for_each(seat, &state->seats, link) {
		struct slurp_selection *current_selection = slurp_seat_current_selection(seat);
		if (!current_selection->has_selection) {
			continue;
		}
		if (!box_intersect(&output->logical_geometry, &current_selection->selection)) {
			continue;
		}
		struct slurp_box b = current_selection->selection;
		box_layout_to_output(&b, output);

		int sx = b.x * scale;
		int sy = b.y * scale;
		int sw = b.width * scale;
		int sh = b.height * scale;
		int bw = (int)state->border_weight * scale;
		if (bw < 1) bw = 1;

		fill_box(img, sx, sy, sw, sh, state->colors.selection);
		/* 4 border edges */
		fill_box(img, sx - bw, sy - bw, sw + 2 * bw, bw, state->colors.border);
		fill_box(img, sx - bw, sy + sh, sw + 2 * bw, bw, state->colors.border);
		fill_box(img, sx - bw, sy, bw, sh, state->colors.border);
		fill_box(img, sx + sw, sy, bw, sh, state->colors.border);

		if (state->display_dimensions) {
			char dimensions[24];
			snprintf(dimensions, sizeof(dimensions), "%ix%i", b.width, b.height);
			draw_dims(img, sx + sw + 10 * scale, sy + sh + 10 * scale, 2 * scale, dimensions, state->colors.border);
		}
	}
}
