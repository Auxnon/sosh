//! The wilderness's land: forest without end, made as people walk into it.
//!
//! It's laid out in tiles of `TILE` x `TILE` blocks, each with something on
//! each of its four edges (`Edge`): forest, a path, or open ground. Tiles
//! next to each other have to agree on the edge between them, and only some
//! tiles exist (`TILES`), so which can go where is worked out by wave
//! function collapse, a region of `REGION` x `REGION` tiles at a time
//! (`solve`).
//!
//! What crosses a region's border is hashed from the seed and the border
//! alone, before either side is solved. So a region comes out the same
//! whichever way it was walked into, and land that wasn't changed never has
//! to be saved.
//!
//! Trees are bare trunks as far as blocks go: their crowns are for clients to
//! draw. Among them lie fallen logs, rocks, mushrooms and small ponds.
//!
//! The start, where people land, is a clearing in the middle of region
//! (0, 0) with the balloon home moored in it.

use std::collections::HashMap;

use crate::terrain::{
    Pos, Rng, AIR, BALLOON, CHUNK, CHUNK_VOLUME, CROWNS, DECK, DIRT, GRASS, LEAVES, LOG_X, LOG_Y,
    MUSHROOMS, PATH, RAIL, ROCK, STONE, TRUNK, WATER,
};

/// Blocks along a tile's side.
pub const TILE: i32 = 4;
/// Tiles along a region's side.
pub const REGION: usize = 8;
const SPAN: i32 = TILE * REGION as i32;
/// How far the land goes: further than anyone walks.
pub const WILD_HALF: i32 = 4096;
/// Its blocks' heights: two chunks, the ground in the lower one's top.
pub const WILD_Z: (i32, i32) = (-16, 16);
/// The lowest layer of ground, which nobody digs through: shallow, as every
/// block of it is one more for clients to keep.
pub const BOTTOM: i32 = -2;
/// Where people land: the middle of the start's clearing.
pub const START: (i32, i32) = (16, 16);
/// The height feet are at round the start.
pub const START_Z: i32 = 1;
/// The balloon's basket, its middle.
pub const BALLOON_AT: (i32, i32) = (20, 16);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Edge {
    Forest,
    Path,
    Open,
}

use Edge::{Forest as F, Open as O, Path as P};

/// A tile: its edges east, north, west and south.
pub type Tile = [Edge; 4];

/// The tiles there are, each in all its turns, and how likely each is.
const TILES: &[(Tile, f64)] = &[
    ([F, F, F, F], 150.0),
    // paths: straight, a bend, a fork, a crossing, a dead end
    ([P, F, P, F], 3.0),
    ([P, P, F, F], 1.6),
    ([P, P, P, F], 0.4),
    ([P, P, P, P], 0.2),
    ([P, F, F, F], 0.3),
    // clearings: the middle, a side, a corner, a nook
    ([O, O, O, O], 2.0),
    ([O, O, O, F], 1.0),
    ([O, O, F, F], 1.0),
    ([O, F, F, F], 0.5),
    // a path coming out into one
    ([P, F, O, F], 0.8),
    ([P, O, O, O], 0.5),
];

fn hash(seed: u64, a: i32, b: i32, salt: u64) -> u64 {
    let mut z = seed
        ^ (a as u32 as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15)
        ^ (b as u32 as u64).wrapping_mul(0xC2B2_AE3D_27D4_EB4F)
        ^ salt.wrapping_mul(0x1656_67B1_9E37_79F9);
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

/// Blocks along the side of a square with a pond in it, perhaps.
const POND: i32 = 48;

struct Pond {
    x: i32,
    y: i32,
    r: f64,
    phase: f64,
}

impl Pond {
    fn from(&self, x: i32, y: i32) -> f64 {
        ((x - self.x) as f64).hypot((y - self.y) as f64)
    }

    /// Inside its bank, which wanders a little.
    fn wet(&self, x: i32, y: i32) -> bool {
        let a = ((y - self.y) as f64).atan2((x - self.x) as f64);
        self.from(x, y) < self.r + 0.5 * (a * 3.0 + self.phase).sin()
    }
}

/// Uniform in [0, 1), the same for the same place and salt.
fn chance(seed: u64, a: i32, b: i32, salt: u64) -> f64 {
    (hash(seed, a, b, salt) >> 11) as f64 / (1u64 << 53) as f64
}

/// Every tile in every turn that differs, with its weight.
fn all_tiles() -> Vec<(Tile, f64)> {
    let mut out: Vec<(Tile, f64)> = Vec::new();
    for &(t, w) in TILES {
        for r in 0..4 {
            let turned = [t[r], t[(r + 1) % 4], t[(r + 2) % 4], t[(r + 3) % 4]];
            if !out.iter().any(|(o, _)| *o == turned) {
                out.push((turned, w));
            }
        }
    }
    out
}

/// What crosses a border between two regions, tile by tile: mostly forest,
/// often a path, now and then a clearing. `upright` borders run along y (the
/// east side of region (rx, ry)); the others along x (its north side).
fn border(seed: u64, rx: i32, ry: i32, upright: bool) -> [Edge; REGION] {
    let mut rng = Rng::new(hash(seed, rx, ry, if upright { 1 } else { 2 }));
    let mut b = [F; REGION];
    if rng.next() < 0.22 {
        let at = 1 + (rng.next() * (REGION - 3) as f64) as usize;
        b[at] = O;
        b[at + 1] = O;
    }
    if rng.next() < 0.6 {
        let at = 1 + (rng.next() * (REGION - 2) as f64) as usize;
        if b[at] == F {
            b[at] = P;
        }
    }
    b
}

pub type Region = [[Tile; REGION]; REGION];

/// Region (rx, ry)'s tiles, `[y][x]`, by wave function collapse: every cell
/// starts out able to be any tile; the borders (and the start's clearing)
/// rule some out; then the cell with the least choice left is settled at
/// random and what that rules out spreads, until all are. One that paints
/// itself into a corner starts over.
pub fn solve(seed: u64, rx: i32, ry: i32) -> Region {
    let tiles = all_tiles();
    let sides = [
        border(seed, rx, ry, true),
        border(seed, rx, ry, false),
        border(seed, rx - 1, ry, true),
        border(seed, rx, ry - 1, false),
    ];
    for go in 0..24 {
        let mut rng = Rng::new(hash(seed, rx, ry, 100 + go));
        if let Some(r) = collapse(&tiles, &sides, (rx, ry) == (0, 0), &mut rng) {
            return r;
        }
    }
    // never seen to happen; forest inside whatever the borders say
    let mut r = [[[F; 4]; REGION]; REGION];
    for i in 0..REGION {
        r[i][REGION - 1][0] = sides[0][i];
        r[REGION - 1][i][1] = sides[1][i];
        r[i][0][2] = sides[2][i];
        r[0][i][3] = sides[3][i];
    }
    r
}

/// The cell past side `d` (east, north, west, south) of (x, y), if inside.
fn beside(x: usize, y: usize, d: usize) -> Option<(usize, usize)> {
    match d {
        0 => (x + 1 < REGION).then(|| (x + 1, y)),
        1 => (y + 1 < REGION).then(|| (x, y + 1)),
        2 => x.checked_sub(1).map(|x| (x, y)),
        _ => y.checked_sub(1).map(|y| (x, y)),
    }
}

fn collapse(
    tiles: &[(Tile, f64)],
    sides: &[[Edge; REGION]; 4],
    start: bool,
    rng: &mut Rng,
) -> Option<Region> {
    // each cell's tiles still possible, one bit apiece
    let all: u64 = (1u64 << tiles.len()) - 1;
    let mut can = [[all; REGION]; REGION];
    let with = |d: usize, e: Edge| -> u64 {
        tiles
            .iter()
            .enumerate()
            .filter(|(_, (t, _))| t[d] == e)
            .fold(0, |m, (i, _)| m | 1 << i)
    };
    for i in 0..REGION {
        can[i][REGION - 1] &= with(0, sides[0][i]);
        can[REGION - 1][i] &= with(1, sides[1][i]);
        can[i][0] &= with(2, sides[2][i]);
        can[0][i] &= with(3, sides[3][i]);
    }
    if start {
        let open = with(0, O) & with(1, O) & with(2, O) & with(3, O);
        for y in 3..=4 {
            for x in 3..=5 {
                can[y][x] &= open;
            }
        }
    }
    let mut todo: Vec<(usize, usize)> =
        (0..REGION * REGION).map(|i| (i % REGION, i / REGION)).collect();
    loop {
        // spread: a neighbour can only be what still fits here
        while let Some((x, y)) = todo.pop() {
            let here = can[y][x];
            if here == 0 {
                return None;
            }
            for d in 0..4 {
                let Some((nx, ny)) = beside(x, y, d) else {
                    continue;
                };
                let mut fits = 0;
                for e in [F, P, O] {
                    if here & with(d, e) != 0 {
                        fits |= with((d + 2) % 4, e);
                    }
                }
                let left = can[ny][nx] & fits;
                if left != can[ny][nx] {
                    can[ny][nx] = left;
                    todo.push((nx, ny));
                }
            }
        }
        // the cell with the least choice, ties broken at random
        let mut pick: Option<(f64, usize, usize)> = None;
        for (y, row) in can.iter().enumerate() {
            for (x, c) in row.iter().enumerate() {
                let n = c.count_ones();
                if n > 1 {
                    let key = n as f64 + rng.next() * 0.5;
                    if pick.is_none_or(|p| key < p.0) {
                        pick = Some((key, x, y));
                    }
                }
            }
        }
        let Some((_, x, y)) = pick else {
            break;
        };
        let options = || tiles.iter().enumerate().filter(|(i, _)| can[y][x] & (1 << i) != 0);
        let mut at = rng.next() * options().map(|(_, t)| t.1).sum::<f64>();
        let mut chosen = 0;
        for (i, t) in options() {
            chosen = i;
            at -= t.1;
            if at < 0.0 {
                break;
            }
        }
        can[y][x] = 1 << chosen;
        todo.push((x, y));
    }
    let mut r = [[[F; 4]; REGION]; REGION];
    for y in 0..REGION {
        for x in 0..REGION {
            r[y][x] = tiles[can[y][x].trailing_zeros() as usize].0;
        }
    }
    Some(r)
}

/// Makes the wilderness's chunks from its seed, keeping the regions it has
/// worked out.
pub struct Gen {
    seed: u64,
    regions: HashMap<(i32, i32), Region>,
}

impl Gen {
    pub fn new(seed: u64) -> Self {
        Gen {
            seed,
            regions: HashMap::new(),
        }
    }

    /// The tile block (x, y) is in.
    pub fn tile(&mut self, x: i32, y: i32) -> Tile {
        let key = (x.div_euclid(SPAN), y.div_euclid(SPAN));
        let seed = self.seed;
        let r = self
            .regions
            .entry(key)
            .or_insert_with(|| solve(seed, key.0, key.1));
        r[(y.rem_euclid(SPAN) / TILE) as usize][(x.rem_euclid(SPAN) / TILE) as usize]
    }

    /// The lie of the land before the start and the ponds level it.
    fn hills(&self, x: i32, y: i32) -> f64 {
        const L: i32 = 14;
        let (ix, iy) = (x.div_euclid(L), y.div_euclid(L));
        let s = |v: i32| {
            let t = v.rem_euclid(L) as f64 / L as f64;
            t * t * (3.0 - 2.0 * t)
        };
        let (tx, ty) = (s(x), s(y));
        let at = |a, b| chance(self.seed, a, b, 3);
        let low = at(ix, iy) * (1.0 - tx) + at(ix + 1, iy) * tx;
        let high = at(ix, iy + 1) * (1.0 - tx) + at(ix + 1, iy + 1) * tx;
        (low * (1.0 - ty) + high * ty) * 4.0
    }

    /// The pond near (x, y), if one is: at most one to a square of `POND`
    /// blocks, far enough inside it that they never meet, and none near the
    /// start.
    fn pond(&self, x: i32, y: i32) -> Option<Pond> {
        let (ix, iy) = (x.div_euclid(POND), y.div_euclid(POND));
        let c = |salt| chance(self.seed, ix, iy, salt);
        if c(50) >= 0.7 {
            return None;
        }
        let p = Pond {
            x: ix * POND + 16 + (c(51) * 16.0) as i32,
            y: iy * POND + 16 + (c(52) * 16.0) as i32,
            r: 2.0 + c(53) * 1.8,
            phase: c(54) * std::f64::consts::TAU,
        };
        (p.from(START.0, START.1) > 42.0).then_some(p)
    }

    /// Water lies at (x, y), a block down from the land round it.
    pub fn wet(&self, x: i32, y: i32) -> bool {
        self.pond(x, y).is_some_and(|p| p.wet(x, y))
    }

    /// The height feet stand at on the bare ground at (x, y): low rolling
    /// hills, never more than a step from one cell to the next, and level
    /// round the start and each pond.
    pub fn height(&self, x: i32, y: i32) -> i32 {
        let hills = self.hills(x, y);
        let toward = |level: f64, k: f64| level + (hills - level) * k.clamp(0.0, 1.0);
        let away = ((x - START.0) as f64).hypot((y - START.1) as f64);
        let h = match self.pond(x, y) {
            Some(p) => {
                let level = self.hills(p.x, p.y).floor() + 0.5;
                toward(level, (p.from(x, y) - p.r - 1.0) / 11.0)
            }
            None => toward(START_Z as f64 + 0.5, (away - 9.0) / 14.0),
        };
        h.floor() as i32
    }

    /// Chunk `key`, or None outside the wilderness.
    pub fn chunk(&mut self, key: Pos) -> Option<Box<[u8]>> {
        if !in_bounds(key.0 * CHUNK, key.1 * CHUNK, key.2 * CHUNK) {
            return None;
        }
        let mut c = vec![AIR; CHUNK_VOLUME].into_boxed_slice();
        let (bx, by, bz) = (key.0 * CHUNK, key.1 * CHUNK, key.2 * CHUNK);
        let mut put = |x: i32, y: i32, z: i32, b: u8| {
            let (lx, ly, lz) = (x - bx, y - by, z - bz);
            if (0..CHUNK).contains(&lx) && (0..CHUNK).contains(&ly) && (0..CHUNK).contains(&lz) {
                let i = (lx + ly * CHUNK + lz * CHUNK * CHUNK) as usize;
                // undergrowth goes where there's nothing else
                if (b != LEAVES && !MUSHROOMS.contains(&b)) || c[i] == AIR {
                    c[i] = b;
                }
            }
        };
        for ty in 0..CHUNK / TILE {
            for tx in 0..CHUNK / TILE {
                let (x0, y0) = (bx + tx * TILE, by + ty * TILE);
                let t = self.tile(x0, y0);
                for ly in 0..TILE {
                    for lx in 0..TILE {
                        let (x, y) = (x0 + lx, y0 + ly);
                        let h = self.height(x, y);
                        let wet = self.wet(x, y);
                        for z in BOTTOM..h {
                            let b = match h - 1 - z {
                                0 if wet => WATER,
                                0 if on_path(&t, lx, ly) => PATH,
                                0 => GRASS,
                                1 | 2 => DIRT,
                                _ => STONE,
                            };
                            put(x, y, z, b);
                        }
                    }
                }
                self.grow(&t, x0, y0, &mut put);
            }
        }
        balloon(&mut put);
        Some(c)
    }

    /// What stands on the tile whose corner is (x0, y0). It all stays
    /// inside the tile, so a chunk can be made without its neighbours.
    fn grow(&self, t: &Tile, x0: i32, y0: i32, put: &mut impl FnMut(i32, i32, i32, u8)) {
        let roll = |salt| chance(self.seed, x0, y0, salt);
        let near = |x: i32, y: i32, r: i32| (x - START.0).abs().max((y - START.1).abs()) <= r;
        if near(x0 + 2, y0 + 2, 9) && !t.contains(&F) {
            return; // the start's clearing is clear
        }
        let paths = t.contains(&P);
        let open = t.contains(&O);
        let forest = !paths && !open;
        let dry = |x: i32, y: i32| {
            !near(x, y, 7) && self.pond(x, y).is_none_or(|p| p.from(x, y) > p.r + 1.2)
        };
        // a cell of the tile's quarter `q` (0..4), by `salt`
        let in_quarter = |q: i32, salt: u64| {
            let (a, b) = ((roll(salt) * 2.0) as i32, (roll(salt + 1) * 2.0) as i32);
            (x0 + (q % 2) * 2 + a, y0 + (q / 2) * 2 + b)
        };
        let kind = roll(10);
        let mut log = false;
        if forest && kind < 0.85 {
            // a tree, and often another across from it
            let q = (roll(11) * 4.0) as i32;
            for (n, q) in [q, 3 - q].into_iter().enumerate() {
                let (x, y) = in_quarter(q, 40 + 2 * n as u64);
                if (n == 0 || roll(15) < 0.6) && dry(x, y) {
                    self.tree(x, y, put);
                }
            }
        } else if forest && kind < 0.93 {
            log = self.log(x0, y0, dry(x0 + 1, y0 + 1) && dry(x0 + 3, y0 + 3), put);
        } else if !paths && (forest || kind < 0.2) {
            let (x, y) = in_quarter((roll(11) * 4.0) as i32, 40);
            if dry(x, y) {
                put(x, y, self.height(x, y), ROCK);
                // a bigger one behind it now and then
                let x = x0 + (x + 1 - x0) % TILE;
                if roll(13) < 0.35 && dry(x, y) {
                    let h = self.height(x, y);
                    for z in h - 1..=h + (roll(16) < 0.4) as i32 {
                        put(x, y, z, STONE);
                    }
                }
            }
        }
        // trees along paths, and where clearings meet the forest
        if !forest && t.contains(&F) {
            for (n, (lx, ly)) in [(0, 0), (3, 0), (0, 3), (3, 3)].into_iter().enumerate() {
                let (east, north) = (t[if lx == 3 { 0 } else { 2 }], t[if ly == 3 { 1 } else { 3 }]);
                let (x, y) = (x0 + lx, y0 + ly);
                if (east == F || north == F) && roll(60 + n as u64) < 0.45 && dry(x, y) {
                    self.tree(x, y, put);
                }
            }
        }
        // undergrowth, thicker away from paths and open ground: bushes, low
        // enough to climb or a thicket to go round, and mushrooms, which like
        // a rotting log best
        let thick = if open {
            0.02
        } else if paths {
            0.06
        } else {
            0.09
        };
        let spores = if log {
            0.3
        } else if forest {
            0.04
        } else {
            0.012
        };
        for ly in 0..TILE {
            for lx in 0..TILE {
                let (x, y) = (x0 + lx, y0 + ly);
                if on_path(t, lx, ly) || near(x, y, 7) || self.wet(x, y) {
                    continue;
                }
                let h = self.height(x, y);
                let r = chance(self.seed, x, y, 14);
                if r < thick {
                    put(x, y, h, LEAVES);
                    if r < thick * 0.25 {
                        put(x, y, h + 1, LEAVES);
                    }
                } else if r < thick + spores {
                    put(x, y, h, mushroom(chance(self.seed, x, y, 17)));
                }
            }
        }
    }

    /// A tree rooted at (x, y): a trunk, and at its top what kind it is,
    /// mostly the same as those round it.
    fn tree(&self, x: i32, y: i32, put: &mut impl FnMut(i32, i32, i32, u8)) {
        let own = chance(self.seed, x, y, 21);
        let of = if own < 0.7 {
            chance(self.seed, x.div_euclid(24), y.div_euclid(24), 22)
        } else {
            (own - 0.7) / 0.3
        };
        let kind = (of * 3.0) as usize;
        let tall = [4, 6, 5][kind] + (chance(self.seed, x, y, 13) * 3.0) as i32;
        let h = self.height(x, y);
        for z in h..h + tall - 1 {
            put(x, y, z, TRUNK);
        }
        put(x, y, h + tall - 1, CROWNS[kind]);
    }

    /// A fallen log across the tile at (x0, y0), if the ground under it is
    /// `dry` and level. Whether it's there.
    fn log(&self, x0: i32, y0: i32, dry: bool, put: &mut impl FnMut(i32, i32, i32, u8)) -> bool {
        let long = 3 + (chance(self.seed, x0, y0, 18) * 2.0) as i32;
        let along = chance(self.seed, x0, y0, 19) < 0.5;
        let cells: Vec<(i32, i32)> = (0..long)
            .map(|i| if along { (x0 + i, y0 + 1) } else { (x0 + 2, y0 + i) })
            .collect();
        let h = self.height(cells[0].0, cells[0].1);
        if !dry || cells.iter().any(|c| self.height(c.0, c.1) != h) {
            return false;
        }
        for (x, y) in cells {
            put(x, y, h, if along { LOG_X } else { LOG_Y });
        }
        true
    }

    /// What might be found in the chunk column (cx, cy), and what lives
    /// there: a spot in it, and a roll of 0..1 for each.
    pub fn lot(&self, cx: i32, cy: i32) -> Lot {
        let at = |salt: u64| {
            (
                cx * CHUNK + 1 + (chance(self.seed, cx, cy, salt) * 14.0) as i32,
                cy * CHUNK + 1 + (chance(self.seed, cx, cy, salt + 1) * 14.0) as i32,
            )
        };
        // frogs: two by each pond, on this chunk's side of it, and the odd
        // one anywhere
        let mut frogs = Vec::new();
        let mine = |x: i32, y: i32| x.div_euclid(CHUNK) == cx && y.div_euclid(CHUNK) == cy;
        let near = self.pond(cx * CHUNK, cy * CHUNK).filter(|p| mine(p.x, p.y));
        if let Some(p) = near {
            let first = (chance(self.seed, cx, cy, 38) * 8.0) as i32;
            let round = (0..8).map(|i| (first + i * 3) as f64 * std::f64::consts::FRAC_PI_4);
            let spots = round.map(|a| {
                let d = p.r + 1.6;
                (p.x + (a.cos() * d).round() as i32, p.y + (a.sin() * d).round() as i32)
            });
            frogs.extend(spots.filter(|s| mine(s.0, s.1)).take(2));
        } else if chance(self.seed, cx, cy, 39) < 0.15 {
            frogs.push(at(56));
        }
        Lot {
            frogs,
            foe_at: at(30),
            foe: chance(self.seed, cx, cy, 32),
            foe_kind: chance(self.seed, cx, cy, 33),
            loot_at: at(34),
            loot: chance(self.seed, cx, cy, 36),
            loot_kind: chance(self.seed, cx, cy, 37),
        }
    }
}

pub struct Lot {
    pub frogs: Vec<(i32, i32)>,
    pub foe_at: (i32, i32),
    pub foe: f64,
    pub foe_kind: f64,
    pub loot_at: (i32, i32),
    pub loot: f64,
    pub loot_kind: f64,
}

pub fn in_bounds(x: i32, y: i32, z: i32) -> bool {
    (-WILD_HALF..WILD_HALF).contains(&x)
        && (-WILD_HALF..WILD_HALF).contains(&y)
        && (WILD_Z.0..WILD_Z.1).contains(&z)
}

/// Whether the tile's path covers its cell (lx, ly): two wide, from the
/// middle out to each edge it crosses.
fn on_path(t: &Tile, lx: i32, ly: i32) -> bool {
    let (mx, my) = ((1..=2).contains(&lx), (1..=2).contains(&ly));
    (t.contains(&P) && mx && my)
        || (t[0] == P && my && lx >= 2)
        || (t[1] == P && mx && ly >= 2)
        || (t[2] == P && my && lx < 2)
        || (t[3] == P && mx && ly < 2)
}

/// A mushroom's kind, by a roll of 0..1.
fn mushroom(roll: f64) -> u8 {
    let share = [0.28, 0.5, 0.72, 0.9, 1.0];
    let i = share.iter().position(|s| roll < *s).unwrap_or(0);
    MUSHROOMS[i]
}

/// The balloon home's blocks: a decked basket with a rail, open to the
/// west, under its envelope.
fn balloon_blocks() -> impl Iterator<Item = (Pos, u8)> {
    let (bx, by) = BALLOON_AT;
    let z = START_Z;
    let floor = (-1..=1).flat_map(move |dy| (-1..=1).map(move |dx| ((bx + dx, by + dy, z - 1), DECK)));
    let ropes = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
        .into_iter()
        .flat_map(move |(dx, dy)| (0..6).map(move |k| ((bx + dx, by + dy, z + k), RAIL)));
    let rail = [(0, -1), (0, 1), (1, 0)]
        .into_iter()
        .map(move |(dx, dy)| ((bx + dx, by + dy, z), RAIL));
    let bag = (-3..=3i32).flat_map(move |dz| {
        (-3..=3i32).flat_map(move |dy| {
            (-3..=3i32)
                .filter(move |dx| dx * dx + dy * dy + dz * dz <= 10)
                .map(move |dx| ((bx + dx, by + dy, z + 9 + dz), BALLOON))
        })
    });
    floor.chain(ropes).chain(rail).chain(bag)
}

fn balloon(put: &mut impl FnMut(i32, i32, i32, u8)) {
    for (p, b) in balloon_blocks() {
        put(p.0, p.1, p.2, b);
    }
}

/// Whether `p` is part of the balloon home, or the ground it's moored on:
/// nobody digs that up.
pub fn of_balloon(p: Pos) -> bool {
    let (dx, dy) = ((p.0 - BALLOON_AT.0).abs(), (p.1 - BALLOON_AT.1).abs());
    (dx <= 2 && dy <= 2 && p.2 < START_Z) || balloon_blocks().any(|(q, _)| q == p)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::terrain::Terrain;

    #[test]
    fn neighbouring_tiles_agree_within_regions_and_across_them() {
        let known: Vec<Tile> = all_tiles().into_iter().map(|t| t.0).collect();
        for seed in 0..12 {
            let mut g = Gen::new(seed);
            for ty in -20..20 {
                for tx in -20..20 {
                    let t = g.tile(tx * TILE, ty * TILE);
                    assert!(known.contains(&t), "seed {seed}: {t:?} fell back");
                    assert_eq!(t[0], g.tile((tx + 1) * TILE, ty * TILE)[2]);
                    assert_eq!(t[1], g.tile(tx * TILE, (ty + 1) * TILE)[3]);
                }
            }
        }
    }

    #[test]
    fn it_is_mostly_forest_with_some_paths_and_clearings() {
        let (mut forest, mut path, mut open, mut n) = (0, 0, 0, 0);
        for seed in 0..10 {
            let mut g = Gen::new(seed);
            for ty in 20..60 {
                for tx in 20..60 {
                    let t = g.tile(tx * TILE, ty * TILE);
                    n += 1;
                    forest += (t == [F; 4]) as i32;
                    path += t.contains(&P) as i32;
                    open += t.contains(&O) as i32;
                }
            }
        }
        let share = |k: i32| k as f64 / n as f64;
        assert!(share(forest) > 0.5, "forest {}", share(forest));
        assert!((0.08..0.4).contains(&share(path)), "paths {}", share(path));
        assert!((0.03..0.3).contains(&share(open)), "open {}", share(open));
    }

    /// `cargo test print_the_land -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn print_the_land() {
        let mut g = Gen::new(5);
        for ty in (-16..24).rev() {
            let row: String = (-24..32)
                .map(|tx| {
                    let t = g.tile(tx * TILE, ty * TILE);
                    if t.contains(&O) { 'o' } else if t.contains(&P) { '#' } else { '.' }
                })
                .collect();
            println!("{row}");
        }
    }

    #[test]
    fn the_land_is_the_same_whichever_way_it_is_reached() {
        let keys = [(5, 0, 0), (-3, 2, -1), (0, 0, 0), (4, 0, 0)];
        let mut there = Gen::new(9);
        let mut back = Gen::new(9);
        let a: Vec<_> = keys.iter().map(|k| there.chunk(*k)).collect();
        let mut b: Vec<_> = keys.iter().rev().map(|k| back.chunk(*k)).collect();
        b.reverse();
        assert_eq!(a, b);
        assert_ne!(a[0], Gen::new(10).chunk(keys[0]));
        assert_eq!(there.chunk((WILD_HALF / CHUNK, 0, 0)), None);
        assert_eq!(there.chunk((0, 0, 1)), None);
    }

    #[test]
    fn hills_are_steps_and_the_start_is_level_and_clear() {
        for seed in 0..6 {
            let g = Gen::new(seed);
            for y in -80..80 {
                for x in -80..80 {
                    let h = g.height(x, y);
                    assert!((0..=4).contains(&h));
                    assert!((g.height(x + 1, y) - h).abs() <= 1);
                    assert!((g.height(x, y + 1) - h).abs() <= 1);
                }
            }
            let mut t = Terrain::wild(seed);
            t.ensure_near(START.0 as f64, START.1 as f64, 2);
            let z = START_Z as f64;
            for y in -4..=4 {
                for x in -4..=2 {
                    let (px, py) = ((START.0 + x) as f64, (START.1 + y) as f64);
                    assert!(t.walkable(px, py, z), "seed {seed}: {x}, {y}");
                    assert_eq!(t.ground(px, py, z), Some(z));
                }
            }
            let (bx, by) = (BALLOON_AT.0 as f64, BALLOON_AT.1 as f64);
            assert!(t.walkable(bx, by, z), "into the basket");
            assert!(of_balloon((BALLOON_AT.0, BALLOON_AT.1, START_Z - 1)));
            assert!(!of_balloon((START.0, START.1, START_Z - 1)));
        }
    }

    #[test]
    fn the_woods_are_full_of_things() {
        let mut n: HashMap<u8, i32> = HashMap::new();
        for seed in 0..3 {
            let mut g = Gen::new(seed);
            for cy in 3..9 {
                for cx in 3..9 {
                    for b in g.chunk((cx, cy, 0)).unwrap().iter() {
                        *n.entry(*b).or_default() += 1;
                    }
                    for b in g.chunk((cx, cy, -1)).unwrap().iter() {
                        *n.entry(*b).or_default() += 1;
                    }
                }
            }
        }
        let many = |b: u8| n.get(&b).copied().unwrap_or(0) as f64 / 108.0;
        println!("{n:?}");
        let trees: f64 = CROWNS.iter().map(|c| many(*c)).sum();
        assert!(trees > 14.0, "{trees} trees a chunk");
        for b in MUSHROOMS.into_iter().chain(CROWNS.into_iter().take(3)).chain([LOG_X, LOG_Y, ROCK, WATER, LEAVES]) {
            assert!(many(b) > 0.1, "{b}: {}", many(b));
        }
    }

    #[test]
    fn ponds_lie_level_with_frogs_beside_them() {
        let mut t = Terrain::wild(3);
        t.ensure_near(100.0, 100.0, 6);
        let g = Gen::new(3);
        let (mut water, mut frogs) = (0, 0);
        for y in 40..160 {
            for x in 40..160 {
                if !g.wet(x, y) {
                    continue;
                }
                water += 1;
                let h = g.height(x, y);
                assert_eq!(t.get(x, y, h - 1), Some(WATER));
                assert_eq!(t.get(x, y, h), Some(AIR));
                for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1)] {
                    assert_eq!(g.height(x + dx, y + dy), h, "it would spill");
                }
            }
        }
        for cy in 3..9 {
            for cx in 3..9 {
                for (x, y) in g.lot(cx, cy).frogs {
                    frogs += 1;
                    assert!(!g.wet(x, y));
                }
            }
        }
        assert!(water > 20 && frogs > 3, "{water} {frogs}");
    }

    #[test]
    fn you_can_walk_a_long_way_out_in_any_direction() {
        // a flood from the start gets well past the first regions each way
        for seed in 0..4 {
            let mut t = Terrain::wild(seed);
            t.ensure_near(START.0 as f64, START.1 as f64, 6);
            let mut seen = std::collections::HashSet::from([START]);
            let mut todo = vec![(START.0, START.1, START_Z as f64)];
            let mut far = [0; 4];
            while let Some((x, y, z)) = todo.pop() {
                far[0] = far[0].max(x);
                far[1] = far[1].max(y);
                far[2] = far[2].min(x);
                far[3] = far[3].min(y);
                for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1)] {
                    let (nx, ny) = (x + dx, y + dy);
                    if !seen.contains(&(nx, ny)) && t.walkable(nx as f64, ny as f64, z) {
                        seen.insert((nx, ny));
                        let g = t.ground(nx as f64, ny as f64, z).unwrap();
                        todo.push((nx, ny, g));
                    }
                }
            }
            assert!(far[0] > 90 && far[1] > 90 && far[2] < -60 && far[3] < -60, "{far:?}");
        }
    }
}
