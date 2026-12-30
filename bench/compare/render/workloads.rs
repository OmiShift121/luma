#[no_mangle]
extern "C" fn generator(mut seed: i64, steps: i64) -> i64 {
    for _ in 0..steps {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    }
    seed
}

#[no_mangle]
extern "C" fn primes(limit: i64) -> i64 {
    let mut count = 0;
    for n in 2..=limit {
        let mut d = 2;
        while d * d <= n && n % d != 0 {
            d += 1;
        }
        if d * d > n {
            count += 1;
        }
    }
    count
}

#[no_mangle]
extern "C" fn jump(mut seed: i64, mut steps: i64) -> i64 {
    let (mut a, mut b) = (1103515245, 12345);
    while steps > 0 {
        if steps & 1 != 0 {
            seed = (a * seed + b) & 0x7fffffff;
        }
        b = ((a + 1) * b) & 0x7fffffff;
        a = (a * a) & 0x7fffffff;
        steps >>= 1;
    }
    seed
}

#[no_mangle]
extern "C" fn wheel(limit: i64) -> i64 {
    let mut count = 0;
    for n in 2..=limit as u32 {
        if n < 11 {
            if n == 2 || n == 3 || n == 5 || n == 7 {
                count += 1;
            }
            continue;
        }
        if n % 2 == 0 || n % 3 == 0 || n % 5 == 0 || n % 7 == 0 {
            continue;
        }
        let mut d = 11;
        while d * d <= n && n % d != 0 && n % (d + 2) != 0 {
            d += 6;
        }
        if d * d > n {
            count += 1;
        }
    }
    count
}

// Project the camera ray onto each rotated axis. The visible face is at
// coordinate -1024 and the camera is five half-widths behind the origin.
#[no_mangle]
extern "C" fn draw_rays(pixels: &mut [u8; 1600], axes: &[[i64; 3]; 3]) {
    for face in 0..3 {
        let a = axes[face];
        let b = axes[(face + 1) % 3];
        let c = axes[(face + 2) % 3];
        let h = 5 * a[2] - 1024;
        if h <= 0 {
            continue;
        }
        for y in 0..40 {
            for x in 0..40 {
                let dot = |v: [i64; 3]| v[0] * (2 * x - 39) + v[1] * (2 * y - 39) + v[2] * 108;
                let d = dot(a);
                if d <= 0 {
                    continue;
                }
                let u = (h * dot(b) - 5 * b[2] * d).abs();
                let v = (h * dot(c) - 5 * c[2] * d).abs();
                let edge = u.max(v);
                if edge <= 1024 * d {
                    pixels[(y * 40 + x) as usize] =
                        1 + 3 * face as u8 + (edge > 870 * d) as u8 + (edge > 956 * d) as u8;
                }
            }
        }
    }
}

const Q31: i64 = 1 << 31;

// A half-plane contains each pixel with x*col + y*row + origin >= 0.
#[derive(Clone, Copy)]
struct Plane {
    col: i64,
    row: i64,
    origin: i64,
}

struct Edge {
    col: i64,
    at: i64,
    step: i64,
}

impl Plane {
    #[inline]
    fn bound(self, u0: Plane, u1: Plane, first: bool) -> i64 {
        let (num, den) = if self.col > 0 {
            (
                u1.col * self.origin - self.col * u1.origin,
                self.col * u1.row - u1.col * self.row,
            )
        } else {
            (
                self.col * u0.origin - u0.col * self.origin,
                u0.col * self.row - self.col * u0.row,
            )
        };
        (if first { num + den - 1 } else { num }) / den
    }

    #[inline]
    fn edge_at(self, top: i64) -> Edge {
        // Horizontal edges already clipped the row range.
        if self.col == 0 {
            return Edge {
                col: 0,
                at: 39 * Q31,
                step: 0,
            };
        }
        let den = self.col.abs();
        let step = self.row * Q31 / den;
        // Compensate for truncation of the intercept and up to 39 steps.
        let at = self.origin * Q31 / den + 41 + top * step;
        Edge {
            col: self.col,
            at,
            step,
        }
    }
}

#[inline]
fn orient(col: i64, row: i64, origin: i64) -> Plane {
    if col < 0 {
        Plane {
            col: -col,
            row: -row,
            origin: -origin,
        }
    } else {
        Plane { col, row, origin }
    }
}

// Overlap the first and last stores so every write stays within the span.
#[inline]
fn fill_span(p: &mut [u8], fill: &[u8; 8]) {
    let n = p.len();
    if n >= 8 {
        p[..8].copy_from_slice(fill);
        if n > 16 {
            p[8..16].copy_from_slice(fill);
            p[n - 16..n - 8].copy_from_slice(fill);
            if n > 32 {
                p[16..24].copy_from_slice(fill);
            }
        }
        p[n - 8..].copy_from_slice(fill);
    } else if n >= 4 {
        p[..4].copy_from_slice(&fill[..4]);
        p[n - 4..].copy_from_slice(&fill[..4]);
    } else if n >= 2 {
        p[..2].copy_from_slice(&fill[..2]);
        p[n - 2..].copy_from_slice(&fill[..2]);
    } else {
        p[0] = fill[0];
    }
}

#[no_mangle]
extern "C" fn draw_spans(pixels: &mut [u8; 1600], axes: &[[i64; 3]; 3]) {
    for face in 0..3 {
        let a = axes[face];
        let b = axes[(face + 1) % 3];
        let c = axes[(face + 2) % 3];
        let h = 5 * a[2] - 1024;
        if h <= 0 {
            continue;
        }
        let (dx, dy) = (2 * a[0], 2 * a[1]);
        let (ux, uy) = (h * 2 * b[0] - 5 * b[2] * dx, h * 2 * b[1] - 5 * b[2] * dy);
        let (vx, vy) = (h * 2 * c[0] - 5 * c[2] * dx, h * 2 * c[1] - 5 * c[2] * dy);
        let sd = 108 * a[2] - 39 * ((dx + dy) / 2);
        let su = -1024 * 108 * b[2] - 39 * ((ux + uy) / 2);
        let sv = -1024 * 108 * c[2] - 39 * ((vx + vy) / 2);

        let mut u = orient(ux, uy, su);
        let mut v = orient(vx, vy, sv);
        if v.col > u.col {
            core::mem::swap(&mut u, &mut v);
        }
        if u.col * v.row < u.row * v.col {
            v = Plane {
                col: -v.col,
                row: -v.row,
                origin: -v.origin,
            };
        }
        for level in (0..3).rev() {
            let size = [870, 956, 1024][level];
            let fill = [(1 + 3 * face + level) as u8; 8];
            let u0 = Plane {
                col: size * dx + u.col,
                row: size * dy + u.row,
                origin: size * sd + u.origin,
            };
            let u1 = Plane {
                col: size * dx - u.col,
                row: size * dy - u.row,
                origin: size * sd - u.origin,
            };
            let v0 = Plane {
                col: size * dx + v.col,
                row: size * dy + v.row,
                origin: size * sd + v.origin,
            };
            let v1 = Plane {
                col: size * dx - v.col,
                row: size * dy - v.row,
                origin: size * sd - v.origin,
            };
            let top = v0.bound(u0, u1, true).max(0);
            let bottom = v1.bound(u0, u1, false).min(39);
            if top > bottom {
                break;
            }

            let (mut left, mut right) = (u0.edge_at(top), v1.edge_at(top));
            let (mut upper, mut lower) = (v0.edge_at(top), u1.edge_at(top));

            for y in top..=bottom {
                let mut lo = left.at.min(0);
                let mut hi = lower.at.min(39 * Q31);
                if right.col > 0 {
                    lo = lo.min(right.at);
                } else {
                    hi = hi.min(right.at);
                }
                if upper.col > 0 {
                    lo = lo.min(upper.at);
                } else {
                    hi = hi.min(upper.at);
                }
                let first = -(lo >> 31);
                let last = hi >> 31;
                if first <= last {
                    fill_span(
                        &mut pixels[(y * 40 + first) as usize..=(y * 40 + last) as usize],
                        &fill,
                    );
                }
                left.at += left.step;
                lower.at += lower.step;
                right.at += right.step;
                upper.at += upper.step;
            }
        }
    }
}
