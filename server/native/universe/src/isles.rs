//! The islands of a universe made since `LAND` 2: terraces, winding paths
//! with steps, streams that run off the edge, ponds with a beach, cliffs,
//! and something of its own growing on each (`Theme`).
//!
//! Each island is laid out in tiles of `TILE` x `TILE` blocks. A tile has a
//! level at each corner and perhaps a path or a stream over each edge, and
//! tiles side by side have to agree on both, so which goes where is worked
//! out by wave function collapse, as the wilderness is (`wild`). The blocks'
//! heights are read off between the corners, with a wobble, so a step's edge
//! curves instead of following the tiles.
//!
//! The middle of the home island and its east shore are level with
//! `Island::top`: people land in the one, and airships berth at the other.
//!
//! The lie of the land is only blocks here. Clients round it further
//! (`client/scripts/lawn.lua`).

use std::f64::consts::TAU;

use crate::terrain::{
    Island, Pos, Rng, AIR, CLIFF, CROWNS, DECK, DIRT, GRASS, HALF, LEAVES, LOG_X, LOG_Y, MEADOW, MOSS, MUSHROOMS,
    PATH, ROCK, SAND, STONE, TRUNK, WATER,
};

pub const TILE: i32 = 4;
/// Levels a tile's corner can be at: 0 is the island's `top`.
const LEVELS: u8 = 4;
/// Round the plaza's middle, laid out as it always was.
const PLAZA_CORE: f64 = 10.5;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Way {
    No,
    Path,
    Stream,
}
use Way::{No, Path as P, Stream as S};

/// A tile: the levels of its corners (south-west, south-east, north-west,
/// north-east), and what crosses its edges (east, north, west, south).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Tile {
    pub lev: [u8; 4],
    pub way: [Way; 4],
}

type Socket = (u8, u8, Way);

impl Tile {
    /// What a neighbour past side `d` has to match: read the same way from
    /// both sides.
    fn socket(&self, d: usize) -> Socket {
        let [sw, se, nw, ne] = self.lev;
        let (a, b) = [(se, ne), (nw, ne), (sw, nw), (sw, se)][d];
        (a, b, self.way[d])
    }

    fn turned(&self) -> Tile {
        // a quarter turn anticlockwise: what was south-west is south-east
        let [sw, se, nw, ne] = self.lev;
        let [e, n, w, s] = self.way;
        Tile {
            lev: [nw, sw, ne, se],
            way: [s, e, n, w],
        }
    }

    fn mean(&self) -> f64 {
        self.lev.iter().map(|&l| l as f64).sum::<f64>() / 4.0
    }

    fn flat(&self) -> bool {
        self.lev.iter().all(|&l| l == self.lev[0])
    }
}

/// Every tile there is, in every turn, and how likely each is.
fn tiles() -> Vec<(Tile, f64)> {
    let ways: &[([Way; 4], f64)] = &[
        ([No, No, No, No], 26.0),
        ([P, No, P, No], 2.2),
        ([P, P, No, No], 2.0),
        ([P, P, P, No], 0.35),
        ([P, P, P, P], 0.1),
        ([P, No, No, No], 0.25),
        ([S, No, S, No], 1.3),
        ([S, S, No, No], 1.5),
        // a spring
        ([S, No, No, No], 0.12),
        // a bridge
        ([P, S, P, S], 0.8),
    ];
    let mut out: Vec<(Tile, f64)> = Vec::new();
    let mut add = |t: Tile, w: f64| {
        let mut t = t;
        for _ in 0..4 {
            if !out.iter().any(|(o, _)| *o == t) {
                out.push((t, w));
            }
            t = t.turned();
        }
    };
    for b in 0..LEVELS {
        for &(way, w) in ways {
            add(Tile { lev: [b; 4], way }, w);
        }
        if b + 1 < LEVELS {
            let (l, h) = (b, b + 1);
            // a bank, its corners out and in; steps up one, a stream down one
            add(Tile { lev: [l, h, l, h], way: [No; 4] }, 14.0);
            add(Tile { lev: [l, l, l, h], way: [No; 4] }, 12.0);
            add(Tile { lev: [l, h, h, h], way: [No; 4] }, 12.0);
            add(Tile { lev: [l, h, l, h], way: [P, No, P, No] }, 4.0);
            add(Tile { lev: [l, h, l, h], way: [S, No, S, No] }, 2.6);
        }
    }
    out
}

/// Tiles still possible in a cell, one bit apiece.
#[derive(Clone, Copy, PartialEq)]
struct Set([u64; 4]);

impl Set {
    const NONE: Set = Set([0; 4]);
    fn add(&mut self, i: usize) {
        self.0[i / 64] |= 1 << (i % 64);
    }
    fn has(&self, i: usize) -> bool {
        self.0[i / 64] & (1 << (i % 64)) != 0
    }
    fn and(&self, o: &Set) -> Set {
        Set(std::array::from_fn(|i| self.0[i] & o.0[i]))
    }
    fn or(&self, o: &Set) -> Set {
        Set(std::array::from_fn(|i| self.0[i] | o.0[i]))
    }
    fn meets(&self, o: &Set) -> bool {
        self.and(o) != Set::NONE
    }
    fn len(&self) -> u32 {
        self.0.iter().map(|b| b.count_ones()).sum()
    }
}

/// An `n` x `n` layout, `[y * n + x]`, by wave function collapse. `can`
/// rules tiles out of cells beforehand; `like` is how much a tile suits a
/// cell. None if it painted itself into a corner.
fn collapse(
    all: &[(Tile, f64)],
    n: usize,
    can: impl Fn(usize, usize, &Tile) -> bool,
    like: impl Fn(usize, usize, &Tile) -> f64,
    rng: &mut Rng,
) -> Option<Vec<Tile>> {
    // the tiles with each socket, by side
    let mut sockets: Vec<(Socket, [Set; 4])> = Vec::new();
    for (i, (t, _)) in all.iter().enumerate() {
        for d in 0..4 {
            let s = t.socket(d);
            let at = sockets.iter().position(|(o, _)| *o == s).unwrap_or_else(|| {
                sockets.push((s, [Set::NONE; 4]));
                sockets.len() - 1
            });
            sockets[at].1[d].add(i);
        }
    }
    let mut cells = vec![Set::NONE; n * n];
    for y in 0..n {
        for x in 0..n {
            for (i, (t, _)) in all.iter().enumerate() {
                if can(x, y, t) {
                    cells[y * n + x].add(i);
                }
            }
        }
    }
    let mut todo: Vec<usize> = (0..n * n).collect();
    loop {
        while let Some(c) = todo.pop() {
            let here = cells[c];
            if here == Set::NONE {
                return None;
            }
            let (x, y) = (c % n, c / n);
            for d in 0..4 {
                let next = match d {
                    0 if x + 1 < n => c + 1,
                    1 if y + 1 < n => c + n,
                    2 if x > 0 => c - 1,
                    3 if y > 0 => c - n,
                    _ => continue,
                };
                let mut fits = Set::NONE;
                for (_, sides) in &sockets {
                    if here.meets(&sides[d]) {
                        fits = fits.or(&sides[(d + 2) % 4]);
                    }
                }
                let left = cells[next].and(&fits);
                if left != cells[next] {
                    cells[next] = left;
                    todo.push(next);
                }
            }
        }
        let mut pick: Option<(f64, usize)> = None;
        for (c, s) in cells.iter().enumerate() {
            if s.len() > 1 {
                let key = s.len() as f64 * (0.7 + rng.next() * 0.6);
                if pick.is_none_or(|p| key < p.0) {
                    pick = Some((key, c));
                }
            }
        }
        let Some((_, c)) = pick else {
            break;
        };
        let options: Vec<(usize, f64)> = (0..all.len())
            .filter(|&i| cells[c].has(i))
            .map(|i| (i, all[i].1 * like(c % n, c / n, &all[i].0)))
            .collect();
        let mut at = rng.next() * options.iter().map(|o| o.1).sum::<f64>();
        let mut chosen = options[0].0;
        for (i, w) in options {
            chosen = i;
            at -= w;
            if at < 0.0 {
                break;
            }
        }
        cells[c] = Set::NONE;
        cells[c].add(chosen);
        todo.push(c);
    }
    let first = |s: &Set| (0..all.len()).find(|&i| s.has(i)).expect("settled");
    Some(cells.iter().map(|s| all[first(s)].0).collect())
}

/// What an island is like.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Theme {
    /// Flowers and long grass, a tree here and there.
    Meadow,
    /// Oaks and birches.
    Grove,
    /// Cherries in blossom, set apart.
    Blossom,
    /// Maples turned, among rocks.
    Autumn,
    /// Mossy cliffs and pines.
    Crag,
    /// Toadstools taller than anyone.
    Hollow,
}
use Theme::*;

const THEMES: [Theme; 6] = [Meadow, Grove, Blossom, Autumn, Crag, Hollow];

/// 0..1, the same for the same place, seed and salt.
fn chance(seed: u64, x: i32, y: i32, salt: u64) -> f64 {
    let mut z = seed
        ^ (x as u32 as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15)
        ^ (y as u32 as u64).wrapping_mul(0xC2B2_AE3D_27D4_EB4F)
        ^ salt.wrapping_mul(0x1656_67B1_9E37_79F9);
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    ((z ^ (z >> 31)) >> 11) as f64 / (1u64 << 53) as f64
}

/// Smooth noise, 0..1, its lumps `size` blocks across.
fn noise(seed: u64, x: f64, y: f64, size: f64, salt: u64) -> f64 {
    let (fx, fy) = (x / size, y / size);
    let (ix, iy) = (fx.floor(), fy.floor());
    let s = |t: f64| t * t * (3.0 - 2.0 * t);
    let (tx, ty) = (s(fx - ix), s(fy - iy));
    let at = |a: i32, b: i32| chance(seed, ix as i32 + a, iy as i32 + b, salt);
    let low = at(0, 0) * (1.0 - tx) + at(1, 0) * tx;
    let high = at(0, 1) * (1.0 - tx) + at(1, 1) * tx;
    low * (1.0 - ty) + high * ty
}

/// A column of land.
#[derive(Clone, Copy, PartialEq)]
struct Spot {
    /// Its top block's height over the island's `top`, and what it is.
    h: i32,
    b: u8,
    /// How far in from the rim.
    inland: f64,
}

/// One island, worked out.
struct Isle<'a> {
    i: &'a Island,
    seed: u64,
    theme: Theme,
    home: bool,
    n: i32,
    tiles: Vec<Tile>,
    pond: Option<(i32, i32, f64)>,
}

/// The islands of universe (gx, gy), and their blocks. The first is its home.
pub fn islands(gx: i32, gy: i32, seed: u64) -> (Vec<Island>, Vec<(Pos, u8)>) {
    let seed = seed
        ^ (gx as i64 as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15)
        ^ (gy as i64 as u64).wrapping_mul(0xC2B2_AE3D_27D4_EB4F)
        ^ 0x151E5;
    let mut rng = Rng::new(seed);
    let plaza = (gx, gy) == (0, 0);
    let mut out: Vec<Island> = Vec::new();
    let island = |x, y, top, r, plaza, phase| Island {
        x,
        y,
        top,
        r,
        plaza,
        phase,
        logs: None,
    };
    if plaza {
        out.push(island(0, 0, -1, 21.0, true, 1.0));
    }
    let mut tries = 0;
    let main = 7;
    let all = 15;
    while out.len() < all && tries < 1600 {
        tries += 1;
        // home, then the others, then a scatter of islets wherever they fit
        let small = out.len() >= main || tries > 900;
        let r = if out.is_empty() {
            16.0 + rng.next() * 3.0
        } else if small {
            2.2 + rng.next() * 1.8
        } else {
            // smaller as room runs out
            7.0 + rng.next() * (6.5 - tries as f64 / 200.0)
        };
        let lim = HALF as f64 - r * 1.25 - 3.0;
        let x = ((rng.next() * 2.0 - 1.0) * lim).round() as i32;
        let y = ((rng.next() * 2.0 - 1.0) * lim).round() as i32;
        let gap = if small { 2.0 } else { 3.0 };
        if out.iter().any(|o| ((o.x - x) as f64).hypot((o.y - y) as f64) < (o.r + r) * 1.13 + gap) {
            continue;
        }
        let top = -7 + (rng.next() * if small { 17.0 } else { 13.0 }) as i32;
        out.push(island(x, y, top, r, false, rng.next() * TAU));
    }
    // each its own theme, going round them from one picked at random
    let first = (rng.next() * 6.0) as usize;
    let mut blocks = Vec::new();
    for (k, i) in out.iter().enumerate() {
        let theme = match k {
            0 if plaza => Blossom,
            // nobody's first steps should be a scramble
            0 if THEMES[first] == Crag => Meadow,
            _ => THEMES[(first + k) % 6],
        };
        let isle = Isle::new(i, seed ^ (k as u64 + 1).wrapping_mul(0xA076_1D64_78BD_642F), theme, k == 0);
        isle.build(&mut blocks);
    }
    (out, blocks)
}

impl<'a> Isle<'a> {
    fn new(i: &'a Island, seed: u64, theme: Theme, home: bool) -> Self {
        // an odd number of tiles, so one is in the middle
        let half = (i.r * 1.25 / TILE as f64).ceil() as i32;
        let n = half * 2 + 1;
        let mut isle = Isle {
            i,
            seed,
            theme,
            home,
            n,
            tiles: Vec::new(),
            pond: None,
        };
        isle.tiles = isle.lay_out();
        isle.pond = isle.find_pond();
        isle
    }

    /// How far the middle is kept level: people land there.
    fn core(&self) -> f64 {
        match (self.i.plaza, self.home) {
            (true, _) => PLAZA_CORE,
            (_, true) => 4.5,
            _ => 0.0,
        }
    }

    /// Tile (tx, ty)'s middle, from the island's.
    fn tile_middle(&self, tx: usize, ty: usize) -> (f64, f64) {
        let h = self.n / 2;
        (((tx as i32 - h) * TILE) as f64, ((ty as i32 - h) * TILE) as f64)
    }

    fn lay_out(&self) -> Vec<Tile> {
        let n = self.n as usize;
        let level = Tile { lev: [0; 4], way: [No; 4] };
        if self.i.r < 6.0 {
            return vec![level; n * n];
        }
        let all = tiles();
        let r = self.i.r;
        // how high the land would like to be: some hills in the middle, some
        // to one side
        let peak = match self.theme {
            Crag => 3.4,
            Meadow => 2.4,
            _ => 3.2,
        };
        let lean = (self.i.phase.cos() * r * 0.3, self.i.phase.sin() * r * 0.3);
        let half = self.n / 2;
        let core = self.core();
        // a summit, away from where people land and berth, for the rest to
        // climb to
        let (summit, tall) = {
            let a = TAU * (0.2 + 0.6 * chance(self.seed, 3, 3, 16));
            let far = if self.home { r * 0.72 } else { r * 0.3 };
            let at = |v: f64| (half + (v / TILE as f64).round() as i32) as usize;
            let tall = if self.theme == Meadow || r < 10.0 { 2 } else { 3 };
            ((at(a.cos() * far), at(a.sin() * far)), tall)
        };
        // and, on most, four tiles level and dry for a pond, across from it
        let pool = (r >= 8.5 && !self.i.plaza && chance(self.seed, 4, 4, 17) < 0.75).then(|| {
            let (x, y) = self.tile_middle(summit.0, summit.1);
            let far = if self.home { 10.0 } else { r * 0.4 } / x.hypot(y).max(1.0);
            let at = |v: f64| (half + (-v * far / TILE as f64 - 0.5).round() as i32) as usize;
            (at(x), at(y))
        });
        let can = |x: usize, y: usize, t: &Tile, climb: u8| {
            if pool.is_some_and(|(a, b)| (a..a + 2).contains(&x) && (b..b + 2).contains(&y))
                && (!t.flat() || t.way != [No; 4])
            {
                return false;
            }
            if (x, y) == summit && t.lev != [climb; 4] {
                return climb == 0;
            }
            let (mx, my) = self.tile_middle(x, y);
            let edge = x == 0 || y == 0 || x == n - 1 || y == n - 1;
            // streams run off the edge, paths don't
            if edge {
                let out = [x == n - 1, y == n - 1, x == 0, y == 0];
                if (0..4).any(|d| out[d] && t.way[d] == P) {
                    return false;
                }
            }
            if mx.abs().max(my.abs()) < core {
                if self.i.plaza {
                    // its own paths, met by one at each side
                    let along = (0..4).all(|d| {
                        let on = if d % 2 == 0 { y as i32 == half } else { x as i32 == half };
                        t.way[d] == if on { P } else { No }
                    });
                    return t.lev == [0; 4] && along;
                }
                if x as i32 == half && y as i32 == half {
                    return t.lev == [0; 4] && !t.way.contains(&S) && t.way.iter().filter(|w| **w == P).count() >= 2;
                }
                return t.lev == [0; 4] && !t.way.contains(&S);
            }
            // off the island: keep it plain, but let streams run off
            let d = mx.hypot(my);
            if d > r * 1.05 && t.way.contains(&P) {
                return false;
            }
            // the berth: level, and nothing in the way of stepping ashore
            !(self.home && mx > r * 0.6 && my.abs() < 6.0) || (t.lev == [0; 4] && !t.way.contains(&S))
        };
        let like = |x: usize, y: usize, t: &Tile| {
            let (mx, my) = self.tile_middle(x, y);
            let d = mx.hypot(my) / r;
            let lean = (mx - lean.0).hypot(my - lean.1) / r;
            let mut want = peak * (1.45 - lean * 1.25).max(0.0) + noise(self.seed, mx, my, 9.0, 5) * 2.0 - 0.7;
            if self.home {
                // a ring of hills round the middle instead
                let ring = (d * 1.7 - 0.45).clamp(0.0, 1.0);
                want = peak * ring * (noise(self.seed, mx, my, 9.0, 5) * 1.8 - 0.25);
                let (sx, sy) = self.tile_middle(summit.0, summit.1);
                want = want.max(tall as f64 + 0.6 - (mx - sx).hypot(my - sy) / 6.0);
            }
            let off = t.mean() - want.max(0.0);
            (-3.5 * off.abs()).exp()
        };
        let mut best: Option<(f64, Vec<Tile>)> = None;
        let mut made = 0;
        for go in 0..60 {
            let mut rng = Rng::new(self.seed ^ (go + 1));
            // lower, if it can't be got to
            let climb = [tall, tall, 2, 0][go as usize / 15];
            if let Some(t) = collapse(&all, n, |x, y, t| can(x, y, t, climb), like, &mut rng) {
                // the most to see of a few
                let score = self.interest(&t);
                if best.as_ref().is_none_or(|b| score > b.0) {
                    best = Some((score, t));
                }
                made += 1;
                if made == 6 {
                    break;
                }
            }
        }
        best.map_or_else(|| vec![level; n * n], |b| b.1)
    }

    /// How much there is to see in a layout: heights, a stream or two, and
    /// paths that climb and cross.
    fn interest(&self, tiles: &[Tile]) -> f64 {
        let n = self.n as usize;
        let (mut high, mut wet, mut trod, mut steps, mut bridges) = (0.0f64, 0, 0, 0, 0);
        for (i, t) in tiles.iter().enumerate() {
            let (x, y) = self.tile_middle(i % n, i / n);
            if x.hypot(y) > self.i.r * 0.95 {
                continue;
            }
            high = high.max(t.mean());
            let (p, s) = (t.way.contains(&P), t.way.contains(&S));
            wet += s as i32;
            trod += p as i32;
            steps += (p && !t.flat()) as i32;
            bridges += (p && s) as i32;
        }
        let some = |n: i32, enough: f64| (n as f64 / enough).min(1.0);
        high * 1.2 + 2.0 * some(wet, 6.0) + some(trod, 8.0) + 1.5 * some(steps, 2.0) + some(bridges, 1.0)
    }

    /// The tile cell (dx, dy) from the middle is in, and where in it.
    fn tile(&self, dx: i32, dy: i32) -> Option<(&Tile, i32, i32)> {
        let half = self.n / 2 * TILE + TILE / 2;
        let (x, y) = (dx + half, dy + half);
        let (tx, ty) = (x.div_euclid(TILE), y.div_euclid(TILE));
        ((0..self.n).contains(&tx) && (0..self.n).contains(&ty))
            .then(|| (&self.tiles[(ty * self.n + tx) as usize], x.rem_euclid(TILE), y.rem_euclid(TILE)))
    }

    /// How far cell (dx, dy) is inside the rim, which wanders; negative
    /// outside.
    fn inland(&self, dx: i32, dy: i32) -> f64 {
        let (x, y) = (dx as f64, dy as f64);
        let a = y.atan2(x);
        let p = self.i.phase;
        let wave = 0.09 * (a * 2.0 + p).sin() + 0.07 * (a * 3.0 + p * 2.3).sin() + 0.04 * (a * 7.0 + p * 3.1).sin();
        self.i.r * (1.0 + wave) - x.hypot(y)
    }

    /// The land's height over `top` at (dx, dy).
    fn height(&self, dx: i32, dy: i32) -> i32 {
        let Some((t, lx, ly)) = self.tile(dx, dy) else {
            return 0;
        };
        if t.flat() {
            return t.lev[0] as i32 * self.rise();
        }
        let (u, v) = ((lx as f64 + 0.5) / TILE as f64, (ly as f64 + 0.5) / TILE as f64);
        let [sw, se, nw, ne] = t.lev.map(|l| l as f64);
        let mut l = (sw * (1.0 - u) + se * u) * (1.0 - v) + (nw * (1.0 - u) + ne * u) * v;
        let base = *t.lev.iter().min().expect("four") as f64;
        let stepped = t.way.contains(&P);
        if !stepped {
            l += (noise(self.seed, dx as f64, dy as f64, 3.0, 6) - 0.5) * 0.5;
        }
        // a cliff's face is sheer, but the path up it isn't
        let k = if stepped || self.rise() == 1 {
            l - base
        } else {
            ((l - base - 0.5) * 4.0 + 0.5).clamp(0.0, 1.0)
        };
        let k = k.clamp(0.0, 0.999);
        ((base + k) * self.rise() as f64 + 0.5).floor() as i32
    }

    /// Blocks from one level to the next.
    fn rise(&self) -> i32 {
        if self.theme == Crag {
            2
        } else {
            1
        }
    }

    /// A level spot with nothing crossing it, for a pond.
    fn find_pond(&self) -> Option<(i32, i32, f64)> {
        if self.i.r < 9.0 || self.i.plaza {
            return None;
        }
        let r = 1.9 + chance(self.seed, 1, 1, 7) * 0.8;
        let clear = r + 1.4;
        let reach = clear.ceil() as i32;
        let lim = self.i.r as i32;
        let level = |x: i32, y: i32| {
            let h = self.height(x, y);
            (-reach..=reach).all(|b| {
                (-reach..=reach).all(|a| {
                    ((a * a + b * b) as f64).sqrt() > clear
                        || (self.height(x + a, y + b) == h
                            && self.inland(x + a, y + b) > 1.5
                            && self.tile(x + a, y + b).is_some_and(|(t, ..)| t.way == [No; 4])
                            && ((x + a) as f64).hypot((y + b) as f64) > self.core())
                })
            })
        };
        let mut spots: Vec<(i32, i32)> = (-lim..=lim).flat_map(|y| (-lim..=lim).map(move |x| (x, y))).collect();
        spots.sort_by(|a, b| chance(self.seed, a.0, a.1, 8).total_cmp(&chance(self.seed, b.0, b.1, 8)));
        spots.into_iter().find(|&(x, y)| level(x, y)).map(|(x, y)| (x, y, r))
    }

    /// How far (dx, dy) is from the middle of a way crossing its tile, and
    /// whether each kind does.
    fn from_way(&self, dx: i32, dy: i32, kind: Way) -> f64 {
        let Some((t, lx, ly)) = self.tile(dx, dy) else {
            return 9.0;
        };
        let wander = (noise(self.seed, dx as f64, dy as f64, 2.5, 9) - 0.5) * 0.5;
        let (x, y) = (lx as f64 - 1.5, ly as f64 - 1.5);
        let ends = [(2.0, 0.0), (0.0, 2.0), (-2.0, 0.0), (0.0, -2.0)];
        let sides: Vec<usize> = (0..4).filter(|&d| t.way[d] == kind).collect();
        let near = |a: (f64, f64), b: (f64, f64)| {
            let (vx, vy) = (b.0 - a.0, b.1 - a.1);
            let k = (((x - a.0) * vx + (y - a.1) * vy) / (vx * vx + vy * vy)).clamp(0.0, 1.0);
            (x - a.0 - vx * k).hypot(y - a.1 - vy * k)
        };
        let d = match sides[..] {
            [] => return 9.0,
            // a bend cuts the corner
            [a, b] if (a + 2) % 4 != b => near(ends[a], ends[b]) * 0.8,
            _ => sides.iter().map(|&d| near((0.0, 0.0), ends[d])).fold(9.0, f64::min),
        };
        d + wander
    }

    /// The top of the land at (dx, dy), if there's any.
    fn spot(&self, dx: i32, dy: i32) -> Option<Spot> {
        let inland = self.inland(dx, dy);
        if inland < 0.0 {
            return None;
        }
        let (x, y) = (dx as f64, dy as f64);
        let h = self.height(dx, dy);
        let at = |h, b| Some(Spot { h, b, inland });
        if self.i.plaza && x.hypot(y) < PLAZA_CORE + 0.5 {
            return at(0, plaza_floor(dx, dy));
        }
        if let Some((px, py, r)) = self.pond {
            let d = (x - px as f64).hypot(y - py as f64) + (noise(self.seed, x, y, 2.5, 10) - 0.5) * 0.9;
            if d < r {
                return at(h - 1, WATER);
            }
            if d < r + 1.0 {
                return at(h, SAND);
            }
        }
        let (path, stream) = (self.from_way(dx, dy, P), self.from_way(dx, dy, S));
        if stream < 0.95 {
            return at(h, if path < 0.95 { DECK } else { WATER });
        }
        if path < 0.95 && inland > 1.2 {
            return at(h, PATH);
        }
        // the lip of a cliff, and rock breaking through the turf
        let drop = [(1, 0), (0, 1), (-1, 0), (0, -1)]
            .iter()
            .any(|&(a, b)| h - self.height(dx + a, dy + b) >= 2);
        if drop {
            return at(h, if noise(self.seed, x, y, 4.0, 11) < 0.7 { MOSS } else { CLIFF });
        }
        if self.theme == Crag && noise(self.seed, x, y, 5.0, 12) > 0.72 {
            return at(h, MOSS);
        }
        let lush = noise(self.seed, x, y, 6.0, 13) + if self.theme == Meadow { 0.2 } else { 0.0 };
        at(h, if lush > 0.62 { MEADOW } else { GRASS })
    }

    fn build(&self, out: &mut Vec<(Pos, u8)>) {
        let reach = (self.i.r * 1.25).ceil() as i32;
        let (cx, cy, top) = (self.i.x, self.i.y, self.i.top);
        let mut spots: std::collections::HashMap<(i32, i32), Spot> = Default::default();
        for dy in -reach..=reach {
            for dx in -reach..=reach {
                let Some(s) = self.spot(dx, dy) else {
                    continue;
                };
                spots.insert((dx, dy), s);
                // the underside: thin at the rim, and hung with points
                let spike = noise(self.seed, dx as f64, dy as f64, 3.2, 14);
                let deep = 1.6 + (s.inland * 0.75).min(3.2) + (spike - 0.45).max(0.0) * (s.inland * 1.5).min(12.0);
                let bottom = top - deep as i32;
                for z in bottom..=top + s.h {
                    let below = top + s.h - z;
                    let b = if below == 0 || (s.b == SAND && below <= 2) {
                        s.b
                    } else if matches!(s.b, MOSS | CLIFF) || below > 2 || z < top - 2 {
                        if chance(self.seed, dx + z * 31, dy, 15) < 0.3 { MOSS } else { CLIFF }
                    } else {
                        DIRT
                    };
                    out.push(((cx + dx, cy + dy, z), b));
                }
            }
        }
        self.grow(&spots, out);
    }

    /// What stands on it: trees, bushes, rocks, logs, mushrooms.
    fn grow(&self, spots: &std::collections::HashMap<(i32, i32), Spot>, out: &mut Vec<(Pos, u8)>) {
        let (cx, cy, top) = (self.i.x, self.i.y, self.i.top);
        let islet = self.i.r < 6.0;
        // [tree, its kinds, bush, rock, log, mushroom] chances
        let (trees, kinds, bush, rock, log, shroom): (f64, &[usize], f64, f64, f64, f64) = match self.theme {
            Meadow => (0.12, &[0, 2], 0.02, 0.008, 0.01, 0.006),
            Grove => (0.5, &[0, 0, 2], 0.045, 0.006, 0.05, 0.02),
            Blossom => (0.32, &[3], 0.03, 0.006, 0.0, 0.004),
            Autumn => (0.42, &[4, 4, 0], 0.03, 0.014, 0.05, 0.02),
            Crag => (0.34, &[1], 0.02, 0.022, 0.03, 0.01),
            Hollow => (0.3, &[5, 5, 5, 2], 0.03, 0.006, 0.06, 0.06),
        };
        let soil = |x: i32, y: i32| {
            spots
                .get(&(x, y))
                .filter(|s| matches!(s.b, GRASS | MEADOW) && (x as f64).hypot(y as f64) > self.core())
        };
        // keep the ways clear, and room to walk round what grows
        let clear = |x: i32, y: i32| {
            [(1, 0), (0, 1), (-1, 0), (0, -1)]
                .iter()
                .all(|&(a, b)| spots.get(&(x + a, y + b)).is_some_and(|s| !matches!(s.b, PATH | DECK | WATER)))
        };
        let mut taken: std::collections::HashSet<(i32, i32)> = Default::default();
        let reach = (self.i.r * 1.25).ceil() as i32;
        // trees and logs: at most one to a 3 x 3 square, somewhere in it
        let g = reach / 3 + 1;
        for gy in -g..=g {
            for gx in -g..=g {
                let c = |salt| chance(self.seed, gx, gy, salt);
                let (x, y) = (gx * 3 + (c(20) * 3.0) as i32, gy * 3 + (c(21) * 3.0) as i32);
                let Some(s) = soil(x, y).filter(|s| s.inland > if islet { 0.8 } else { 2.0 }) else {
                    continue;
                };
                if !clear(x, y) {
                    continue;
                }
                let z = top + s.h + 1;
                // trees keep company: thick in places, glades in others
                let thick = 0.45 + 1.1 * noise(self.seed, x as f64, y as f64, 8.0, 22);
                let want = if islet { 0.3 } else { trees * thick * 1.25 };
                if c(23) < want {
                    let kind = kinds[(c(24) * kinds.len() as f64) as usize];
                    let tall = [4, 5, 4, 3, 4, 3][kind] + (c(25) * 3.0) as i32;
                    for k in 0..tall {
                        out.push(((cx + x, cy + y, z + k), if k == tall - 1 { CROWNS[kind] } else { TRUNK }));
                    }
                    taken.insert((x, y));
                } else if c(26) < log {
                    let along = c(27) < 0.5;
                    let long = 2 + (c(28) * 2.0) as i32;
                    let cells: Vec<(i32, i32)> =
                        (0..long).map(|k| if along { (x + k, y) } else { (x, y + k) }).collect();
                    if cells.iter().all(|&(a, b)| soil(a, b).is_some_and(|o| o.h == s.h) && !taken.contains(&(a, b))) {
                        for (a, b) in cells {
                            out.push(((cx + a, cy + b, z), if along { LOG_X } else { LOG_Y }));
                            taken.insert((a, b));
                        }
                    }
                }
            }
        }
        let mut cells: Vec<(&(i32, i32), &Spot)> = spots.iter().collect();
        cells.sort_by_key(|(p, _)| **p);
        for (&(x, y), s) in cells {
            if taken.contains(&(x, y)) || soil(x, y).is_none() || !clear(x, y) {
                continue;
            }
            let c = chance(self.seed, x, y, 30);
            // bushes gather at the foot of a bank
            let foot = [(1, 0), (0, 1), (-1, 0), (0, -1)]
                .iter()
                .any(|&(a, b)| spots.get(&(x + a, y + b)).is_some_and(|o| o.h > s.h));
            let bush = if foot { bush * 2.5 } else { bush };
            let b = if c < bush {
                LEAVES
            } else if c < bush + rock {
                ROCK
            } else if c < bush + rock + shroom {
                MUSHROOMS[(chance(self.seed, x, y, 31) * 5.0) as usize]
            } else {
                continue;
            };
            out.push(((cx + x, cy + y, top + s.h + 1), b));
        }
    }
}

/// The plaza's middle, as it's always been: its crossing, ring and pond.
fn plaza_floor(x: i32, y: i32) -> u8 {
    let (xf, yf) = (x as f64, y as f64);
    let d = xf.hypot(yf);
    let pond = (xf - 7.0).hypot(yf + 6.0);
    if pond < 3.2 {
        WATER
    } else if x == 0 || y == 0 || (d > 4.5 && d < 6.0) {
        PATH
    } else if pond < 4.2 {
        SAND
    } else {
        GRASS
    }
}

/// Is `id` the bare land itself, rather than something on it?
pub fn is_land(id: u8) -> bool {
    matches!(id, GRASS | MEADOW | DIRT | SAND | CLIFF | MOSS | STONE | PATH)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::terrain::{in_bounds, Terrain};

    fn made(gx: i32, gy: i32, seed: u64) -> (Vec<Island>, Terrain) {
        Terrain::isles(gx, gy, seed)
    }

    #[test]
    fn tiles_agree_with_their_neighbours() {
        assert!(tiles().len() <= 256, "{}", tiles().len());
        for seed in 1..8 {
            let i = &islands(1, 0, seed).0[0];
            let isle = Isle::new(i, seed, Grove, true);
            let n = isle.n as usize;
            assert!(isle.tiles.iter().any(|t| !t.flat()), "seed {seed}: it isn't all level");
            for y in 0..n {
                for x in 0..n {
                    let t = isle.tiles[y * n + x];
                    if x + 1 < n {
                        assert_eq!(t.socket(0), isle.tiles[y * n + x + 1].socket(2));
                    }
                    if y + 1 < n {
                        assert_eq!(t.socket(1), isle.tiles[(y + 1) * n + x].socket(3));
                    }
                }
            }
        }
    }

    #[test]
    fn theres_an_archipelago() {
        for (gx, seed) in [(0, 1), (0, 2), (0, 3), (1, 1), (2, 2), (3, 3)] {
            let (is, blocks) = islands(gx, 0, seed);
            let big = is.iter().filter(|i| i.r > 6.0).count();
            let trees = blocks.iter().filter(|b| CROWNS.contains(&b.1)).count();
            println!("{gx} {seed}: {big} big of {}, {trees} trees, {} blocks", is.len(), blocks.len());
            assert!(big >= 3 && is.len() >= 7 && trees >= 20, "{gx} {seed}: {big} of {}, {trees} trees", is.len());
        }
    }

    #[test]
    fn the_same_seed_grows_the_same_land() {
        let (a, b) = (islands(3, 1, 9), islands(3, 1, 9));
        assert_eq!(a.0, b.0);
        assert!(a.1 == b.1);
        assert!(islands(3, 1, 10).1 != a.1);
    }

    #[test]
    fn it_fits_and_theres_plenty_on_it() {
        let mut seen = std::collections::HashSet::new();
        for seed in 1..12 {
            let (is, blocks) = islands(1, 0, seed);
            assert!(is.len() >= 4, "seed {seed}: {}", is.len());
            assert!(blocks.iter().all(|((x, y, z), _)| in_bounds(*x, *y, *z)), "seed {seed}");
            assert!(blocks.len() < 40_000, "seed {seed}: {} blocks is a lot to send", blocks.len());
            seen.extend(blocks.iter().map(|b| b.1));
        }
        for b in [GRASS, MEADOW, PATH, WATER, SAND, MOSS, CLIFF, DECK, LEAVES, ROCK, LOG_X, TRUNK] {
            assert!(seen.contains(&b), "no {b} anywhere");
        }
        assert!(CROWNS.iter().all(|c| seen.contains(c)), "every kind of tree");
        assert!(!seen.contains(&AIR));
    }

    /// Home can be walked: from the middle, most of it is in reach.
    #[test]
    fn home_can_be_walked_over() {
        for (gx, gy) in [(0, 0), (1, 0), (2, -5), (4, 4)] {
            for seed in 1..5 {
                let (is, t) = made(gx, gy, seed);
                let i = &is[0];
                let feet = i.top as f64 + 1.0;
                assert!(t.walkable(i.x as f64, i.y as f64, feet));
                let mut seen = std::collections::HashSet::from([(i.x, i.y)]);
                let mut todo = vec![(i.x, i.y, feet)];
                while let Some((x, y, z)) = todo.pop() {
                    for (a, b) in [(1, 0), (0, 1), (-1, 0), (0, -1)] {
                        let (nx, ny) = (x + a, y + b);
                        if !seen.contains(&(nx, ny)) && t.walkable(nx as f64, ny as f64, z) {
                            seen.insert((nx, ny));
                            todo.push((nx, ny, t.ground(nx as f64, ny as f64, z).unwrap()));
                        }
                    }
                }
                let area = std::f64::consts::PI * i.r * i.r;
                assert!(seen.len() as f64 > area * 0.55, "{gx},{gy} seed {seed}: {} of {area:.0}", seen.len());
            }
        }
    }

    /// `cargo test look_at_home -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn look_at_home() {
        for (gx, seed) in [(0, 7), (1, 7), (2, 7)] {
            let (is, t) = made(gx, 0, seed);
            for i in is.iter().take(3) {
                let r = (i.r * 1.25) as i32;
                println!("r {:.1} top {} tiles {}", i.r, i.top, tiles().len());
                for y in (-r..=r).rev() {
                    let row: String = (-r..=r)
                        .map(|x| {
                            let top = (-32..32).rev().map(|z| (z, t.get(i.x + x, i.y + y, z).unwrap_or(AIR)));
                            let (z, b) = top.into_iter().find(|(_, b)| *b != AIR).unwrap_or((0, AIR));
                            match b {
                                AIR => ' ',
                                PATH => '#',
                                WATER => '~',
                                SAND => '.',
                                DECK => '=',
                                LEAVES => '"',
                                ROCK => 'o',
                                MOSS => 'm',
                                CLIFF => 'M',
                                b if CROWNS.contains(&b) => 'T',
                                b if is_land(b) => char::from_digit((z - i.top).clamp(0, 9) as u32, 10).unwrap(),
                                _ => ',',
                            }
                        })
                        .collect();
                    println!("{row}");
                }
            }
        }
    }
}
