#ifndef MANGA_CORE_H
#define MANGA_CORE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

int32_t manga_find_vertical_overlap(
    const uint8_t *prev_rgba,
    int32_t prev_w,
    int32_t prev_h,
    const uint8_t *curr_rgba,
    int32_t curr_w,
    int32_t curr_h,
    int32_t min_overlap,
    int32_t max_overlap,
    int32_t *out_confidence_milli
);

int32_t manga_build_stroke_mask(
    const uint8_t *rgba,
    int32_t img_w,
    int32_t img_h,
    int32_t crop_x,
    int32_t crop_y,
    int32_t crop_w,
    int32_t crop_h,
    int32_t hole_min_x,
    int32_t hole_max_x,
    int32_t hole_min_y,
    int32_t hole_max_y,
    uint8_t is_uniform_bubble,
    int32_t perim_avg_lum,
    const uint8_t *perim_rgb,
    int32_t perim_count,
    const uint8_t *ext_mask,
    int32_t ext_mask_len,
    int32_t dilate_radius,
    uint8_t *out_mask
);

void manga_feather_alpha(
    const uint8_t *mask,
    int32_t w,
    int32_t h,
    int32_t hole_min_x,
    int32_t hole_max_x,
    int32_t hole_min_y,
    int32_t hole_max_y,
    int32_t passes,
    float *out_alpha
);

void manga_diffusion_inpaint(
    uint8_t *rgba,
    int32_t img_w,
    int32_t img_h,
    int32_t box_x,
    int32_t box_y,
    int32_t box_w,
    int32_t box_h,
    const uint8_t *perim_rgb,
    int32_t perim_count,
    int32_t perim_avg_lum,
    const uint8_t *ext_mask,
    int32_t ext_mask_len,
    int32_t passes
);

int32_t manga_argmax_last_step(
    const float *logits,
    int32_t seq_len,
    int32_t vocab_size,
    const int64_t *prev_tokens,
    int32_t prev_len,
    int32_t no_repeat_ngram_size
);

int32_t manga_nms_boxes(
    const float *boxes_xyxy,
    const float *scores,
    int32_t count,
    float iou_threshold,
    int32_t *out_keep_indices,
    int32_t max_keep
);

int32_t manga_ocr_postprocess(
    const char *raw_utf8,
    char *out_buf,
    int32_t out_cap
);

int32_t manga_db_postprocess(
    const float *prob_map,
    int32_t map_w,
    int32_t map_h,
    float thresh,
    float box_thresh,
    float unclip_ratio,
    float *out_boxes_xyxy,
    int32_t max_boxes
);

int32_t manga_extract_seg_boxes(
    const float *seg_map,
    int32_t stride_y,
    int32_t stride_x,
    int32_t valid_w,
    int32_t valid_h,
    int32_t grid_size,
    float thresh,
    float *out_boxes_xyxy,
    int32_t max_boxes
);

void manga_adblock_free_string(char *ptr);
void manga_adblock_free_bytes(uint8_t *ptr, size_t len);
int32_t manga_adblock_init_from_lists(const char *combined_lists_utf8);
int32_t manga_adblock_load_dat(const uint8_t *data, size_t len);
uint8_t *manga_adblock_serialize_dat(size_t *out_len);
int32_t manga_adblock_check_request(
    const char *url,
    const char *source_url,
    const char *request_type
);
char *manga_adblock_url_cosmetic_resources(const char *url);
char *manga_adblock_hidden_class_id_selectors(
    const char *classes_json,
    const char *ids_json,
    const char *exceptions_json
);
char *manga_adblock_convert_to_content_blocking(
    const char *list_utf8,
    int32_t max_rules_per_chunk
);

#ifdef __cplusplus
}
#endif

#endif /* MANGA_CORE_H */
