use std::slice;

/// Finds vertical pixel overlap between the bottom of `prev_rgba` and top of `curr_rgba`
/// using coarse step-4 SAD search with edge-margin exclusion followed by 1px fine refinement.
///
/// Sets `*out_confidence_milli` (0..1000). Solid/blank bands report low confidence (< 400)
/// so callers can rely on geometric scroll offset instead of false-matching blank gutters.
#[no_mangle]
pub unsafe extern "C" fn manga_find_vertical_overlap(
    prev_rgba: *const u8,
    prev_w: i32,
    prev_h: i32,
    curr_rgba: *const u8,
    curr_w: i32,
    curr_h: i32,
    min_overlap: i32,
    max_overlap: i32,
    out_confidence_milli: *mut i32,
) -> i32 {
    if !out_confidence_milli.is_null() {
        *out_confidence_milli = 0;
    }
    if prev_rgba.is_null()
        || curr_rgba.is_null()
        || prev_w <= 4
        || prev_h <= 4
        || curr_w <= 4
        || curr_h <= 4
    {
        return 0;
    }

    let pw = prev_w as usize;
    let ph = prev_h as usize;
    let cw = curr_w as usize;
    let ch = curr_h as usize;

    let prev_len = match pw.checked_mul(ph).and_then(|v| v.checked_mul(4)) {
        Some(n) => n,
        None => return 0,
    };
    let curr_len = match cw.checked_mul(ch).and_then(|v| v.checked_mul(4)) {
        Some(n) => n,
        None => return 0,
    };

    let prev = slice::from_raw_parts(prev_rgba, prev_len);
    let curr = slice::from_raw_parts(curr_rgba, curr_len);

    let max_possible = ph.min(ch);
    let lo = (min_overlap.max(1) as usize).min(max_possible);
    let hi = (max_overlap.max(1) as usize).min(max_possible);
    if lo > hi {
        return lo as i32;
    }

    // Skip outer 4% horizontal margins (scrollbars / page edges) and sample every 3rd column.
    let margin = ((pw * 4) / 100).max(1);
    let x_start = margin.min(pw - 1);
    let x_end = (pw.saturating_sub(margin)).max(x_start + 1);
    let col_step = 3usize;

    let eval_overlap = |ov: usize, row_step: usize| -> (f64, usize) {
        let prev_top = ph - ov;
        let mut total_sad: u64 = 0;
        let mut sample_count: usize = 0;
        let mut r = 0usize;
        while r < ov {
            let py = prev_top + r;
            let p_row = py * pw * 4;
            let c_row = r * cw * 4;
            let mut px = x_start;
            while px < x_end {
                let cx = if pw == cw { px } else { (px * cw) / pw };
                let p_idx = p_row + px * 4;
                let c_idx = c_row + cx * 4;
                let dr = prev[p_idx].abs_diff(curr[c_idx]) as u64;
                let dg = prev[p_idx + 1].abs_diff(curr[c_idx + 1]) as u64;
                let db = prev[p_idx + 2].abs_diff(curr[c_idx + 2]) as u64;
                total_sad += dr + dg + db;
                sample_count += 1;
                px += col_step;
            }
            r += row_step;
        }
        if sample_count == 0 {
            return (f64::MAX, 0);
        }
        let mean_sad = (total_sad as f64) / ((sample_count * 3) as f64);
        (mean_sad, sample_count)
    };

    // Coarse step-4 pass
    let mut best_coarse_ov = lo;
    let mut best_coarse_sad = f64::MAX;
    let mut ov = lo;
    while ov <= hi {
        let r_step = if ov > 240 { 3 } else if ov > 100 { 2 } else { 1 };
        let (sad, _) = eval_overlap(ov, r_step);
        if sad < best_coarse_sad {
            best_coarse_sad = sad;
            best_coarse_ov = ov;
        }
        ov += 4;
    }
    if best_coarse_ov != hi {
        let r_step = if hi > 240 { 3 } else if hi > 100 { 2 } else { 1 };
        let (sad, _) = eval_overlap(hi, r_step);
        if sad < best_coarse_sad {
            best_coarse_ov = hi;
        }
    }

    // Fine 1px refinement around best coarse candidate (±6px)
    let fine_lo = best_coarse_ov.saturating_sub(6).max(lo);
    let fine_hi = (best_coarse_ov + 6).min(hi);
    let mut best_ov = best_coarse_ov;
    let mut best_sad = f64::MAX;

    for cand in fine_lo..=fine_hi {
        let r_step = if cand > 420 { 2 } else { 1 };
        let (sad, _) = eval_overlap(cand, r_step);
        if sad < best_sad {
            best_sad = sad;
            best_ov = cand;
        }
    }

    // Measure contrast/detail variance inside the matched band so blank solid gutters
    // do not yield a spurious high-confidence overlap.
    let mut lum_sum: i64 = 0;
    let mut lum_sq_sum: i64 = 0;
    let mut lum_n: i64 = 0;
    let check_step = if best_ov > 240 { 3 } else { 2 };
    let mut r = 0usize;
    while r < best_ov {
        let c_row = r * cw * 4;
        let mut px = x_start;
        while px < x_end {
            let cx = if pw == cw { px } else { (px * cw) / pw };
            let c_idx = c_row + cx * 4;
            let lum = (299 * curr[c_idx] as i64
                + 587 * curr[c_idx + 1] as i64
                + 114 * curr[c_idx + 2] as i64)
                / 1000;
            lum_sum += lum;
            lum_sq_sum += lum * lum;
            lum_n += 1;
            px += col_step * 2;
        }
        r += check_step;
    }

    let is_flat_band = if lum_n > 8 {
        let mean = (lum_sum as f64) / (lum_n as f64);
        let var = (lum_sq_sum as f64) / (lum_n as f64) - mean * mean;
        var < 12.0
    } else {
        true
    };

    if !out_confidence_milli.is_null() {
        let conf = if is_flat_band {
            180
        } else {
            let score = (1.0 - (best_sad / 38.0)).clamp(0.0, 1.0);
            (score * 1000.0).round() as i32
        };
        *out_confidence_milli = conf;
    }

    best_ov as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_strip(w: usize, h: usize) -> Vec<u8> {
        let mut buf = vec![255u8; w * h * 4];
        for y in 0..h {
            for x in 0..w {
                let idx = (y * w + x) * 4;
                // Distinct comic-like texture per row & diagonal pattern
                let r = ((x * 7 + y * 13) % 240) as u8;
                let g = ((x * 3 + y * 19 + (y / 8) * 31) % 240) as u8;
                let b = ((x * 11 + y * 5) % 240) as u8;
                buf[idx] = r;
                buf[idx + 1] = g;
                buf[idx + 2] = b;
                buf[idx + 3] = 255;
            }
        }
        buf
    }

    #[test]
    fn finds_exact_vertical_overlap_with_minor_noise() {
        let w = 160usize;
        let full_h = 300usize;
        let full = make_strip(w, full_h);

        let frame_h = 160usize;
        let true_overlap = 57usize;
        let second_start = frame_h - true_overlap;

        let prev = full[0..frame_h * w * 4].to_vec();
        let mut curr = full[second_start * w * 4..(second_start + frame_h) * w * 4].to_vec();
        // Inject tiny +/-1 compression noise
        for i in (0..curr.len()).step_by(17) {
            curr[i] = curr[i].saturating_add(1);
        }

        let mut conf = 0;
        let ov = unsafe {
            manga_find_vertical_overlap(
                prev.as_ptr(),
                w as i32,
                frame_h as i32,
                curr.as_ptr(),
                w as i32,
                frame_h as i32,
                30,
                95,
                &mut conf,
            )
        };
        assert_eq!(ov, true_overlap as i32);
        assert!(conf > 900, "expected high confidence, got {conf}");
    }

    #[test]
    fn reports_low_confidence_on_solid_white_gutter() {
        let w = 120usize;
        let h = 100usize;
        let solid = vec![255u8; w * h * 4];
        let mut conf = 999;
        let _ov = unsafe {
            manga_find_vertical_overlap(
                solid.as_ptr(),
                w as i32,
                h as i32,
                solid.as_ptr(),
                w as i32,
                h as i32,
                20,
                60,
                &mut conf,
            )
        };
        assert!(conf < 400, "solid white must report low confidence, got {conf}");
    }
}
