use std::slice;

#[inline]
fn separable_dilate_bool(src: &[bool], w: usize, h: usize, y0: usize, y1: usize, x0: usize, x1: usize, radius: usize) -> Vec<bool> {
    if radius == 0 {
        return src.to_vec();
    }
    let mut horiz = vec![false; w * h];
    for y in y0..=y1 {
        let row = y * w;
        let rx0 = x0.saturating_sub(radius);
        let rx1 = (x1 + radius).min(w - 1);
        for x in rx0..=rx1 {
            let sx0 = x.saturating_sub(radius).max(x0);
            let sx1 = (x + radius).min(x1);
            let mut active = false;
            for sx in sx0..=sx1 {
                if src[row + sx] {
                    active = true;
                    break;
                }
            }
            horiz[row + x] = active;
        }
    }

    let mut out = vec![false; w * h];
    let ry0 = y0.saturating_sub(radius);
    let ry1 = (y1 + radius).min(h - 1);
    let rx0 = x0.saturating_sub(radius);
    let rx1 = (x1 + radius).min(w - 1);
    for y in ry0..=ry1 {
        let sy0 = y.saturating_sub(radius).max(y0);
        let sy1 = (y + radius).min(y1);
        for x in rx0..=rx1 {
            let mut active = false;
            for sy in sy0..=sy1 {
                if horiz[sy * w + x] {
                    active = true;
                    break;
                }
            }
            out[y * w + x] = active;
        }
    }
    out
}

#[inline]
fn is_stroke_pixel(
    r: i32,
    g: i32,
    b: i32,
    perim_avg_lum: i32,
    perim_samples: &[[u8; 3]],
) -> bool {
    let mut min_dist = 999i32;
    for s in perim_samples {
        let d = (r - s[0] as i32).abs() + (g - s[1] as i32).abs() + (b - s[2] as i32).abs();
        if d < min_dist {
            min_dist = d;
            if d < 18 {
                break;
            }
        }
    }
    let lum = (299 * r + 587 * g + 114 * b) / 1000;
    let is_foreign = min_dist > 52;
    let is_white_text = perim_avg_lum < 150 && lum > 226;
    let is_dark_text = perim_avg_lum > 165 && lum < 75;
    is_foreign || is_white_text || is_dark_text
}

/// Builds a binary erase mask (`0` or `1`) inside a cropped region `[crop_w x crop_h]`,
/// returning the total count of masked pixels.
#[no_mangle]
pub unsafe extern "C" fn manga_build_stroke_mask(
    rgba: *const u8,
    img_w: i32,
    img_h: i32,
    crop_x: i32,
    crop_y: i32,
    crop_w: i32,
    crop_h: i32,
    hole_min_x: i32,
    hole_max_x: i32,
    hole_min_y: i32,
    hole_max_y: i32,
    is_uniform_bubble: u8,
    perim_avg_lum: i32,
    perim_rgb: *const u8,
    perim_count: i32,
    ext_mask: *const u8,
    ext_mask_len: i32,
    dilate_radius: i32,
    out_mask: *mut u8,
) -> i32 {
    if rgba.is_null()
        || out_mask.is_null()
        || img_w <= 0
        || img_h <= 0
        || crop_w <= 0
        || crop_h <= 0
    {
        return 0;
    }

    let iw = img_w as usize;
    let ih = img_h as usize;
    let cw = crop_w as usize;
    let ch = crop_h as usize;
    let rgba_len = match iw.checked_mul(ih).and_then(|v| v.checked_mul(4)) {
        Some(n) => n,
        None => return 0,
    };
    let mask_len = match cw.checked_mul(ch) {
        Some(n) => n,
        None => return 0,
    };

    let buf = slice::from_raw_parts(rgba, rgba_len);
    let out = slice::from_raw_parts_mut(out_mask, mask_len);
    out.fill(0);

    let cx0 = crop_x.max(0) as usize;
    let cy0 = crop_y.max(0) as usize;
    let x0 = (hole_min_x.max(0) as usize).min(cw - 1);
    let x1 = (hole_max_x.max(0) as usize).min(cw - 1);
    let y0 = (hole_min_y.max(0) as usize).min(ch - 1);
    let y1 = (hole_max_y.max(0) as usize).min(ch - 1);
    if x0 > x1 || y0 > y1 {
        return 0;
    }

    if is_uniform_bubble != 0 {
        let mut count = 0i32;
        for ly in y0..=y1 {
            let gy = cy0 + ly;
            if gy >= ih {
                continue;
            }
            for lx in x0..=x1 {
                let gx = cx0 + lx;
                if gx >= iw {
                    continue;
                }
                let idx = (gy * iw + gx) * 4;
                let lum = (299 * buf[idx] as i32
                    + 587 * buf[idx + 1] as i32
                    + 114 * buf[idx + 2] as i32)
                    / 1000;
                if perim_avg_lum > 180
                    && lum < 55
                    && (lx <= x0 + 2 || lx >= x1.saturating_sub(2) || ly <= y0 + 2 || ly >= y1.saturating_sub(2))
                {
                    continue;
                }
                out[ly * cw + lx] = 1;
                count += 1;
            }
        }
        return count;
    }

    let perim_samples: Vec<[u8; 3]> = if !perim_rgb.is_null() && perim_count > 0 {
        slice::from_raw_parts(perim_rgb, (perim_count as usize) * 3)
            .chunks_exact(3)
            .map(|c| [c[0], c[1], c[2]])
            .collect()
    } else {
        Vec::new()
    };

    let has_ext = !ext_mask.is_null() && (ext_mask_len as usize) == iw * ih;
    let ext = if has_ext {
        Some(slice::from_raw_parts(ext_mask, iw * ih))
    } else {
        None
    };

    let mut raw = vec![false; mask_len];
    let mut ext_hits = 0usize;
    if let Some(ext_slice) = ext {
        for ly in y0..=y1 {
            let gy = cy0 + ly;
            if gy >= ih {
                continue;
            }
            for lx in x0..=x1 {
                let gx = cx0 + lx;
                if gx >= iw {
                    continue;
                }
                if ext_slice[gy * iw + gx] > 0 {
                    raw[ly * cw + lx] = true;
                    ext_hits += 1;
                }
            }
        }
    }

    if ext_hits < 8 {
        for ly in y0..=y1 {
            let gy = cy0 + ly;
            if gy >= ih {
                continue;
            }
            for lx in x0..=x1 {
                let gx = cx0 + lx;
                if gx >= iw {
                    continue;
                }
                let idx = (gy * iw + gx) * 4;
                if is_stroke_pixel(
                    buf[idx] as i32,
                    buf[idx + 1] as i32,
                    buf[idx + 2] as i32,
                    perim_avg_lum,
                    &perim_samples,
                ) {
                    raw[ly * cw + lx] = true;
                }
            }
        }
    }

    let r = dilate_radius.max(0) as usize;
    let iy0 = y0.max(1);
    let iy1 = y1.min(ch.saturating_sub(2));
    let ix0 = x0.max(1);
    let ix1 = x1.min(cw.saturating_sub(2));

    let dilated = if ix0 <= ix1 && iy0 <= iy1 {
        separable_dilate_bool(&raw, cw, ch, iy0, iy1, ix0, ix1, r)
    } else {
        raw
    };

    let mut count = 0i32;
    for (dst, &flag) in out.iter_mut().zip(dilated.iter()) {
        if flag {
            *dst = 1;
            count += 1;
        }
    }
    count
}

/// Computes feathered alpha blending weights `[0.0 .. 1.0]` around masked regions.
#[no_mangle]
pub unsafe extern "C" fn manga_feather_alpha(
    mask: *const u8,
    w: i32,
    h: i32,
    hole_min_x: i32,
    hole_max_x: i32,
    hole_min_y: i32,
    hole_max_y: i32,
    passes: i32,
    out_alpha: *mut f32,
) {
    if mask.is_null() || out_alpha.is_null() || w <= 2 || h <= 2 {
        return;
    }
    let uw = w as usize;
    let uh = h as usize;
    let total = match uw.checked_mul(uh) {
        Some(n) => n,
        None => return,
    };

    let m = slice::from_raw_parts(mask, total);
    let alpha = slice::from_raw_parts_mut(out_alpha, total);

    for i in 0..total {
        alpha[i] = if m[i] != 0 { 1.0 } else { 0.0 };
    }

    let y0 = (hole_min_y - 2).max(1) as usize;
    let y1 = (hole_max_y + 2).min(h - 2).max(1) as usize;
    let x0 = (hole_min_x - 2).max(1) as usize;
    let x1 = (hole_max_x + 2).min(w - 2).max(1) as usize;
    if x0 > x1 || y0 > y1 {
        return;
    }

    let mut temp = alpha.to_vec();
    let iters = passes.max(0) as usize;
    for _ in 0..iters {
        for ly in y0..=y1 {
            for lx in x0..=x1 {
                let idx = ly * uw + lx;
                if m[idx] != 0 {
                    temp[idx] = 1.0;
                    continue;
                }
                let mut sum = 0.0f32;
                for dy in -1isize..=1isize {
                    let ny = (ly as isize + dy) as usize;
                    for dx in -1isize..=1isize {
                        let nx = (lx as isize + dx) as usize;
                        sum += alpha[ny * uw + nx];
                    }
                }
                temp[idx] = sum / 9.0;
            }
        }
        alpha.copy_from_slice(&temp);
    }
}

/// Removes text strokes inside `box` using stroke masking + 4-way cardinal raycast init
/// + multi-pass SOR harmonic diffusion, leaving unmasked artwork pixels untouched.
#[no_mangle]
pub unsafe extern "C" fn manga_diffusion_inpaint(
    rgba: *mut u8,
    img_w: i32,
    img_h: i32,
    box_x: i32,
    box_y: i32,
    box_w: i32,
    box_h: i32,
    perim_rgb: *const u8,
    perim_count: i32,
    perim_avg_lum: i32,
    ext_mask: *const u8,
    ext_mask_len: i32,
    passes: i32,
) {
    if rgba.is_null() || img_w <= 4 || img_h <= 4 || box_w <= 0 || box_h <= 0 {
        return;
    }

    let iw = img_w as usize;
    let ih = img_h as usize;
    let rgba_len = match iw.checked_mul(ih).and_then(|v| v.checked_mul(4)) {
        Some(n) => n,
        None => return,
    };
    let buf = slice::from_raw_parts_mut(rgba, rgba_len);

    let pad = 4i32;
    let min_x = (box_x - pad).max(0) as usize;
    let max_x = (box_x + box_w + pad).min(img_w - 1).max(0) as usize;
    let min_y = (box_y - pad).max(0) as usize;
    let max_y = (box_y + box_h + pad).min(img_h - 1).max(0) as usize;

    let patch_w = max_x.saturating_sub(min_x) + 1;
    let patch_h = max_y.saturating_sub(min_y) + 1;
    if patch_w <= 4 || patch_h <= 4 {
        return;
    }

    let perim_samples: Vec<[u8; 3]> = if !perim_rgb.is_null() && perim_count > 0 {
        slice::from_raw_parts(perim_rgb, (perim_count as usize) * 3)
            .chunks_exact(3)
            .map(|c| [c[0], c[1], c[2]])
            .collect()
    } else {
        Vec::new()
    };

    let has_ext = !ext_mask.is_null() && (ext_mask_len as usize) == iw * ih;
    let ext = if has_ext {
        Some(slice::from_raw_parts(ext_mask, iw * ih))
    } else {
        None
    };

    let n_pix = patch_w * patch_h;
    let mut mask = vec![false; n_pix];
    let mut r_arr = vec![0.0f32; n_pix];
    let mut g_arr = vec![0.0f32; n_pix];
    let mut b_arr = vec![0.0f32; n_pix];

    for py in 0..patch_h {
        let gy = min_y + py;
        for px in 0..patch_w {
            let gx = min_x + px;
            let b_idx = (gy * iw + gx) * 4;
            let p_idx = py * patch_w + px;

            let r = buf[b_idx] as i32;
            let g = buf[b_idx + 1] as i32;
            let b = buf[b_idx + 2] as i32;
            r_arr[p_idx] = r as f32;
            g_arr[p_idx] = g as f32;
            b_arr[p_idx] = b as f32;

            // Keep 2px outer border unmasked as diffusion anchor
            if px < 2 || px >= patch_w - 2 || py < 2 || py >= patch_h - 2 {
                continue;
            }

            if let Some(ext_slice) = ext {
                if ext_slice[gy * iw + gx] > 0 {
                    mask[p_idx] = true;
                    continue;
                }
            }

            let mut min_perim_dist = 999i32;
            for s in &perim_samples {
                let d = (r - s[0] as i32).abs() + (g - s[1] as i32).abs() + (b - s[2] as i32).abs();
                if d < min_perim_dist {
                    min_perim_dist = d;
                    if d < 18 {
                        break;
                    }
                }
            }

            let lum = (299 * r + 587 * g + 114 * b) / 1000;
            let is_foreign = min_perim_dist > 52;
            let is_white_text = perim_avg_lum < 150 && lum > 228;
            let is_dark_text = perim_avg_lum > 165 && lum < 75;
            if is_foreign || is_white_text || is_dark_text {
                mask[p_idx] = true;
            }
        }
    }

    // 2px dilation within inner [2..patch_h-2, 2..patch_w-2] (keeping 2px boundary safe or spreading within patch)
    let dilated = separable_dilate_bool(
        &mask,
        patch_w,
        patch_h,
        2,
        patch_h - 3,
        2,
        patch_w - 3,
        2,
    );

    // Clear 1px outer rim just to guarantee safe neighbor reads during diffusion
    let mut final_mask = dilated;
    for px in 0..patch_w {
        final_mask[px] = false;
        final_mask[(patch_h - 1) * patch_w + px] = false;
    }
    for py in 0..patch_h {
        final_mask[py * patch_w] = false;
        final_mask[py * patch_w + (patch_w - 1)] = false;
    }

    // 4-way cardinal raycast initialization
    let dirs: [(isize, isize); 4] = [(-1, 0), (1, 0), (0, -1), (0, 1)];
    for py in 1..(patch_h - 1) {
        for px in 1..(patch_w - 1) {
            let idx = py * patch_w + px;
            if !final_mask[idx] {
                continue;
            }
            let mut sr = 0.0f32;
            let mut sg = 0.0f32;
            let mut sb = 0.0f32;
            let mut wsum = 0.0f32;

            for (dx, dy) in dirs {
                let mut sx = px as isize + dx;
                let mut sy = py as isize + dy;
                let mut dist = 1i32;
                while sx >= 0
                    && sx < patch_w as isize
                    && sy >= 0
                    && sy < patch_h as isize
                    && dist < 40
                {
                    let s_idx = (sy as usize) * patch_w + (sx as usize);
                    if !final_mask[s_idx] {
                        let weight = 1.0 / (dist as f32);
                        sr += r_arr[s_idx] * weight;
                        sg += g_arr[s_idx] * weight;
                        sb += b_arr[s_idx] * weight;
                        wsum += weight;
                        break;
                    }
                    sx += dx;
                    sy += dy;
                    dist += 1;
                }
            }
            if wsum > 0.0 {
                r_arr[idx] = sr / wsum;
                g_arr[idx] = sg / wsum;
                b_arr[idx] = sb / wsum;
            }
        }
    }

    // Gauss-Seidel / SOR harmonic diffusion
    let omega = 1.35f32;
    let iters = passes.max(1) as usize;
    for _ in 0..iters {
        for py in 1..(patch_h - 1) {
            for px in 1..(patch_w - 1) {
                let idx = py * patch_w + px;
                if !final_mask[idx] {
                    continue;
                }
                let up = (py - 1) * patch_w + px;
                let dn = (py + 1) * patch_w + px;
                let lf = py * patch_w + (px - 1);
                let rt = py * patch_w + (px + 1);

                let avg_r = (r_arr[up] + r_arr[dn] + r_arr[lf] + r_arr[rt]) * 0.25;
                let avg_g = (g_arr[up] + g_arr[dn] + g_arr[lf] + g_arr[rt]) * 0.25;
                let avg_b = (b_arr[up] + b_arr[dn] + b_arr[lf] + b_arr[rt]) * 0.25;

                r_arr[idx] = (r_arr[idx] + omega * (avg_r - r_arr[idx])).clamp(0.0, 255.0);
                g_arr[idx] = (g_arr[idx] + omega * (avg_g - g_arr[idx])).clamp(0.0, 255.0);
                b_arr[idx] = (b_arr[idx] + omega * (avg_b - b_arr[idx])).clamp(0.0, 255.0);
            }
        }
    }

    for py in 1..(patch_h - 1) {
        let gy = min_y + py;
        for px in 1..(patch_w - 1) {
            let p_idx = py * patch_w + px;
            if !final_mask[p_idx] {
                continue;
            }
            let b_idx = (gy * iw + (min_x + px)) * 4;
            buf[b_idx] = r_arr[p_idx].round().clamp(0.0, 255.0) as u8;
            buf[b_idx + 1] = g_arr[p_idx].round().clamp(0.0, 255.0) as u8;
            buf[b_idx + 2] = b_arr[p_idx].round().clamp(0.0, 255.0) as u8;
            buf[b_idx + 3] = 255;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn diffusion_inpaints_text_and_preserves_outer_pixels() {
        let w = 40usize;
        let h = 40usize;
        let mut rgba = vec![0u8; w * h * 4];
        for y in 0..h {
            for x in 0..w {
                let idx = (y * w + x) * 4;
                rgba[idx] = 20;
                rgba[idx + 1] = 110;
                rgba[idx + 2] = 210;
                rgba[idx + 3] = 255;
            }
        }
        // Draw bright white stroke cross in the center
        for y in 16..24 {
            for x in 12..28 {
                if y == 19 || x == 20 {
                    let idx = (y * w + x) * 4;
                    rgba[idx] = 255;
                    rgba[idx + 1] = 255;
                    rgba[idx + 2] = 255;
                }
            }
        }
        let original_outer = rgba[(5 * w + 5) * 4..(5 * w + 5) * 4 + 3].to_vec();
        let perim_rgb = [20u8, 110u8, 210u8];

        unsafe {
            manga_diffusion_inpaint(
                rgba.as_mut_ptr(),
                w as i32,
                h as i32,
                10,
                12,
                20,
                16,
                perim_rgb.as_ptr(),
                1,
                95,
                std::ptr::null(),
                0,
                18,
            );
        }

        // Center pixel should now blend toward blue background instead of staying pure white (255,255,255)
        let center_idx = (19 * w + 20) * 4;
        assert!(rgba[center_idx] < 60, "red channel should recover toward 20, got {}", rgba[center_idx]);
        assert!(rgba[center_idx + 2] > 180, "blue channel should recover toward 210, got {}", rgba[center_idx + 2]);
        // Outer pixel untouched
        assert_eq!(&rgba[(5 * w + 5) * 4..(5 * w + 5) * 4 + 3], &original_outer[..]);
    }

    #[test]
    fn build_stroke_mask_and_feather_alpha_work() {
        let w = 24usize;
        let h = 24usize;
        let mut rgba = vec![240u8; w * h * 4];
        for y in 10..14 {
            for x in 10..14 {
                let idx = (y * w + x) * 4;
                rgba[idx] = 10;
                rgba[idx + 1] = 10;
                rgba[idx + 2] = 10;
            }
        }
        let perim = [240u8, 240, 240];
        let mut mask = vec![0u8; w * h];
        let count = unsafe {
            manga_build_stroke_mask(
                rgba.as_ptr(),
                w as i32,
                h as i32,
                0,
                0,
                w as i32,
                h as i32,
                6,
                18,
                6,
                18,
                0,
                240,
                perim.as_ptr(),
                1,
                std::ptr::null(),
                0,
                1,
                mask.as_mut_ptr(),
            )
        };
        assert!(count >= 16);
        assert_eq!(mask[12 * w + 12], 1);

        let mut alpha = vec![0.0f32; w * h];
        unsafe {
            manga_feather_alpha(
                mask.as_ptr(),
                w as i32,
                h as i32,
                6,
                18,
                6,
                18,
                2,
                alpha.as_mut_ptr(),
            );
        }
        assert_eq!(alpha[12 * w + 12], 1.0);
        // Adjacent ring to masked 9..15 box should have fractional alpha > 0
        assert!(alpha[8 * w + 12] > 0.0 && alpha[8 * w + 12] < 1.0);
    }
}
