use std::collections::HashSet;
use std::ffi::CStr;
use std::os::raw::c_char;
use std::slice;

/// Returns argmax token id from the last decoder step `logits[(seq_len - 1) * vocab_size ..]`,
/// enforcing `no_repeat_ngram_size` against `prev_tokens`.
#[no_mangle]
pub unsafe extern "C" fn manga_argmax_last_step(
    logits: *const f32,
    seq_len: i32,
    vocab_size: i32,
    prev_tokens: *const i64,
    prev_len: i32,
    no_repeat_ngram_size: i32,
) -> i32 {
    if logits.is_null() || seq_len <= 0 || vocab_size <= 0 {
        return 3; // [SEP]
    }
    let s = seq_len as usize;
    let v = vocab_size as usize;
    let total = match s.checked_mul(v) {
        Some(n) => n,
        None => return 3,
    };
    let all_logits = slice::from_raw_parts(logits, total);
    let last_step = &all_logits[(s - 1) * v..s * v];

    let mut banned: HashSet<i64> = HashSet::new();
    if no_repeat_ngram_size >= 2 && !prev_tokens.is_null() && prev_len > 0 {
        let prev = slice::from_raw_parts(prev_tokens, prev_len as usize);
        let n_minus_1 = (no_repeat_ngram_size - 1) as usize;
        if prev.len() >= n_minus_1 {
            let suffix = &prev[prev.len() - n_minus_1..];
            let limit = prev.len() - n_minus_1;
            for i in 0..limit {
                if &prev[i..i + n_minus_1] == suffix {
                    banned.insert(prev[i + n_minus_1]);
                }
            }
        }
    }

    let mut best_id: i32 = 3;
    let mut best_val = f32::NEG_INFINITY;
    for (idx, &val) in last_step.iter().enumerate() {
        if !val.is_finite() {
            continue;
        }
        if !banned.is_empty() && banned.contains(&(idx as i64)) {
            continue;
        }
        if val > best_val {
            best_val = val;
            best_id = idx as i32;
        }
    }
    best_id
}

#[inline]
fn box_iou(a: &[f32], b: &[f32]) -> f32 {
    let x1 = a[0].max(b[0]);
    let y1 = a[1].max(b[1]);
    let x2 = a[2].min(b[2]);
    let y2 = a[3].min(b[3]);
    let iw = (x2 - x1).max(0.0);
    let ih = (y2 - y1).max(0.0);
    let inter = iw * ih;
    if inter <= 0.0 {
        return 0.0;
    }
    let area_a = (a[2] - a[0]).max(0.0) * (a[3] - a[1]).max(0.0);
    let area_b = (b[2] - b[0]).max(0.0) * (b[3] - b[1]).max(0.0);
    let union = area_a + area_b - inter;
    if union > 0.0 {
        inter / union
    } else {
        0.0
    }
}

/// Greedy score-sorted NMS over `boxes_xyxy` (`[x1, y1, x2, y2]` x `count`).
/// Writes kept box indices into `out_keep_indices` and returns number of kept boxes.
#[no_mangle]
pub unsafe extern "C" fn manga_nms_boxes(
    boxes_xyxy: *const f32,
    scores: *const f32,
    count: i32,
    iou_threshold: f32,
    out_keep_indices: *mut i32,
    max_keep: i32,
) -> i32 {
    if boxes_xyxy.is_null()
        || scores.is_null()
        || out_keep_indices.is_null()
        || count <= 0
        || max_keep <= 0
    {
        return 0;
    }

    let n = count as usize;
    let boxes = slice::from_raw_parts(boxes_xyxy, n * 4);
    let score_slice = slice::from_raw_parts(scores, n);
    let out = slice::from_raw_parts_mut(out_keep_indices, max_keep as usize);

    let mut order: Vec<usize> = (0..n).collect();
    order.sort_by(|&a, &b| score_slice[b].total_cmp(&score_slice[a]));

    let mut kept: Vec<usize> = Vec::new();
    for idx in order {
        if kept.len() >= out.len() {
            break;
        }
        let cand_box = &boxes[idx * 4..idx * 4 + 4];
        let mut overlaps = false;
        for &k in &kept {
            let k_box = &boxes[k * 4..k * 4 + 4];
            if box_iou(k_box, cand_box) > iou_threshold {
                overlaps = true;
                break;
            }
        }
        if !overlaps {
            out[kept.len()] = idx as i32;
            kept.push(idx);
        }
    }

    kept.len() as i32
}

/// Post-processes raw manga-ocr WordPiece decoded UTF-8 text:
/// removes spaces/newlines/WordPiece `##`/special tokens, collapses dot runs to `…`,
/// converts key ASCII punctuation (`!`, `?`, `(`, `)`) to fullwidth Japanese equivalents,
/// strips control characters, writes null-terminated UTF-8 to `out_buf`, and returns byte length.
#[no_mangle]
pub unsafe extern "C" fn manga_ocr_postprocess(
    raw_utf8: *const c_char,
    out_buf: *mut c_char,
    out_cap: i32,
) -> i32 {
    if out_buf.is_null() || out_cap <= 0 {
        return 0;
    }
    let cap = out_cap as usize;
    let out_bytes = slice::from_raw_parts_mut(out_buf as *mut u8, cap);
    out_bytes[0] = 0;

    if raw_utf8.is_null() {
        return 0;
    }

    let raw = match CStr::from_ptr(raw_utf8).to_str() {
        Ok(s) => s,
        Err(_) => return 0,
    };

    let cleaned_tokens = raw
        .replace("[PAD]", "")
        .replace("[CLS]", "")
        .replace("[SEP]", "")
        .replace("[MASK]", "")
        .replace("[UNK]", "")
        .replace("##", "");

    let mut collapsed = String::with_capacity(cleaned_tokens.len());
    let chars: Vec<char> = cleaned_tokens.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        let ch = chars[i];
        if ch.is_control() || ch.is_whitespace() || ch == '\u{3000}' {
            i += 1;
            continue;
        }
        // Collapse 2+ consecutive dots / middle dots / ellipses cleanly
        if ch == '.' || ch == '．' || ch == '・' || ch == '…' {
            let mut j = i;
            let mut dot_count = 0usize;
            while j < chars.len()
                && (chars[j] == '.' || chars[j] == '．' || chars[j] == '・' || chars[j] == '…')
            {
                if chars[j] == '…' {
                    dot_count += 3;
                } else {
                    dot_count += 1;
                }
                j += 1;
            }
            if dot_count >= 2 || ch == '…' {
                let ellipses = (dot_count / 3).max(1);
                for _ in 0..ellipses {
                    collapsed.push('…');
                }
            } else {
                collapsed.push(ch);
            }
            i = j;
            continue;
        }
        let mapped = match ch {
            '!' => '！',
            '?' => '？',
            '(' => '（',
            ')' => '）',
            _ => ch,
        };
        collapsed.push(mapped);
        i += 1;
    }

    let src = collapsed.as_bytes();
    let max_copy = cap - 1;
    let mut write_len = src.len().min(max_copy);
    while write_len > 0 && !collapsed.is_char_boundary(write_len) {
        write_len -= 1;
    }
    out_bytes[..write_len].copy_from_slice(&src[..write_len]);
    out_bytes[write_len] = 0;
    write_len as i32
}

/// DBNet connected-component post-processing over a probability map `[map_h x map_w]`.
/// Writes `[x1, y1, x2, y2]` coordinates in map pixel space into `out_boxes_xyxy`
/// and returns the number of detected boxes.
#[no_mangle]
pub unsafe extern "C" fn manga_db_postprocess(
    prob_map: *const f32,
    map_w: i32,
    map_h: i32,
    thresh: f32,
    box_thresh: f32,
    unclip_ratio: f32,
    out_boxes_xyxy: *mut f32,
    max_boxes: i32,
) -> i32 {
    if prob_map.is_null() || out_boxes_xyxy.is_null() || map_w <= 0 || map_h <= 0 || max_boxes <= 0 {
        return 0;
    }
    let w = map_w as usize;
    let h = map_h as usize;
    let total = match w.checked_mul(h) {
        Some(n) => n,
        None => return 0,
    };
    let probs = slice::from_raw_parts(prob_map, total);
    let cap = max_boxes as usize;
    let out = slice::from_raw_parts_mut(out_boxes_xyxy, cap * 4);

    let mut visited = vec![false; total];
    let mut queue: Vec<usize> = Vec::with_capacity(512);

    struct CompBox {
        x1: f32,
        y1: f32,
        x2: f32,
        y2: f32,
        score: f32,
    }
    let mut found: Vec<CompBox> = Vec::new();
    let dirs: [(isize, isize); 4] = [(-1, 0), (1, 0), (0, -1), (0, 1)];

    for sy in 0..h {
        let row_off = sy * w;
        for sx in 0..w {
            let start = row_off + sx;
            if visited[start] || probs[start] < thresh {
                continue;
            }
            visited[start] = true;
            queue.clear();
            queue.push(start);

            let mut head = 0usize;
            let mut min_x = sx;
            let mut max_x = sx;
            let mut min_y = sy;
            let mut max_y = sy;
            let mut prob_sum = 0.0f32;

            while head < queue.len() {
                let idx = queue[head];
                head += 1;
                let cy = idx / w;
                let cx = idx % w;
                min_x = min_x.min(cx);
                max_x = max_x.max(cx);
                min_y = min_y.min(cy);
                max_y = max_y.max(cy);
                prob_sum += probs[idx];

                for (dx, dy) in dirs {
                    let nx = cx as isize + dx;
                    let ny = cy as isize + dy;
                    if nx < 0 || ny < 0 || nx >= w as isize || ny >= h as isize {
                        continue;
                    }
                    let n_idx = (ny as usize) * w + (nx as usize);
                    if !visited[n_idx] && probs[n_idx] >= thresh {
                        visited[n_idx] = true;
                        queue.push(n_idx);
                    }
                }
            }

            let pix_count = queue.len();
            if pix_count < 6 {
                continue;
            }
            let mean_prob = prob_sum / (pix_count as f32);
            if mean_prob < box_thresh {
                continue;
            }

            let bw = (max_x - min_x + 1) as f32;
            let bh = (max_y - min_y + 1) as f32;
            let area = bw * bh;
            let perimeter = 2.0 * (bw + bh);
            let dist = if perimeter > 0.0 {
                (area * unclip_ratio) / perimeter
            } else {
                0.0
            };

            let x1 = (min_x as f32 - dist).max(0.0);
            let y1 = (min_y as f32 - dist).max(0.0);
            let x2 = ((max_x + 1) as f32 + dist).min(w as f32);
            let y2 = ((max_y + 1) as f32 + dist).min(h as f32);
            if (x2 - x1) < 4.0 || (y2 - y1) < 4.0 {
                continue;
            }

            found.push(CompBox {
                x1,
                y1,
                x2,
                y2,
                score: mean_prob,
            });
        }
    }

    if found.len() > cap {
        found.sort_by(|a, b| b.score.total_cmp(&a.score));
        found.truncate(cap);
    }
    found.sort_by(|a, b| a.y1.total_cmp(&b.y1).then_with(|| a.x1.total_cmp(&b.x1)));

    for (i, b) in found.iter().enumerate() {
        out[i * 4] = b.x1;
        out[i * 4 + 1] = b.y1;
        out[i * 4 + 2] = b.x2;
        out[i * 4 + 3] = b.y2;
    }
    found.len() as i32
}

/// High-resolution connected-component box extraction over a segmentation map (`seg_map`),
/// binning onto a `grid_size x grid_size` occupancy grid (e.g., 256x256) and returning
/// `[x1, y1, x2, y2]` coordinates in `[valid_w x valid_h]` pixel space.
#[no_mangle]
pub unsafe extern "C" fn manga_extract_seg_boxes(
    seg_map: *const f32,
    stride_y: i32,
    stride_x: i32,
    valid_w: i32,
    valid_h: i32,
    grid_size: i32,
    thresh: f32,
    out_boxes_xyxy: *mut f32,
    max_boxes: i32,
) -> i32 {
    if seg_map.is_null()
        || out_boxes_xyxy.is_null()
        || valid_w <= 0
        || valid_h <= 0
        || stride_y < valid_w
        || stride_x <= 0
        || grid_size <= 0
        || max_boxes <= 0
    {
        return 0;
    }

    let vw = valid_w as usize;
    let vh = valid_h as usize;
    let sy_stride = stride_y as usize;
    let sx_stride = stride_x as usize;
    let total_src = match vh.checked_mul(sy_stride) {
        Some(n) => n,
        None => return 0,
    };
    let seg = slice::from_raw_parts(seg_map, total_src);

    let g = (grid_size as usize).min(vw.max(vh)).max(1);
    let mut grid = vec![false; g * g];

    for gy in 0..g {
        let y0 = (gy * vh) / g;
        let y1 = (((gy + 1) * vh) / g).max(y0 + 1).min(vh);
        for gx in 0..g {
            let x0 = (gx * vw) / g;
            let x1 = (((gx + 1) * vw) / g).max(x0 + 1).min(vw);
            let mut active = false;
            'cell: for y in y0..y1 {
                let row = y * sy_stride;
                for x in x0..x1 {
                    if seg[row + x * sx_stride] >= thresh {
                        active = true;
                        break 'cell;
                    }
                }
            }
            grid[gy * g + gx] = active;
        }
    }

    let mut visited = vec![false; g * g];
    let mut queue: Vec<(usize, usize)> = Vec::with_capacity(256);
    let cap = max_boxes as usize;
    let out = slice::from_raw_parts_mut(out_boxes_xyxy, cap * 4);
    let mut boxes: Vec<[f32; 4]> = Vec::new();

    for gy in 0..g {
        for gx in 0..g {
            let start = gy * g + gx;
            if !grid[start] || visited[start] {
                continue;
            }
            visited[start] = true;
            queue.clear();
            queue.push((gx, gy));
            let mut head = 0usize;
            let mut min_gx = gx;
            let mut max_gx = gx;
            let mut min_gy = gy;
            let mut max_gy = gy;

            while head < queue.len() {
                let (cx, cy) = queue[head];
                head += 1;
                min_gx = min_gx.min(cx);
                max_gx = max_gx.max(cx);
                min_gy = min_gy.min(cy);
                max_gy = max_gy.max(cy);

                for dy in -1isize..=1isize {
                    for dx in -1isize..=1isize {
                        let nx = cx as isize + dx;
                        let ny = cy as isize + dy;
                        if nx < 0 || ny < 0 || nx >= g as isize || ny >= g as isize {
                            continue;
                        }
                        let n_idx = (ny as usize) * g + (nx as usize);
                        if grid[n_idx] && !visited[n_idx] {
                            visited[n_idx] = true;
                            queue.push((nx as usize, ny as usize));
                        }
                    }
                }
            }

            let x1 = ((min_gx * vw) as f32) / (g as f32);
            let y1 = ((min_gy * vh) as f32) / (g as f32);
            let x2 = (((max_gx + 1) * vw) as f32) / (g as f32);
            let y2 = (((max_gy + 1) * vh) as f32) / (g as f32);
            if (x2 - x1) >= 4.0 && (y2 - y1) >= 4.0 {
                boxes.push([x1, y1, x2, y2]);
                if boxes.len() >= cap {
                    break;
                }
            }
        }
        if boxes.len() >= cap {
            break;
        }
    }

    for (i, b) in boxes.iter().enumerate() {
        out[i * 4] = b[0];
        out[i * 4 + 1] = b[1];
        out[i * 4 + 2] = b[2];
        out[i * 4 + 3] = b[3];
    }
    boxes.len() as i32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn argmax_respects_no_repeat_ngram() {
        // Suppose seq_len=1 view over 5 tokens, prev_tokens = [2, 10, 11, 10]
        // 3-gram prefix at tail is (prev_len >= 2): [11, 10]. Earlier [11, 10] was followed by... let's test [2, 10, 11, 2, 10]
        let prev = [2i64, 10, 11, 2, 10];
        // Wait: tail 2-gram is [2, 10]; earlier [2, 10] is followed by 11! So token 11 MUST be banned when no_repeat_ngram_size == 3.
        let mut logits = vec![0.0f32; 20];
        logits[11] = 10.0; // banned
        logits[12] = 7.5;  // highest legal token

        let picked = unsafe {
            manga_argmax_last_step(
                logits.as_ptr(),
                1,
                20,
                prev.as_ptr(),
                prev.len() as i32,
                3,
            )
        };
        assert_eq!(picked, 12);
    }

    #[test]
    fn nms_keeps_highest_scoring_non_overlapping() {
        let boxes = [
            10.0f32, 10.0, 50.0, 50.0, // idx 0, high score
            12.0, 12.0, 48.0, 48.0,    // idx 1, overlaps idx 0 heavily
            100.0, 100.0, 140.0, 140.0 // idx 2, disjoint
        ];
        let scores = [0.95f32, 0.85, 0.60];
        let mut keep = [-1i32; 3];
        let count = unsafe {
            manga_nms_boxes(
                boxes.as_ptr(),
                scores.as_ptr(),
                3,
                0.5,
                keep.as_mut_ptr(),
                3,
            )
        };
        assert_eq!(count, 2);
        assert_eq!(&keep[..2], &[0, 2]);
    }

    #[test]
    fn ocr_postprocess_cleans_japanese_tokens_and_dots() {
        let raw = CString::new("[CLS] 大 ##丈夫 か...!? [SEP]").unwrap();
        let mut buf = [0i8; 256];
        let len = unsafe { manga_ocr_postprocess(raw.as_ptr(), buf.as_mut_ptr(), 256) };
        assert!(len > 0);
        let out = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
        assert_eq!(out, "大丈夫か…！？");
    }

    #[test]
    fn db_postprocess_detects_unclipped_lines_and_filters_weak_noise() {
        let w = 100usize;
        let h = 100usize;
        let mut prob = vec![0.0f32; w * h];
        // Line 1: strong text line (score 0.90)
        for y in 15..25 {
            for x in 10..70 {
                prob[y * w + x] = 0.90;
            }
        }
        // Line 2: weak noise (score 0.35 < box_thresh 0.48)
        for y in 60..70 {
            for x in 10..50 {
                prob[y * w + x] = 0.35;
            }
        }
        let mut out = [0.0f32; 16 * 4];
        let count = unsafe {
            manga_db_postprocess(
                prob.as_ptr(),
                w as i32,
                h as i32,
                0.30,
                0.48,
                1.55,
                out.as_mut_ptr(),
                16,
            )
        };
        assert_eq!(count, 1);
        // Should be expanded beyond [10, 15, 70, 25]
        assert!(out[0] < 10.0);
        assert!(out[1] < 15.0);
        assert!(out[2] > 70.0);
        assert!(out[3] > 25.0);
    }

    #[test]
    fn extract_seg_boxes_separates_adjacent_blocks_at_256_grid() {
        let w = 512usize;
        let h = 512usize;
        let mut seg = vec![0.0f32; w * h];
        // Block A at x=40..90, Block B at x=104..160 (14px gap -> separated at 256 grid!)
        for y in 50..120 {
            for x in 40..90 {
                seg[y * w + x] = 0.85;
            }
            for x in 104..160 {
                seg[y * w + x] = 0.85;
            }
        }
        let mut out = [0.0f32; 16 * 4];
        let count = unsafe {
            manga_extract_seg_boxes(
                seg.as_ptr(),
                w as i32,
                1,
                w as i32,
                h as i32,
                256,
                0.28,
                out.as_mut_ptr(),
                16,
            )
        };
        assert_eq!(count, 2);
    }
}
