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
//! The start, where people land, is a clearing in the middle of region
//! (0, 0) with the balloon home moored in it.

use std::collections::HashMap;

use crate::terrain::{
    Pos, Rng, AIR, BALLOON, CHUNK, CHUNK_VOLUME, DECK, DIRT, GRASS, LEAVES, PATH, RAIL, STONE, WOOD,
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

    /// The height feet stand at on the bare ground at (x, y): low rolling
    /// hills, never more than a step from one cell to the next, and level
    /// round the start.
    pub fn height(&self, x: i32, y: i32) -> i32 {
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
        let hills = (low * (1.0 - ty) + high * ty) * 4.0;
        let away = ((x - START.0) as f64).hypot((y - START.1) as f64);
        let level = START_Z as f64 + 0.5;
        let k = ((away - 9.0) / 14.0).clamp(0.0, 1.0);
        (level + (hills - level) * k).floor() as i32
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
                // trunks and balloons win over leaves
                if b != LEAVES || c[i] == AIR {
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
                        for z in BOTTOM..h {
                            let b = match h - 1 - z {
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
        let paths = t.iter().filter(|e| **e == P).count();
        let open = t.contains(&O);
        if paths == 0 && !open {
            let kind = roll(10);
            let (cx, cy) = (
                x0 + 1 + (roll(11) * 2.0) as i32,
                y0 + 1 + (roll(12) * 2.0) as i32,
            );
            let h = self.height(cx, cy);
            if kind < 0.82 {
                self.tree(cx, cy, h, 5 + (roll(13) * 2.0) as i32, put);
            } else if kind < 0.9 {
                boulder(cx, cy, h, roll(13) < 0.5, put);
            }
        } else if open && roll(10) < 0.12 {
            let (cx, cy) = (x0 + 1, y0 + 2);
            boulder(cx, cy, self.height(cx, cy), roll(13) < 0.3, put);
        }
        // undergrowth, thicker away from paths and open ground: low enough
        // to climb, or a thicket to go round or cut through
        let thick = if open {
            0.02
        } else if paths > 0 {
            0.07
        } else {
            0.1
        };
        for ly in 0..TILE {
            for lx in 0..TILE {
                let (x, y) = (x0 + lx, y0 + ly);
                if on_path(t, lx, ly) || near(x, y, 7) {
                    continue;
                }
                let r = chance(self.seed, x, y, 14);
                if r < thick {
                    let h = self.height(x, y);
                    put(x, y, h, LEAVES);
                    if r < thick * 0.35 {
                        put(x, y, h + 1, LEAVES);
                    }
                }
            }
        }
    }

    /// A tree rooted at (x, y), its trunk `tall` blocks: a crown over it,
    /// high enough to walk under.
    fn tree(&self, x: i32, y: i32, h: i32, tall: i32, put: &mut impl FnMut(i32, i32, i32, u8)) {
        for z in h..h + tall {
            put(x, y, z, WOOD);
        }
        for dy in -1..=1i32 {
            for dx in -1..=1i32 {
                let corner = dx != 0 && dy != 0;
                for (k, z) in (h + tall - 2..=h + tall).enumerate() {
                    let top = k == 2;
                    let bare = corner && (top || chance(self.seed, x + dx, y + dy, 20 + k as u64) < 0.4);
                    if !bare {
                        put(x + dx, y + dy, z, LEAVES);
                    }
                }
            }
        }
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
        Lot {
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

fn boulder(x: i32, y: i32, h: i32, big: bool, put: &mut impl FnMut(i32, i32, i32, u8)) {
    put(x, y, h - 1, STONE);
    put(x, y, h, STONE);
    if big {
        put(x, y, h + 1, STONE);
        put(x + 1, y, h - 1, STONE);
        put(x + 1, y, h, STONE);
    }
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
