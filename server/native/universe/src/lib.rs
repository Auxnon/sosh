//! NIFs for `Sosh.Universe`: one universe of the grid (`sim.rs`), held in a
//! resource and driven by its `Sosh.Sim` process.
//!
//! Fallible calls return `:ok`, `{:ok, value}` (or `{:ok, a, b}`) or
//! `{:error, "reason"}`. Bags travel as lists of `nil | {item, count}`.
//! Everything meant for clients (events, snapshots, the catalog) comes out
//! as maps with atom keys and list positions, ready to encode as JSON.

use std::sync::{Mutex, MutexGuard};

use rustler::{
    Atom, Binary, Encoder, Env, Error, NifResult, OwnedBinary, Resource, ResourceArc, Term,
};

mod furniture;
mod isles;
mod items;
mod map;
mod picture;
mod recipes;
mod secret;
mod ships;
mod sim;
mod terrain;
mod wild;

use furniture::{Furniture, Grip, Site};
use items::{Slot, Stack};
use ships::{Helm, Ship, Side};
use sim::{Broken, Cargo, Crafted, Door, Event, Finish, Foe, Grabbed, Held, Sim, Struck, Walker};

rustler::atoms! {
    ok,
    error,
    nil,
    pocketed,
    gripped,
    lifted,
    block_changed,
    crop,
    carry,
    furniture_changed = "furniture",
    furniture_gone,
    site,
    site_gone,
    ship,
    ship_block,
    departed,
    evicted,
    found,
    stations,
    encumbered,
    sheep,
    foe,
    foe_gone,
    helper,
    helper_gone,
    foe_strike,
    health,
    died,
    beast,
}

struct SimLock(Mutex<Sim>);

#[rustler::resource_impl]
impl Resource for SimLock {}

type Uni = ResourceArc<SimLock>;
type Pos = (i32, i32, i32);
type Feet = (f64, f64, f64);
type Row = (u32, f64, f64, f64, f64);
/// A player as the caller tracks them: `{id, on, {x, y, z}}`, feet in the
/// world (`on` 0) or in ship `on`'s frame.
type WalkerTerm = (String, u32, Feet);
/// A bag as Elixir holds it.
type BagTerm = Vec<Option<(String, u16)>>;

fn lock(u: &Uni) -> NifResult<MutexGuard<'_, Sim>> {
    u.0.lock()
        .map_err(|_| Error::Term(Box::new("universe lock poisoned")))
}

fn bag_in(b: BagTerm) -> Vec<Slot> {
    b.into_iter()
        .map(|s| s.map(|(item, n)| Stack { item, n }))
        .collect()
}

fn bag_out(b: Vec<Slot>) -> BagTerm {
    b.into_iter().map(|s| s.map(|s| (s.item, s.n))).collect()
}

// -- term building

fn map<'a>(env: Env<'a>, kv: &[(&str, Term<'a>)]) -> Term<'a> {
    let mut m = Term::map_new(env);
    for (k, v) in kv {
        let key = Atom::from_str(env, k).expect("atom").encode(env);
        m = m.map_put(key, *v).expect("map");
    }
    m
}

fn none<'a>(env: Env<'a>) -> Term<'a> {
    nil().encode(env)
}

fn opt<'a, T: Encoder>(env: Env<'a>, v: Option<T>) -> Term<'a> {
    match v {
        Some(v) => v.encode(env),
        None => none(env),
    }
}

fn pos<'a>(env: Env<'a>, p: Pos) -> Term<'a> {
    vec![p.0, p.1, p.2].encode(env)
}

fn fail<'a>(env: Env<'a>, why: &str) -> Term<'a> {
    (error(), why).encode(env)
}

fn done<'a>(env: Env<'a>, r: Result<(), &str>) -> Term<'a> {
    match r {
        Ok(()) => ok().encode(env),
        Err(e) => fail(env, e),
    }
}

/// Container slots as `[[item, count] | []]`: an empty slot is an empty
/// list, not null, which a Lua client would read as a hole in the array.
fn slots<'a>(env: Env<'a>, s: &[Slot]) -> Term<'a> {
    s.iter()
        .map(|s| match s {
            Some(s) => (s.item.as_str(), s.n).encode(env).map_list(env),
            None => Vec::<Term>::new().encode(env),
        })
        .collect::<Vec<Term>>()
        .encode(env)
}

trait AsList<'a> {
    fn map_list(self, env: Env<'a>) -> Term<'a>;
}

impl<'a> AsList<'a> for Term<'a> {
    /// A 2-tuple as a 2-list (JSON has no tuples).
    fn map_list(self, env: Env<'a>) -> Term<'a> {
        match rustler::types::tuple::get_tuple(self) {
            Ok(items) => items.encode(env),
            Err(_) => self,
        }
    }
}

fn pairs<'a>(env: Env<'a>, p: &[(impl AsRef<str>, u16)]) -> Term<'a> {
    p.iter()
        .map(|(i, n)| (i.as_ref(), *n).encode(env).map_list(env))
        .collect::<Vec<Term>>()
        .encode(env)
}

/// What `user` holds, and whether it pins them (`Sim::pinned`).
fn held_term<'a>(env: Env<'a>, user: &str, h: Option<Held>, pinned: bool) -> Term<'a> {
    let (mut b, mut c, mut f, mut p) = (None, None, None, None);
    match h {
        Some(Held::Block(id)) => b = Some(id as u32),
        Some(Held::Cow(id)) => c = Some(id),
        Some(Held::Furniture(id)) => f = Some(id),
        Some(Held::Player(who)) => p = Some(who),
        None => {}
    }
    map(
        env,
        &[
            ("user_id", user.encode(env)),
            ("block", opt(env, b)),
            ("cow", opt(env, c)),
            ("furniture", opt(env, f)),
            ("player", opt(env, p)),
            ("pinned", pinned.encode(env)),
        ],
    )
}

/// Where a door put someone: `%{on, at, heading}`.
fn door_term<'a>(env: Env<'a>, d: Door) -> Term<'a> {
    map(
        env,
        &[
            ("on", d.on.encode(env)),
            ("at", vec![d.at.0, d.at.1, d.at.2].encode(env)),
            ("heading", d.heading.encode(env)),
        ],
    )
}

fn furniture_term<'a>(env: Env<'a>, f: &Furniture) -> Term<'a> {
    let carriers: Vec<&str> = f
        .grips
        .iter()
        .filter_map(|g| match g {
            Grip::Player(p) => Some(p.as_str()),
            _ => None,
        })
        .collect();
    let helpers: Vec<u32> = f.helpers().collect();
    map(
        env,
        &[
            ("id", f.id.encode(env)),
            ("kind", f.kind.encode(env)),
            ("on", f.on.encode(env)),
            ("origin", pos(env, f.origin)),
            ("rot", f.rot.encode(env)),
            ("lifted", f.lifted.encode(env)),
            ("carriers", carriers.encode(env)),
            ("helpers", helpers.encode(env)),
            ("sign", opt(env, note_of(f, "sign"))),
            ("marbles", opt(env, note_of(f, "marbles"))),
            ("picture", opt(env, note_of(f, "painting"))),
            ("live", opt(env, note_of(f, "portrait"))),
            ("slots", slots(env, &f.slots)),
        ],
    )
}

/// A sign's pin id, a painting's picture, a portrait's person, or how many marbles a bag of them holds.
fn note_of(f: &Furniture, kind: &str) -> Option<u64> {
    if f.kind != kind {
        return None;
    }
    f.note.as_deref()?.parse().ok()
}

fn site_term<'a>(env: Env<'a>, s: &Site) -> Term<'a> {
    map(
        env,
        &[
            ("id", s.id.encode(env)),
            ("kind", s.kind.encode(env)),
            ("on", s.on.encode(env)),
            ("origin", pos(env, s.origin)),
            ("rot", s.rot.encode(env)),
            ("have", pairs(env, &s.have)),
            // blueprints are retired: nothing more goes in
            ("need", Vec::<Term>::new().encode(env)),
        ],
    )
}

/// A ship: where it is, who steers, and its blocks as `[[x, y, z, block]]`
/// in its own frame.
fn ship_term<'a>(env: Env<'a>, s: &Ship) -> Term<'a> {
    let blocks: Vec<Vec<i32>> = s
        .blocks
        .iter()
        .map(|(p, b)| vec![p.0, p.1, p.2, *b as i32])
        .collect();
    let (vx, vy, vz, spin) = s.velocity();
    map(
        env,
        &[
            ("id", s.id.encode(env)),
            ("x", s.pose.x.encode(env)),
            ("y", s.pose.y.encode(env)),
            ("z", s.pose.z.encode(env)),
            ("heading", s.pose.h.encode(env)),
            ("v", vec![vx, vy, vz, spin].encode(env)),
            ("pilot", opt(env, s.pilot.as_deref())),
            // a pocket room: whose, and whether a door leads in
            ("pocket", opt(env, s.pocket.as_ref().map(|p| p.owner.as_str()))),
            ("door", opt(env, s.pocket.as_ref().and_then(|p| p.door))),
            ("blocks", blocks.encode(env)),
        ],
    )
}

/// A helper; if it's a golem, its kind, whose it is, how it's holding up
/// and what's in its pockets.
fn helper_term<'a>(env: Env<'a>, h: &sim::Helper) -> Term<'a> {
    let mut all = vec![
        ("id", h.id.encode(env)),
        ("name", h.name.encode(env)),
        ("x", h.x.encode(env)),
        ("y", h.y.encode(env)),
        ("z", h.z.encode(env)),
        ("heading", h.heading.encode(env)),
    ];
    if let Some(g) = h.golem.as_ref() {
        all.extend([
            ("golem", g.kind.item.encode(env)),
            ("owner", g.owner.encode(env)),
            ("hp", g.hp.encode(env)),
            ("max", g.kind.hp.encode(env)),
            ("follow", g.follow.encode(env)),
            ("slots", slots(env, &g.slots)),
        ]);
    }
    map(env, &all)
}

/// An animal of the wilderness.
fn foe_term<'a>(env: Env<'a>, f: &Foe) -> Term<'a> {
    map(
        env,
        &[
            ("id", f.id.encode(env)),
            ("kind", f.kind.name.encode(env)),
            ("x", f.x.encode(env)),
            ("y", f.y.encode(env)),
            ("z", f.z.encode(env)),
            ("heading", f.heading.encode(env)),
            ("hp", f.hp.encode(env)),
            ("max", f.kind.hp.encode(env)),
        ],
    )
}

/// What a newcomer to a wilderness needs besides the rest: its animals,
/// everyone's health, when the beast is due, where the balloon home is.
fn wild_term<'a>(env: Env<'a>, s: &Sim) -> Term<'a> {
    let Some(w) = s.wild.as_ref() else {
        return none(env);
    };
    let foes: Vec<Term> = w.foes.iter().map(|f| foe_term(env, f)).collect();
    let healths: Vec<Term> = s
        .healths()
        .into_iter()
        .map(|(u, hp)| map(env, &[("user_id", u.encode(env)), ("hp", hp.encode(env))]))
        .collect();
    let (bx, by) = wild::BALLOON_AT;
    map(
        env,
        &[
            ("foes", foes.encode(env)),
            ("health", healths.encode(env)),
            ("max", sim::HEALTH.encode(env)),
            ("due_ms", opt(env, w.beast_in_ms)),
            ("balloon", pos(env, (bx, by, wild::START_Z))),
        ],
    )
}

fn event_term<'a>(env: Env<'a>, sim: &Sim, e: Event) -> Option<Term<'a>> {
    let (tag, payload) = match e {
        Event::Block(p, id) => (
            block_changed(),
            map(env, &[("position", pos(env, p)), ("block", id.encode(env))]),
        ),
        Event::Crop(p, stage) => (
            crop(),
            map(
                env,
                &[("position", pos(env, p)), ("stage", opt(env, stage))],
            ),
        ),
        Event::Carry(user, h) => {
            let pinned = sim.pinned(&user).is_some();
            (carry(), held_term(env, &user, h, pinned))
        }
        Event::Stations(user, kinds) => (
            stations(),
            map(env, &[("user_id", user.encode(env)), ("stations", kinds.encode(env))]),
        ),
        Event::Encumbered(user, spot) => (
            encumbered(),
            map(
                env,
                &[
                    ("user_id", user.encode(env)),
                    ("pinned", spot.is_some().encode(env)),
                    ("on", opt(env, spot.map(|s| s.0))),
                    ("at", opt(env, spot.map(|s| vec![s.1 .0, s.1 .1, s.1 .2]))),
                ],
            ),
        ),
        Event::Sheep(id) => {
            let sh = sim.sheep.iter().find(|s| s.body.id == id)?;
            (
                sheep(),
                map(env, &[("id", id.encode(env)), ("woolly", sh.woolly.encode(env))]),
            )
        }
        Event::Helper(id) => (
            helper(),
            helper_term(env, sim.helpers.iter().find(|h| h.id == id)?),
        ),
        Event::HelperGone(id, fell) => (
            helper_gone(),
            map(env, &[("id", id.encode(env)), ("fell", fell.encode(env))]),
        ),
        Event::Foe(id) => (foe(), foe_term(env, sim.foe(id)?)),
        Event::FoeGone(id, dead) => (
            foe_gone(),
            map(env, &[("id", id.encode(env)), ("dead", dead.encode(env))]),
        ),
        Event::FoeStrike(id) => (foe_strike(), map(env, &[("id", id.encode(env))])),
        Event::Health(user, hp, hurt) => (
            health(),
            map(
                env,
                &[
                    ("user_id", user.encode(env)),
                    ("hp", hp.encode(env)),
                    ("hurt", hurt.encode(env)),
                ],
            ),
        ),
        Event::Died(user) => (died(), map(env, &[("user_id", user.encode(env))])),
        Event::Beast(due) => (beast(), map(env, &[("due_ms", opt(env, due))])),
        Event::Furniture(id) => (
            furniture_changed(),
            furniture_term(env, sim.furniture.get(&id)?),
        ),
        Event::FurnitureGone(id) => (furniture_gone(), map(env, &[("id", id.encode(env))])),
        Event::Site(id) => (site(), site_term(env, sim.sites.get(&id)?)),
        Event::SiteGone(id) => (site_gone(), map(env, &[("id", id.encode(env))])),
        Event::ShipBlock(id, p, b) => (
            ship_block(),
            map(
                env,
                &[
                    ("ship", id.encode(env)),
                    ("position", pos(env, p)),
                    ("block", b.encode(env)),
                ],
            ),
        ),
        Event::Ship(id) => (ship(), ship_term(env, sim.ship(id)?)),
        Event::Evicted(room, d) => (
            evicted(),
            map(
                env,
                &[
                    ("ship", room.encode(env)),
                    ("on", d.on.encode(env)),
                    ("at", vec![d.at.0, d.at.1, d.at.2].encode(env)),
                    ("heading", d.heading.encode(env)),
                ],
            ),
        ),
        Event::Found(user, n) => (
            found(),
            map(env, &[("user_id", user.encode(env)), ("marbles", n.encode(env))]),
        ),
        Event::Departed(cargo, side) => {
            let json = serde_json::to_string(&*cargo).ok()?;
            let riders: Vec<&str> = cargo.riders.iter().map(|r| r.0.as_str()).collect();
            (
                departed(),
                map(
                    env,
                    &[
                        ("id", cargo.ship.id.encode(env)),
                        ("cargo", json.encode(env)),
                        ("side", side.name().encode(env)),
                        ("step", vec![side.step().0, side.step().1].encode(env)),
                        ("riders", riders.encode(env)),
                    ],
                ),
            )
        }
    };
    Some((tag, payload).encode(env))
}

// -- making and keeping a universe

/// Universe (gx, gy) as generated from `seed`; crops advance a stage every
/// `stage_ms` of world time.
#[rustler::nif]
fn bigbang(gx: i32, gy: i32, seed: u64, stage_ms: i64, land: i64) -> Uni {
    let make = if land >= 2 { Sim::grown } else { Sim::new };
    ResourceArc::new(SimLock(Mutex::new(make(gx, gy, seed, stage_ms))))
}

/// Is a universe just as it was made: nothing put there, dug or left?
/// (Ask after loading its chunks and state.)
#[rustler::nif]
fn untouched(u: Uni) -> NifResult<bool> {
    Ok(lock(&u)?.untouched())
}

/// A wilderness grown from `seed` (`wild.rs`, `sim/wilds.rs`).
#[rustler::nif]
fn wilderness(seed: u64, stage_ms: i64) -> Uni {
    ResourceArc::new(SimLock(Mutex::new(Sim::wilderness(seed, stage_ms))))
}

/// Is world point `at` close enough to a wilderness's balloon home to
/// leave on it?
#[rustler::nif]
fn by_balloon(u: Uni, at: Feet) -> NifResult<bool> {
    Ok(lock(&u)?.by_balloon(at))
}

/// Is there nothing at all under world point `at`, all the way down?
#[rustler::nif]
fn over_nothing(u: Uni, at: Feet) -> NifResult<bool> {
    Ok(lock(&u)?.over_nothing(at))
}

/// `user`, at `at`, hits animal `id` with the best weapon in the bag:
/// `{:ok, %{damage, hp, loot: nil | [[item, n]]}, bag}`.
#[rustler::nif]
fn strike(env: Env, u: Uni, user: String, at: Feet, id: u32, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.strike(&user, at, id, &mut b) {
        Ok(Struck { damage, hp, loot }) => {
            let r = map(
                env,
                &[
                    ("damage", damage.encode(env)),
                    ("hp", hp.encode(env)),
                    ("loot", opt(env, loot.map(|l| pairs(env, &l)))),
                ],
            );
            (ok(), r, bag_out(b)).encode(env)
        }
        Err(e) => fail(env, e),
    })
}

/// `user` eats an `item` from the bag: `{:ok, health, bag}`.
#[rustler::nif]
fn eat(env: Env, u: Uni, user: String, item: String, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.eat(&user, &item, &mut b) {
        Ok(hp) => (ok(), hp, bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// `user`, at `at`, catches frog `id`: `{:ok, bag}`.
#[rustler::nif]
fn catch_frog(env: Env, u: Uni, user: String, at: Feet, id: u32, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.catch(&user, at, id, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// The bag of someone who died in the wilderness with `now`, having gone in
/// with `before` (`items::after_death`).
#[rustler::nif]
fn bag_after_death(before: BagTerm, now: BagTerm) -> BagTerm {
    bag_out(items::after_death(&bag_in(before), &bag_in(now)))
}

/// Every chunk key of a universe.
#[rustler::nif]
fn chunk_keys() -> Vec<Pos> {
    terrain::chunk_keys().collect()
}

/// Replace a generated chunk with a saved one (4096 block ids).
#[rustler::nif]
fn load_chunk(u: Uni, key: Pos, blocks: Binary) -> NifResult<bool> {
    Ok(lock(&u)?.terrain.load_chunk(key, blocks.as_slice()))
}

/// The chunks changed since last asked, as `{key, binary}`, for saving.
#[rustler::nif]
fn take_dirty<'a>(env: Env<'a>, u: Uni) -> NifResult<Vec<(Pos, Binary<'a>)>> {
    let mut s = lock(&u)?;
    let mut out = Vec::new();
    for key in s.terrain.take_dirty() {
        if let Some(c) = s.terrain.chunk(key) {
            let mut b = OwnedBinary::new(c.len()).ok_or(Error::BadArg)?;
            b.as_mut_slice().copy_from_slice(c);
            out.push((key, Binary::from_owned(b, env)));
        }
    }
    Ok(out)
}

/// A chunk run-length encoded as `[id, count, id, count, ...]`, or nil.
#[rustler::nif]
fn rle(u: Uni, key: Pos) -> NifResult<Option<Vec<u32>>> {
    Ok(lock(&u)?.terrain.rle(key))
}

/// The block at `p` in frame `on` (0 the world, else a ship).
#[rustler::nif]
fn block(u: Uni, on: u32, p: Pos) -> NifResult<Option<u8>> {
    Ok(lock(&u)?.get(on, p))
}

/// Frame `on`'s point `at`, in the world; nil if there's no such ship.
#[rustler::nif]
fn world_of(u: Uni, on: u32, at: Feet) -> NifResult<Option<Feet>> {
    Ok(lock(&u)?.world_of(on, at))
}

/// What to keep (a JSON string) besides the chunks.
#[rustler::nif]
fn save(u: Uni, now_ms: i64) -> NifResult<String> {
    serde_json::to_string(&lock(&u)?.save(now_ms)).map_err(|e| Error::Term(Box::new(e.to_string())))
}

/// The universe's map, `{w, h, rgb}`: rows of RGB, top first (`map.rs`).
#[rustler::nif(schedule = "DirtyCpu")]
fn map<'a>(env: Env<'a>, u: Uni) -> NifResult<Term<'a>> {
    let p = {
        let sim = lock(&u)?;
        map::render(&sim.terrain, &sim.ships)
    };
    let mut bin = OwnedBinary::new(p.rgb.len()).ok_or(Error::Term(Box::new("alloc")))?;
    bin.as_mut_slice().copy_from_slice(&p.rgb);
    Ok((p.w, p.h, bin.release(env)).encode(env))
}

/// Back as `save` left it; call after loading saved chunks.
#[rustler::nif]
fn restore<'a>(env: Env<'a>, u: Uni, json: String) -> NifResult<Term<'a>> {
    match serde_json::from_str(&json) {
        Ok(saved) => {
            lock(&u)?.restore(saved);
            Ok(ok().encode(env))
        }
        Err(e) => Ok(fail(env, &e.to_string())),
    }
}

/// Which sides have a neighbour to fly into: `[east, west, north, south]`.
#[rustler::nif]
fn set_open(u: Uni, open: Vec<bool>) -> NifResult<()> {
    let mut o = [false; 4];
    for (i, v) in open.into_iter().take(4).enumerate() {
        o[i] = v;
    }
    lock(&u)?.set_open(o);
    Ok(())
}

#[rustler::nif]
fn asleep(u: Uni) -> NifResult<bool> {
    Ok(lock(&u)?.asleep())
}

#[rustler::nif]
fn sleep(u: Uni, now_ms: i64) -> NifResult<()> {
    lock(&u)?.sleep(now_ms);
    Ok(())
}

/// How many world ticks it caught up on.
#[rustler::nif]
fn wake(u: Uni, now_ms: i64) -> NifResult<i64> {
    Ok(lock(&u)?.wake(now_ms))
}

#[rustler::nif]
fn ambient(u: Uni, now_ms: i64) -> NifResult<()> {
    lock(&u)?.ambient(now_ms);
    Ok(())
}

/// Where `user` stands: aboard the ship they flew in on, at `at` if it's
/// ground, else on the home island. `{feet, nil | {ship, feet_aboard}}`.
#[rustler::nif]
fn spawn(u: Uni, user: String, at: Option<Feet>) -> NifResult<(Feet, Option<(u32, Feet)>)> {
    Ok(lock(&u)?.spawn(&user, at))
}

#[rustler::nif]
fn spawn_cows(u: Uni, n: usize) -> NifResult<()> {
    lock(&u)?.spawn_cows(n);
    Ok(())
}

/// `n` woolly sheep on the home island; like cows, they aren't saved, so
/// a universe gets its flock again each time it starts.
#[rustler::nif]
fn spawn_sheep(u: Uni, n: usize) -> NifResult<()> {
    lock(&u)?.spawn_sheep(n);
    Ok(())
}

/// A crop planted `ago_ms` of world time ago (from an older save).
#[rustler::nif]
fn plant_aged(u: Uni, p: Pos, ago_ms: i64) -> NifResult<()> {
    lock(&u)?.plant_aged(p, ago_ms);
    Ok(())
}

// -- doing things

#[rustler::nif]
fn plant(env: Env, u: Uni, p: Pos) -> NifResult<Term> {
    Ok(done(env, lock(&u)?.plant(p)))
}

/// `{:ok, bag}` with the carrot in it.
#[rustler::nif]
fn harvest(env: Env, u: Uni, p: Pos, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.harvest(p, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

#[rustler::nif]
fn crop_at(u: Uni, p: Pos) -> NifResult<Option<u8>> {
    Ok(lock(&u)?.crops.get(&p).map(|c| c.stage))
}

/// Dig the block at `p` (breaking furniture, taking scaffolding down) into
/// the bag: `{:ok, bag}`.
#[rustler::nif]
fn dig(env: Env, u: Uni, user: String, on: u32, p: Pos, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.dig(&user, on, p, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Place one `item` from the bag at `p`, turned `rot`: `{:ok, bag}`.
#[rustler::nif]
fn place(
    env: Env,
    u: Uni,
    on: u32,
    p: Pos,
    item: String,
    rot: u8,
    bag: BagTerm,
) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.place(on, p, &item, rot, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

#[rustler::nif]
fn site_at(u: Uni, on: u32, p: Pos) -> NifResult<Option<u32>> {
    Ok(lock(&u)?.site_at(on, p))
}

#[rustler::nif]
fn furniture_at(u: Uni, on: u32, p: Pos) -> NifResult<Option<u32>> {
    Ok(lock(&u)?.furniture_at(on, p))
}

/// Bag slot `slot` into furniture `id`: `{:ok, bag}`.
#[rustler::nif]
fn stash(env: Env, u: Uni, at: Feet, id: u32, bag: BagTerm, slot: usize) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.stash(at, id, &mut b, slot) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Set bag slot `slot` down at cell `p` of frame `on`: `{:ok, bag}`.
#[rustler::nif]
fn drop_stack(env: Env, u: Uni, on: u32, p: Pos, bag: BagTerm, slot: usize) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.drop_stack(on, p, &mut b, slot) {
        Ok(_) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Furniture `id`'s slot `slot` into the bag: `{:ok, bag}`.
#[rustler::nif]
fn take(env: Env, u: Uni, at: Feet, id: u32, slot: usize, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.take(at, id, slot, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Take hold of furniture: `{:ok, :pocketed | :gripped | :lifted, bag}`.
#[rustler::nif]
fn grab(env: Env, u: Uni, user: String, at: Feet, id: u32, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.grab(&user, at, id, &mut b) {
        Ok(g) => {
            let how = match g {
                Grabbed::Pocketed => pocketed(),
                Grabbed::Gripped => gripped(),
                Grabbed::Lifted => lifted(),
            };
            (ok(), how, bag_out(b)).encode(env)
        }
        Err(e) => fail(env, e),
    })
}

/// Lift the carryable block at `p` out of the world: `{:ok, block_id}`.
#[rustler::nif]
fn pick_block(env: Env, u: Uni, user: String, at: Feet, on: u32, p: Pos) -> NifResult<Term> {
    Ok(match lock(&u)?.pick_block(&user, at, on, p) {
        Ok(id) => (ok(), id).encode(env),
        Err(e) => fail(env, e),
    })
}

#[rustler::nif]
fn pick_cow(env: Env, u: Uni, user: String, at: Feet, id: u32) -> NifResult<Term> {
    Ok(done(env, lock(&u)?.pick_cow(&user, at, id)))
}

/// `user`, at `at`, lifts player `who`, at `their_at` (world feet).
#[rustler::nif]
fn pick_player(env: Env, u: Uni, user: String, at: Feet, who: String, their_at: Feet) -> NifResult<Term> {
    Ok(done(env, lock(&u)?.pick_player(&user, at, &who, their_at)))
}

/// `user`, carried, wiggles: `{:ok, free?}`.
#[rustler::nif]
fn wiggle(env: Env, u: Uni, user: String) -> NifResult<Term> {
    Ok(match lock(&u)?.wiggle(&user) {
        Ok(free) => (ok(), free).encode(env),
        Err(e) => fail(env, e),
    })
}

/// `user` (named `name`), at `at`, goes through door `id`:
/// `{:ok, %{on, at, heading}}`, where they land.
#[rustler::nif]
fn use_door(env: Env, u: Uni, user: String, name: String, at: Feet, id: u32) -> NifResult<Term> {
    Ok(match lock(&u)?.use_door(&user, &name, at, id) {
        Ok(d) => (ok(), door_term(env, d)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Put down what's carried at `p`, turned `rot`.
#[rustler::nif]
fn put_down(env: Env, u: Uni, user: String, on: u32, p: Pos, rot: u8) -> NifResult<Term> {
    Ok(match lock(&u)?.put_down(&user, on, p, rot) {
        Ok(_) => ok().encode(env),
        Err(e) => fail(env, e),
    })
}

/// `user` left: set down what they carried, leave any helm.
#[rustler::nif]
fn release(u: Uni, user: String) -> NifResult<()> {
    lock(&u)?.release(&user);
    Ok(())
}

/// `user`, standing at `at` (world), takes the helm beside them:
/// `{:ok, ship_id}`.
#[rustler::nif]
fn take_helm(env: Env, u: Uni, user: String, at: Feet) -> NifResult<Term> {
    Ok(match lock(&u)?.take_helm(&user, at) {
        Ok(id) => (ok(), id).encode(env),
        Err(e) => fail(env, e),
    })
}

/// True if they were at a helm.
#[rustler::nif]
fn leave_helm(u: Uni, user: String) -> NifResult<bool> {
    Ok(lock(&u)?.leave_helm(&user))
}

/// The pilot asks for `{thrust, turn, lift}`, each -1..1.
#[rustler::nif]
fn steer(env: Env, u: Uni, user: String, helm: Feet) -> NifResult<Term> {
    let h = Helm::new(helm.0, helm.1, helm.2);
    Ok(done(env, lock(&u)?.steer(&user, h)))
}

/// A ship and its cargo (as `departed` gave them) fly in from the
/// neighbour on `from`: `{:ok, ship_id}`.
#[rustler::nif]
fn arrive(env: Env, u: Uni, cargo: String, from: String) -> NifResult<Term> {
    let Some(side) = Side::from_name(&from) else {
        return Ok(fail(env, "bad_side"));
    };
    Ok(match serde_json::from_str::<Cargo>(&cargo) {
        Ok(c) => (ok(), lock(&u)?.arrive(c, side)).encode(env),
        Err(e) => fail(env, &e.to_string()),
    })
}

#[rustler::nif]
fn call_helper(env: Env, u: Uni, user: String, id: u32) -> NifResult<Term> {
    Ok(done(env, lock(&u)?.call_helper(&user, id)))
}

// -- golems (`sim/golems.rs`)

/// Connection `user` is the player `name`.
#[rustler::nif]
fn keeper(u: Uni, user: String, name: String) -> NifResult<()> {
    lock(&u)?.keeper(&user, &name);
    Ok(())
}

/// Who connection `user` is, if they're here.
#[rustler::nif]
fn keeper_name(u: Uni, user: String) -> NifResult<Option<String>> {
    Ok(lock(&u)?.keeper_name(&user).map(str::to_string))
}

#[rustler::nif]
fn has_keeper(u: Uni, name: String) -> NifResult<bool> {
    Ok(lock(&u)?.has_keeper(&name))
}

/// Whose golem `id` is; nil if it isn't one.
#[rustler::nif]
fn golem_owner(u: Uni, id: u32) -> NifResult<Option<String>> {
    Ok(lock(&u)?.golem_owner(id).map(str::to_string))
}

/// Wake golem `item` from the bag at `p`: `{:ok, bag}`.
#[rustler::nif]
fn wake_golem(env: Env, u: Uni, name: String, on: u32, p: Pos, item: String, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.wake_golem(&name, on, p, &item, &mut b) {
        Ok(_) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

#[rustler::nif]
fn bid_golem(env: Env, u: Uni, name: String, at: Feet, id: u32, follow: bool) -> NifResult<Term> {
    Ok(done(env, lock(&u)?.bid_golem(&name, at, id, follow)))
}

/// Pack golem `id` into the bag: `{:ok, bag}`.
#[rustler::nif]
fn pack_golem(env: Env, u: Uni, name: String, at: Feet, id: u32, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.pack_golem(&name, at, id, &mut b) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// Bag slot `slot` into golem `id`, or (`out`) its slot into the bag:
/// `{:ok, bag}`.
#[rustler::nif]
#[allow(clippy::too_many_arguments)]
fn golem_pocket(
    env: Env,
    u: Uni,
    name: String,
    at: Feet,
    id: u32,
    slot: usize,
    out: bool,
    bag: BagTerm,
) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.golem_pocket(&name, at, id, &mut b, slot, out) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// `name`'s following golems, out of this universe: JSON for `put_golems`
/// in another, nil if there are none.
#[rustler::nif]
fn take_golems(u: Uni, name: String) -> NifResult<Option<String>> {
    let going = lock(&u)?.take_golems(&name);
    if going.is_empty() {
        return Ok(None);
    }
    serde_json::to_string(&going).map(Some).map_err(|e| Error::Term(Box::new(e.to_string())))
}

#[rustler::nif]
fn put_golems(env: Env, u: Uni, json: String, at: Feet) -> NifResult<Term> {
    match serde_json::from_str(&json) {
        Ok(golems) => {
            lock(&u)?.put_golems(golems, at);
            Ok(ok().encode(env))
        }
        Err(e) => Ok(fail(env, &e.to_string())),
    }
}

#[rustler::nif]
fn golems_unload(u: Uni, name: String) -> NifResult<()> {
    lock(&u)?.golems_unload(&name);
    Ok(())
}

/// Advance to `now_ms` with players standing where `players` say
/// (`{id, on, {x, y, z}}`). Returns `{cows, moos, ships, helpers, sheep,
/// foes}`: rows of `{id, x, y, z, heading}` for the cows, helpers, sheep and
/// foes (the wilderness's animals) that moved, cows that mooed, and `[id, x, y, z, heading, vx, vy, vz, spin]`
/// for ships.
#[rustler::nif]
#[allow(clippy::type_complexity)]
fn tick(
    u: Uni,
    now_ms: i64,
    players: Vec<WalkerTerm>,
) -> NifResult<(Vec<Row>, Vec<u32>, Vec<Vec<f64>>, Vec<Row>, Vec<Row>, Vec<Row>)> {
    let walkers: Vec<Walker> = players
        .into_iter()
        .map(|(id, on, at)| Walker { id, on, at })
        .collect();
    let out = lock(&u)?.tick(now_ms, &walkers);
    Ok((out.cows, out.moos, out.ships, out.helpers, out.sheep, out.foes))
}

/// Everything that changed since last asked, as `{event, payload}`.
#[rustler::nif]
fn drain<'a>(env: Env<'a>, u: Uni) -> NifResult<Vec<Term<'a>>> {
    let mut s = lock(&u)?;
    let events = s.drain_events();
    Ok(events
        .into_iter()
        .filter_map(|e| event_term(env, &s, e))
        .collect())
}

/// Everything a newcomer needs to see.
#[rustler::nif]
fn snapshot<'a>(env: Env<'a>, u: Uni) -> NifResult<Term<'a>> {
    let s = lock(&u)?;
    let row = |id: u32, x: f64, y: f64, z: f64, h: f64| (id, x, y, z, h);
    let cows: Vec<Row> = s
        .cows
        .iter()
        .map(|c| row(c.id, c.x, c.y, c.z, c.heading))
        .collect();
    let crops: Vec<Term> = s
        .crops
        .iter()
        .map(|(p, c)| {
            map(
                env,
                &[("position", pos(env, *p)), ("stage", c.stage.encode(env))],
            )
        })
        .collect();
    let held: Vec<Term> = s
        .holding()
        .map(|(u, h)| held_term(env, u, Some(h), s.pinned(u).is_some()))
        .collect();
    let mut furn: Vec<&Furniture> = s.furniture.values().collect();
    furn.sort_by_key(|f| f.id);
    let furn: Vec<Term> = furn.into_iter().map(|f| furniture_term(env, f)).collect();
    let sites: Vec<Term> = s.sites.values().map(|x| site_term(env, x)).collect();
    let ships: Vec<Term> = s.ships.iter().map(|x| ship_term(env, x)).collect();
    let flock: Vec<Term> = s
        .sheep
        .iter()
        .map(|sh| {
            let b = &sh.body;
            map(
                env,
                &[
                    ("id", b.id.encode(env)),
                    ("x", b.x.encode(env)),
                    ("y", b.y.encode(env)),
                    ("z", b.z.encode(env)),
                    ("heading", b.heading.encode(env)),
                    ("woolly", sh.woolly.encode(env)),
                ],
            )
        })
        .collect();
    let helpers: Vec<Term> = s
        .helpers
        .iter()
        .map(|h| helper_term(env, h))
        .collect();
    Ok(map(
        env,
        &[
            ("cows", cows.encode(env)),
            ("sheep", flock.encode(env)),
            ("crops", crops.encode(env)),
            ("held", held.encode(env)),
            ("carryable", sim::CARRYABLE.to_vec().encode(env)),
            ("furniture", furn.encode(env)),
            ("sites", sites.encode(env)),
            ("ships", ships.encode(env)),
            ("helpers", helpers.encode(env)),
            ("open", s.open().to_vec().encode(env)),
            ("wild", wild_term(env, &s)),
        ],
    ))
}

fn step_term<'a>(env: Env<'a>, st: &recipes::Step) -> Term<'a> {
    map(
        env,
        &[
            ("id", st.id.encode(env)),
            ("inputs", pairs(env, st.inputs)),
            ("outputs", pairs(env, &[st.output])),
            ("station", opt(env, st.station)),
            ("gesture", st.gesture.name().encode(env)),
            ("stroke", st.gesture.stroke().encode(env)),
            ("to_bag", recipes::to_bag(st).encode(env)),
        ],
    )
}

/// What there is, for clients: furniture kinds (each with its recipe's
/// inputs, and whether it's a station), items, recipe steps, station kinds
/// and gestures.
#[rustler::nif]
fn catalog(env: Env) -> Term {
    let kinds: Vec<Term> = furniture::KINDS
        .iter()
        .map(|k| {
            let recipe = recipes::making(k.name).map_or(&[][..], |s| s.inputs);
            map(
                env,
                &[
                    ("name", k.name.encode(env)),
                    ("size", vec![k.size.0, k.size.1, k.size.2].encode(env)),
                    ("slots", k.slots.encode(env)),
                    ("carriers", k.carriers.encode(env)),
                    ("itemizable", k.itemizable.encode(env)),
                    ("recipe", pairs(env, recipe)),
                    ("station", recipes::is_station(k.name).encode(env)),
                ],
            )
        })
        .collect();
    let items: Vec<Term> = items::ITEMS
        .iter()
        .map(|i| {
            map(
                env,
                &[
                    ("name", i.name.encode(env)),
                    ("stack", i.stack.encode(env)),
                    ("block", opt(env, i.block)),
                    ("furniture", opt(env, i.furniture)),
                    ("damage", opt(env, items::damage(i.name))),
                    ("heals", opt(env, items::food(i.name))),
                    // kept whatever happens in the wilderness
                    ("bound", items::bound(i.name).encode(env)),
                ],
            )
        })
        .collect();
    let steps: Vec<Term> = recipes::STEPS.iter().map(|st| step_term(env, st)).collect();
    let gestures: Vec<&str> = recipes::GESTURES.iter().map(|g| g.name()).collect();
    map(
        env,
        &[
            ("kinds", kinds.encode(env)),
            ("items", items.encode(env)),
            ("bag_slots", items::BAG_SLOTS.encode(env)),
            ("kept_slots", items::KEPT_SLOTS.encode(env)),
            ("recipes", steps.encode(env)),
            ("stations", recipes::STATIONS.encode(env)),
            ("gestures", gestures.encode(env)),
        ],
    )
}

// -- crafting

/// A number from Elixir, integer or float.
fn num(t: Term) -> Option<f64> {
    t.decode::<f64>()
        .ok()
        .or_else(|| t.decode::<i64>().ok().map(|n| n as f64))
}

/// The elements of a 2- or 3-tuple or list.
fn parts(t: Term) -> Option<Vec<Term>> {
    rustler::types::tuple::get_tuple(t)
        .ok()
        .or_else(|| t.decode::<Vec<Term>>().ok())
}

/// A stroke: a list of points, each `{x, y}` or `[x, y]`, integers or
/// floats. Points that aren't are skipped; anything but a list is none.
fn stroke_in(t: Term) -> Option<Vec<(f64, f64)>> {
    let pts: Vec<Term> = t.decode().ok()?;
    Some(
        pts.into_iter()
            .take(recipes::MAX_POINTS)
            .filter_map(|p| {
                let xy = parts(p)?;
                match xy.as_slice() {
                    [x, y] => Some((num(*x)?, num(*y)?)),
                    _ => None,
                }
            })
            .collect(),
    )
}

fn feet_in(t: Term) -> Option<Feet> {
    match parts(t)?.as_slice() {
        [x, y, z] => Some((num(*x)?, num(*y)?, num(*z)?)),
        _ => None,
    }
}

fn tag(t: Term) -> Option<String> {
    t.atom_to_string().ok().or_else(|| t.decode::<String>().ok())
}

/// How heavy furniture finishes: nil, `{:place, on, {x, y, z}, rot}` or
/// `{:carry, on, {x, y, z}}` (feet in frame `on`); tags may be strings.
fn finish_in(t: Term) -> Result<Option<Finish>, &'static str> {
    if t.is_atom() && tag(t).as_deref() == Some("nil") {
        return Ok(None);
    }
    let bad = "bad_finish";
    let xs = rustler::types::tuple::get_tuple(t).map_err(|_| bad)?;
    match (xs.first().and_then(|x| tag(*x)).as_deref(), xs.as_slice()) {
        (Some("place"), [_, on, p, rot]) => {
            let on: u32 = on.decode().map_err(|_| bad)?;
            let (x, y, z) = feet_in(*p).ok_or(bad)?;
            let rot = num(*rot).ok_or(bad)?;
            let p = (x.floor() as i32, y.floor() as i32, z.floor() as i32);
            Ok(Some(Finish::Place(on, p, (rot as i64).rem_euclid(4) as u8)))
        }
        (Some("carry"), [_, on, at]) => {
            let on: u32 = on.decode().map_err(|_| bad)?;
            Ok(Some(Finish::Carry((on, feet_in(*at).ok_or(bad)?))))
        }
        _ => Err(bad),
    }
}

fn crafted_term<'a>(env: Env<'a>, c: &Crafted) -> Term<'a> {
    let how = match (c.furniture, c.carried) {
        (None, _) => "bag",
        (Some(_), false) => "place",
        (Some(_), true) => "carry",
    };
    map(
        env,
        &[
            ("step", c.made.step.encode(env)),
            ("item", c.made.item.encode(env)),
            ("n", c.made.n.encode(env)),
            ("score", c.made.score.encode(env)),
            ("how", how.encode(env)),
            ("furniture", opt(env, c.furniture)),
        ],
    )
}

/// Recipe step `step` on a bag, outside any world (a hand step, or a
/// station step with the player's recorded `stations`): `stroke` is the
/// list of points drawn, 0..1 each way. `{:ok, %{step, item, n, score,
/// how: "bag", furniture: nil}, bag}` or `{:error, reason}`: one of
/// `no_such_step`, `no_station_near`, `missing_ingredients`, `bag_full`,
/// `bad_stroke`, or `place_or_carry` for furniture too big for a bag.
#[rustler::nif]
fn craft<'a>(
    env: Env<'a>,
    step: String,
    stroke: Term<'a>,
    stations: Vec<String>,
    bag: BagTerm,
) -> Term<'a> {
    let Some(pts) = stroke_in(stroke) else {
        return fail(env, "bad_stroke");
    };
    let near: Vec<&str> = stations.iter().map(String::as_str).collect();
    let mut b = bag_in(bag);
    match recipes::craft(&step, &pts, &near, &mut b) {
        Ok(made) => {
            let c = Crafted {
                made,
                furniture: None,
                carried: false,
            };
            (ok(), crafted_term(env, &c), bag_out(b)).encode(env)
        }
        Err(e) => fail(env, e),
    }
}

/// Recipe step `step` by `user` in this universe, as `craft`, and for
/// furniture too big for a bag finished as `how` says (`finish_in`): built
/// there (`how: "place"`) or in their arms (`"carry"`), its id in
/// `furniture`. Further errors: `place_or_carry` (no `how`), `bad_finish`,
/// `occupied`, `edge_of_the_world`, `hands_full`, `carried`.
#[rustler::nif]
#[allow(clippy::too_many_arguments)]
fn craft_at<'a>(
    env: Env<'a>,
    u: Uni,
    user: String,
    step: String,
    stroke: Term<'a>,
    stations: Vec<String>,
    how: Term<'a>,
    bag: BagTerm,
) -> NifResult<Term<'a>> {
    let Some(pts) = stroke_in(stroke) else {
        return Ok(fail(env, "bad_stroke"));
    };
    let finish = match finish_in(how) {
        Ok(f) => f,
        Err(e) => return Ok(fail(env, e)),
    };
    let near: Vec<&str> = stations.iter().map(String::as_str).collect();
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.craft(&user, &step, &pts, &near, finish, &mut b) {
        Ok(c) => (ok(), crafted_term(env, &c), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// The station kinds in reach of feet `at` in frame `on`, as the tick
/// works them out for each player.
#[rustler::nif]
fn stations_near(u: Uni, on: u32, at: Feet) -> NifResult<Vec<String>> {
    Ok(lock(&u)?
        .stations_near(on, at)
        .into_iter()
        .map(String::from)
        .collect())
}

/// The station kinds `user` was found in reach of on the last tick.
#[rustler::nif]
fn access(u: Uni, user: String) -> NifResult<Vec<String>> {
    Ok(lock(&u)?.access(&user).into_iter().map(String::from).collect())
}

/// Where `user` is stuck, overencumbered: nil, or `{on, {x, y, z}}` (feet
/// in frame `on`). Their moves should be refused while it isn't nil.
#[rustler::nif]
fn pinned(u: Uni, user: String) -> NifResult<Option<(u32, Feet)>> {
    Ok(lock(&u)?.pinned(&user))
}

/// `user`, at feet `at` in frame `on`, breaks furniture they hold (`target`
/// nil, or its id), empty furniture in reach, or an unfinished blueprint in
/// reach: `{:ok, %{returned: [[item, n]], sack: id | nil}, bag}`, the sack
/// holding what didn't fit the bag, at their feet.
#[rustler::nif]
fn break_furniture(
    env: Env,
    u: Uni,
    user: String,
    on: u32,
    at: Feet,
    target: Option<u32>,
    bag: BagTerm,
) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.break_apart(&user, on, at, target, &mut b) {
        Ok(Broken { back, sack }) => {
            let r = map(env, &[("returned", pairs(env, &back)), ("sack", opt(env, sack))]);
            (ok(), r, bag_out(b)).encode(env)
        }
        Err(e) => fail(env, e),
    })
}

/// Shear sheep `id` from feet `at` (world): `{:ok, wool, bag}`.
#[rustler::nif]
fn shear(env: Env, u: Uni, at: Feet, id: u32, bag: BagTerm) -> NifResult<Term> {
    let mut b = bag_in(bag);
    Ok(match lock(&u)?.shear(at, id, &mut b) {
        Ok(n) => (ok(), n, bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    })
}

/// A new player's bag.
#[rustler::nif]
fn starter_bag() -> BagTerm {
    bag_out(items::starter_bag())
}

/// Add `n` of `item` to a bag: `{bag, didnt_fit}`.
#[rustler::nif]
fn bag_add(bag: BagTerm, item: String, n: u16) -> (BagTerm, u16) {
    let mut b = bag_in(bag);
    let left = items::add(&mut b, &item, n);
    (bag_out(b), left)
}

/// Take `n` of `item` from a bag, all or nothing: `{:ok, bag}` or
/// `{:error, "not_enough"}`. Unknown items are `"no_such_item"`.
#[rustler::nif]
fn bag_take<'a>(env: Env<'a>, bag: BagTerm, item: String, n: u16) -> Term<'a> {
    if items::info(&item).is_none() {
        return fail(env, "no_such_item");
    }
    let mut b = bag_in(bag);
    if n == 0 || !items::take(&mut b, &item, n) {
        return fail(env, "not_enough");
    }
    (ok(), bag_out(b)).encode(env)
}

/// Put `n` of `item` in a bag, all or nothing: `{:ok, bag}` or
/// `{:error, "no_room"}`.
#[rustler::nif]
fn bag_give<'a>(env: Env<'a>, bag: BagTerm, item: String, n: u16) -> Term<'a> {
    if items::info(&item).is_none() {
        return fail(env, "no_such_item");
    }
    let mut b = bag_in(bag);
    if items::room_for(&b, &item) < n as u32 {
        return fail(env, "no_room");
    }
    items::add(&mut b, &item, n);
    (ok(), bag_out(b)).encode(env)
}

/// Move bag slot `from` to `to` (merging like stacks, else swapping):
/// `{:ok, bag}` or `{:error, reason}`.
#[rustler::nif]
fn bag_arrange<'a>(env: Env<'a>, bag: BagTerm, from: usize, to: usize) -> Term<'a> {
    let mut b = bag_in(bag);
    match items::arrange(&mut b, from, to) {
        Ok(()) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    }
}

/// Take `n` off bag slot `slot` into empty slot `to` (or the first free,
/// if `to` is nil): `{:ok, bag}` or `{:error, reason}`.
#[rustler::nif]
fn bag_split<'a>(env: Env<'a>, bag: BagTerm, slot: usize, n: u32, to: Option<usize>) -> Term<'a> {
    let mut b = bag_in(bag);
    match items::split(&mut b, slot, n, to) {
        Ok(_) => (ok(), bag_out(b)).encode(env),
        Err(e) => fail(env, e),
    }
}

/// Put `n` marbles in a bag, topping up its bags of them first, all or
/// nothing: `{:ok, bag}` or `{:error, "no_room"}`.
#[rustler::nif]
fn bag_add_marbles<'a>(env: Env<'a>, bag: BagTerm, n: u32) -> Term<'a> {
    let mut b = bag_in(bag);
    if n == 0 || items::room_for_marbles(&b) < n as u64 {
        return fail(env, "no_room");
    }
    items::add_marbles(&mut b, n);
    (ok(), bag_out(b)).encode(env)
}

/// An Argon2id PHC string for `password`.
#[rustler::nif(schedule = "DirtyCpu")]
fn hash_password<'a>(env: Env<'a>, password: String) -> Term<'a> {
    match secret::hash(&password) {
        Ok(h) => (ok(), h).encode(env),
        Err(e) => fail(env, &e),
    }
}

#[rustler::nif(schedule = "DirtyCpu")]
fn verify_password(password: String, hash: String) -> bool {
    secret::verify(&password, &hash)
}

/// As long as a verify takes, for no account at all.
#[rustler::nif(schedule = "DirtyCpu")]
fn no_user_verify(password: String) -> bool {
    secret::waste_time(&password);
    false
}

/// Put picture `of` (or, `live`, the person `of`) on the blank canvas `id`, for good: `:ok` or
/// `{:error, reason}`.
#[rustler::nif]
fn paint<'a>(env: Env<'a>, u: Uni, on: u32, at: Feet, id: u32, of: u64, live: bool) -> NifResult<Term<'a>> {
    Ok(match lock(&u)?.paint(on, at, id, of, live) {
        Ok(()) => ok().encode(env),
        Err(e) => fail(env, e),
    })
}

/// A picture's bytes, small enough to paint in the world (`picture.rs`):
/// `%{w, h, ms, colors, frames}`, or nil if it can't be read.
#[rustler::nif(schedule = "DirtyCpu")]
fn shrink_picture<'a>(env: Env<'a>, data: rustler::Binary, side: u32) -> Term<'a> {
    // a decoder's own bug shouldn't be worse than a picture we can't read
    let small = std::panic::catch_unwind(|| picture::shrink(data.as_slice(), side)).ok().flatten();
    opt(
        env,
        small.map(|s| {
            map(
                env,
                &[
                    ("w", s.w.encode(env)),
                    ("h", s.h.encode(env)),
                    ("ms", s.ms.encode(env)),
                    ("colors", s.colors.encode(env)),
                    ("frames", s.frames.encode(env)),
                ],
            )
        }),
    )
}

rustler::init!("Elixir.Sosh.Universe");
