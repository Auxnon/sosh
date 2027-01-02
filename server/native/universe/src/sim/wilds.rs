//! What goes on in a wilderness (`wild` makes its land): the animals in it,
//! how people fare against them, and the great beast.
//!
//! Animals live where the land put them, one lot to a chunk column, made
//! when it is. Elk mind their own business until someone's too close; boars
//! and giant serpents don't. Each draws back before it strikes (`windup`),
//! so a strike can be stepped away from. Nothing small comes near the
//! balloon home.
//!
//! `BEAST_MS` after people arrive the great beast does, from just out of
//! sight, and goes for whoever is nearest, faster than they walk and
//! straight through trees and walls. Killed, somehow, there's another as
//! long after.
//!
//! People start with `HEALTH`, and get it back slowly when left alone or by
//! eating. What becomes of someone who dies is up to the caller
//! (`Event::Died`).

use std::collections::{HashMap, HashSet};

use super::*;
use crate::wild::{self, BALLOON_AT, START, START_Z};

/// How long the great beast takes to arrive: six minutes.
pub const BEAST_MS: i64 = 360_000;
/// Someone's health, whole.
pub const HEALTH: u32 = 100;
/// Chunk columns round everyone that are kept made: past what clients draw.
const NEAR: i32 = 3;
/// Health comes back this fast, once nothing has hurt them for a while.
const MEND: f64 = 2.0;
const MEND_AFTER_MS: i64 = 6_000;
/// Between someone's blows.
const SWING_MS: i64 = 350;
/// An arm's reach, from feet to an animal's edge.
const ARM: f64 = 2.4;
/// Animals but the beast keep this far from where people land.
const HAVEN: f64 = 9.0;
/// How near the balloon home's keeper someone has to be to leave with them.
const BOARD: f64 = 5.0;
/// Animals further than this from everyone stand still.
const ASLEEP: f64 = 48.0;
/// Most animals at once.
const FOES: usize = 80;

pub struct Kind {
    pub name: &'static str,
    pub hp: u32,
    hit: u32,
    speed: f64,
    /// How near someone has to come for it to go for them.
    sight: f64,
    /// How far they have to get for it to lose interest.
    gives_up: f64,
    /// From its edge.
    reach: f64,
    radius: f64,
    windup_ms: i64,
    rest_ms: i64,
    /// (item, at least, at most, how often)
    loot: &'static [(&'static str, u16, u16, f64)],
}

const ELK: Kind = Kind {
    name: "elk",
    hp: 16,
    hit: 16,
    speed: 3.8,
    sight: 3.6,
    gives_up: 16.0,
    reach: 1.0,
    radius: 0.6,
    windup_ms: 600,
    rest_ms: 1300,
    loot: &[("meat", 2, 3, 1.0), ("hide", 1, 2, 1.0), ("sword", 1, 1, 0.02)],
};
const BOAR: Kind = Kind {
    name: "boar",
    hp: 9,
    hit: 10,
    speed: 4.0,
    sight: 8.0,
    gives_up: 15.0,
    reach: 0.7,
    radius: 0.5,
    windup_ms: 400,
    rest_ms: 1000,
    loot: &[("meat", 1, 2, 1.0), ("hide", 0, 1, 1.0), ("fang", 1, 1, 0.35), ("sword", 1, 1, 0.02)],
};
const SERPENT: Kind = Kind {
    name: "serpent",
    hp: 30,
    hit: 24,
    speed: 3.0,
    sight: 10.0,
    gives_up: 18.0,
    reach: 1.7,
    radius: 0.7,
    windup_ms: 700,
    rest_ms: 1500,
    loot: &[("fang", 1, 2, 1.0), ("hide", 1, 2, 1.0), ("sword", 1, 1, 0.08)],
};
const GREAT: Kind = Kind {
    name: "great_beast",
    hp: 700,
    hit: 60,
    speed: 4.9,
    sight: f64::INFINITY,
    gives_up: f64::INFINITY,
    reach: 1.6,
    radius: 1.6,
    windup_ms: 700,
    rest_ms: 1400,
    loot: &[("horn", 1, 1, 1.0), ("sword", 1, 1, 1.0), ("fang", 4, 6, 1.0), ("hide", 6, 8, 1.0), ("meat", 8, 12, 1.0)],
};

/// Harmless, and quick only in bursts: it hops off when someone's close, then
/// sits a while, which is when to catch it (`Sim::catch`).
const FROG: Kind = Kind {
    name: "frog",
    hp: 1,
    hit: 0,
    speed: 4.2,
    sight: 2.6,
    gives_up: 0.0,
    reach: 0.0,
    radius: 0.3,
    windup_ms: 0,
    rest_ms: 1800,
    loot: &[],
};
/// Most frogs at once.
const FROGS: usize = 40;

pub struct Foe {
    pub id: u32,
    pub kind: &'static Kind,
    pub x: f64,
    pub y: f64,
    pub z: f64,
    vz: f64,
    pub heading: f64,
    pub hp: u32,
    home: (f64, f64),
    wander: Option<(f64, f64)>,
    idle_until_ms: i64,
    /// Who it's after.
    prey: Option<String>,
    /// Drawn back: when the blow lands.
    lands_ms: Option<i64>,
    rests_until_ms: i64,
    /// Going round something: until when, and which way.
    round: (i64, f64),
    sent: Option<(f64, f64, f64, f64)>,
}

struct Vital {
    hp: f64,
    hurt_ms: i64,
    swung_ms: i64,
    /// What they were last told.
    said: u32,
}

impl Vital {
    fn new() -> Self {
        Vital {
            hp: HEALTH as f64,
            hurt_ms: i64::MIN / 2,
            swung_ms: i64::MIN / 2,
            said: HEALTH,
        }
    }
}

pub struct Wild {
    pub foes: Vec<Foe>,
    vitals: HashMap<String, Vital>,
    /// Until the great beast arrives; None while it's here.
    pub beast_in_ms: Option<i64>,
    explored: HashSet<(i32, i32)>,
}

/// What a blow did.
#[derive(Clone, Debug, PartialEq)]
pub struct Struck {
    pub damage: u32,
    pub hp: u32,
    /// What it left, if that killed it.
    pub loot: Option<Vec<(String, u16)>>,
}

/// Blocks of the wilderness nobody can dig: the balloon home and its
/// mooring, and the very bottom.
pub fn held_fast(p: Pos) -> bool {
    p.2 <= wild::BOTTOM || wild::of_balloon(p)
}

type Feet = [(String, f64, f64, f64)];

impl Sim {
    /// A wilderness grown from `seed`: the start's clearing, with the
    /// balloon home and its keeper.
    pub fn wilderness(seed: u64, stage_ms: i64) -> Self {
        let mut s = Sim::empty(stage_ms, seed ^ 0x5eed);
        s.terrain = Terrain::wild(seed);
        s.wild = Some(Wild {
            foes: Vec::new(),
            vitals: HashMap::new(),
            beast_in_ms: Some(BEAST_MS),
            explored: HashSet::new(),
        });
        let at = (BALLOON_AT.0 as f64 - 2.0, BALLOON_AT.1 as f64 + 1.0, START_Z as f64);
        let id = s.new_id();
        s.helpers.push(Helper {
            id,
            name: "Wick",
            x: at.0,
            y: at.1,
            z: at.2,
            vz: 0.0,
            heading: std::f64::consts::PI,
            home: at,
            task: Task::Idle,
            task_ms: 0,
            sent: None,
            pen: None,
            golem: None,
        });
        s
    }

    pub(super) fn explored(&self) -> Vec<(i32, i32)> {
        let mut out: Vec<_> = self
            .wild
            .iter()
            .flat_map(|w| w.explored.iter().copied())
            .collect();
        out.sort_unstable();
        out
    }

    pub(super) fn set_explored(&mut self, explored: Vec<(i32, i32)>) {
        if let Some(w) = self.wild.as_mut() {
            w.explored = explored.into_iter().collect();
        }
    }

    /// Everyone left, and now someone's back: the beast lost interest
    /// meanwhile, and is as far off as ever.
    pub(super) fn calm(&mut self) {
        let Some(w) = self.wild.as_mut() else {
            return;
        };
        w.beast_in_ms = Some(BEAST_MS);
        w.vitals.clear();
        for f in w.foes.iter().filter(|f| f.kind.name == GREAT.name) {
            self.events.push(Event::FoeGone(f.id, false));
        }
        w.foes.retain(|f| f.kind.name != GREAT.name);
        self.events.push(Event::Beast(Some(BEAST_MS)));
    }

    /// `user` lands (or is back at `at`, if that's still ground), whole.
    pub(super) fn enter_wild(&mut self, user: &str, at: Option<(f64, f64, f64)>) -> (f64, f64, f64) {
        self.explore(START.0 as f64, START.1 as f64);
        if let Some(w) = self.wild.as_mut() {
            w.vitals.insert(user.to_string(), Vital::new());
        }
        if let Some((x, y, z)) = at {
            self.explore(x, y);
            if let Some(g) = self.terrain.ground(x, y, z + 0.5) {
                if (g - z).abs() < 1.5 && self.terrain.walkable(x, y, g) {
                    return (x, y, g);
                }
            }
        }
        let (dx, dy) = (self.rng.next() * 4.0 - 3.0, self.rng.next() * 4.0 - 2.0);
        let (x, y, z) = (START.0 as f64 + dx, START.1 as f64 + dy, START_Z as f64);
        // someone may have built there
        if self.terrain.walkable(x, y, z) {
            (x, y, self.terrain.ground(x, y, z).unwrap_or(z))
        } else {
            (START.0 as f64, START.1 as f64, z)
        }
    }

    pub(super) fn leave_wild(&mut self, user: &str) {
        if let Some(w) = self.wild.as_mut() {
            w.vitals.remove(user);
        }
    }

    /// Everyone's health, for a newcomer.
    pub fn healths(&self) -> Vec<(&str, u32)> {
        self.wild
            .iter()
            .flat_map(|w| w.vitals.iter().map(|(u, v)| (u.as_str(), v.hp.ceil() as u32)))
            .collect()
    }

    /// Is `at` close enough to the balloon home to leave on it?
    pub fn by_balloon(&self, at: (f64, f64, f64)) -> bool {
        self.wild.is_some()
            && (at.0 - BALLOON_AT.0 as f64).hypot(at.1 - BALLOON_AT.1 as f64) <= BOARD
    }

    /// Make the land round (x, y), and put out what lives and lies in it.
    fn explore(&mut self, x: f64, y: f64) {
        for (cx, cy) in self.terrain.ensure_near(x, y, NEAR) {
            let Some(lot) = self.terrain.gen.as_ref().map(|g| g.lot(cx, cy)) else {
                return;
            };
            let from_start = |p: (i32, i32)| ((p.0 - START.0) as f64).hypot((p.1 - START.1) as f64);
            let away = from_start(lot.foe_at);
            if away > HAVEN + 6.0 && lot.foe < 0.4 {
                let kind = if lot.foe_kind < 0.18 && away > 36.0 {
                    &SERPENT
                } else if lot.foe_kind < 0.6 {
                    &BOAR
                } else {
                    &ELK
                };
                self.put_foe(kind, lot.foe_at.0 as f64, lot.foe_at.1 as f64);
            }
            for &(x, y) in &lot.frogs {
                self.put_foe(&FROG, x as f64, y as f64);
            }
            let first = self.wild.as_mut().is_some_and(|w| w.explored.insert((cx, cy)));
            if first && lot.loot < 0.16 && from_start(lot.loot_at) > 8.0 {
                self.put_loot(lot.loot_at, lot.loot_kind);
            }
        }
    }

    /// A sack somebody left, with something in it by `roll`.
    fn put_loot(&mut self, at: (i32, i32), roll: f64) {
        let n = |k: f64| (self.terrain.gen.as_ref().map_or(0.0, |g| g.lot(at.0, at.1).loot) * k) as u32;
        let (item, count) = if roll < 0.4 {
            ("stick".to_string(), 2 + n(4.0) as u16)
        } else if roll < 0.68 {
            ("berries".to_string(), 2 + n(4.0) as u16)
        } else if roll < 0.9 {
            (items::marble_bag(15 + n(60.0)), 1)
        } else if roll < 0.97 {
            ("spear".to_string(), 1)
        } else {
            ("sword".to_string(), 1)
        };
        let Some(g) = self.bare(at.0, at.1) else {
            return;
        };
        let p = (at.0, at.1, g);
        if self.terrain.get(p.0, p.1, p.2) != Some(AIR) {
            return;
        }
        let id = self.new_id();
        let mut f = Furniture::new(id, furniture::kind("sack").expect("sacks exist"), p, 0);
        f.slots = vec![Some(items::Stack { item, n: count })];
        self.put_furniture(f);
        self.events.push(Event::Furniture(id));
    }

    /// The height of the land itself at (x, y), whatever stands on it.
    fn bare(&self, x: i32, y: i32) -> Option<i32> {
        self.terrain.gen.as_ref().map(|g| g.height(x, y))
    }

    /// Put an animal at (x, y), if there's room to stand there.
    fn put_foe(&mut self, kind: &'static Kind, x: f64, y: f64) -> Option<u32> {
        // on the ground, not up a tree
        let z = self.bare(cell(x), cell(y))? as f64;
        self.put_foe_at(kind, x, y, z)
    }

    fn put_foe_at(&mut self, kind: &'static Kind, x: f64, y: f64, z: f64) -> Option<u32> {
        let frog = kind.name == FROG.name;
        let alike = |f: &&Foe| (f.kind.name == FROG.name) == frog;
        let most = if frog { FROGS } else { FOES };
        if self.wild.as_ref()?.foes.iter().filter(alike).count() >= most {
            return None;
        }
        if !self.terrain.walkable(x, y, z) {
            return None;
        }
        let id = self.new_id();
        let heading = self.rng.next() * std::f64::consts::TAU;
        self.wild.as_mut()?.foes.push(Foe {
            id,
            kind,
            x,
            y,
            z,
            vz: 0.0,
            heading,
            hp: kind.hp,
            home: (x, y),
            wander: None,
            idle_until_ms: 0,
            prey: None,
            lands_ms: None,
            rests_until_ms: 0,
            round: (0, 1.0),
            sent: None,
        });
        self.events.push(Event::Foe(id));
        Some(id)
    }

    /// Any animal by name, for tests.
    #[cfg(test)]
    pub fn put_foe_named(&mut self, name: &str, x: f64, y: f64) -> u32 {
        let kind = [&ELK, &BOAR, &SERPENT, &GREAT, &FROG]
            .into_iter()
            .find(|k| k.name == name)
            .unwrap();
        let z = self.terrain.ground(x, y, 5.0).unwrap();
        self.put_foe_at(kind, x, y, z).unwrap()
    }

    pub fn foe(&self, id: u32) -> Option<&Foe> {
        self.wild.as_ref()?.foes.iter().find(|f| f.id == id)
    }

    /// A tick of it all: land round everyone, animals, health, the beast.
    pub(super) fn step_wild(&mut self, now_ms: i64, dt: f64, elapsed: i64, feet: &Feet, out: &mut TickOut) {
        if self.wild.is_none() {
            return;
        }
        for (_, x, y, _) in feet {
            self.explore(*x, *y);
        }
        let Some(mut w) = self.wild.take() else {
            return;
        };
        for (id, ..) in feet {
            w.vitals.entry(id.clone()).or_insert_with(Vital::new);
        }
        let alive: Vec<(String, f64, f64, f64)> = feet
            .iter()
            .filter(|(id, ..)| w.vitals.get(id).is_some_and(|v| v.hp > 0.0))
            .cloned()
            .collect();
        // golems are as good as people to an animal
        let prey: Vec<_> = alive.iter().cloned().chain(self.golem_feet()).collect();
        for f in w.foes.iter_mut() {
            if let Some(prey) = self.step_foe(f, now_ms, dt, &prey) {
                if let Some(id) = golems::of_prey(&prey) {
                    self.hurt_golem(id, f.kind.hit);
                } else if let Some(v) = w.vitals.get_mut(&prey).filter(|v| v.hp > 0.0) {
                    v.hp = (v.hp - f.kind.hit as f64).max(0.0);
                    v.hurt_ms = now_ms;
                    v.said = v.hp.ceil() as u32;
                    self.events.push(Event::Health(prey.clone(), v.said, true));
                    if v.hp <= 0.0 {
                        self.events.push(Event::Died(prey));
                    }
                }
            }
            if moved(&mut f.sent, (f.x, f.y, f.z, f.heading)) {
                out.foes.push((f.id, f.x, f.y, f.z, f.heading));
            }
        }
        for (id, ..) in &alive {
            let Some(v) = w.vitals.get_mut(id) else {
                continue;
            };
            let whole = HEALTH as f64;
            if v.hp > 0.0 && v.hp < whole && now_ms - v.hurt_ms > MEND_AFTER_MS {
                v.hp = (v.hp + MEND * dt).min(whole);
                let hp = v.hp.ceil() as u32;
                // in steps: nobody needs to hear of every point
                if hp >= v.said + 4 || (hp == HEALTH && v.said != hp) {
                    v.said = hp;
                    self.events.push(Event::Health(id.clone(), hp, false));
                }
            }
        }
        let mut due = false;
        if let (Some(t), false) = (w.beast_in_ms.as_mut(), alive.is_empty()) {
            *t -= elapsed;
            due = *t <= 0;
        }
        self.wild = Some(w);
        if due {
            self.loose_beast(&alive);
        }
    }

    /// The great beast, from just out of sight of someone.
    fn loose_beast(&mut self, feet: &Feet) {
        let n = (self.rng.next() * feet.len() as f64) as usize;
        let Some((_, px, py, _)) = feet.get(n).cloned() else {
            return;
        };
        // it's coming whatever the animals already here
        if let Some(w) = self.wild.as_mut() {
            let mut n = 0;
            w.foes.retain(|f| {
                n += (f.kind.name != FROG.name) as usize;
                n < FOES || f.kind.name == FROG.name
            });
        }
        for go in 0..48 {
            let a = self.rng.next() * std::f64::consts::TAU;
            let d = 26.0 - go as f64 * 0.3;
            if self.put_foe(&GREAT, (px + a.cos() * d).round(), (py + a.sin() * d).round()).is_some() {
                if let Some(w) = self.wild.as_mut() {
                    w.beast_in_ms = None;
                }
                self.events.push(Event::Beast(None));
                return;
            }
        }
    }

    /// One animal's tick. Whoever its blow just landed on, if anyone.
    fn step_foe(&mut self, f: &mut Foe, now_ms: i64, dt: f64, feet: &Feet) -> Option<String> {
        let k = f.kind;
        let great = k.name == GREAT.name;
        let far = |p: &(String, f64, f64, f64)| (p.1 - f.x).hypot(p.2 - f.y);
        let haven = |x: f64, y: f64| {
            !great && (x - START.0 as f64).hypot(y - START.1 as f64) < HAVEN
        };
        let nearest = feet
            .iter()
            .filter(|p| !haven(p.1, p.2))
            .map(|p| (far(p), p))
            .min_by(|a, b| a.0.total_cmp(&b.0));
        if feet.iter().all(|p| far(p) > ASLEEP) {
            return None;
        }

        if k.name == FROG.name {
            let scare = feet.iter().map(|p| (far(p), p)).min_by(|a, b| a.0.total_cmp(&b.0));
            self.step_frog(f, now_ms, dt, scare.map(|(d, p)| (d, p.1, p.2)));
            return None;
        }

        // who it's after: whoever it was, till they get away; the beast, and
        // anything with nobody in mind, the nearest it can see
        let kept = f.prey.as_ref().and_then(|id| feet.iter().find(|p| p.0 == *id));
        let kept = kept.filter(|p| !great && !haven(p.1, p.2) && far(p) <= k.gives_up);
        let prey = kept.or(nearest.filter(|(d, _)| *d <= k.sight).map(|(_, p)| p)).cloned();
        if prey.is_none() {
            f.lands_ms = None;
        }
        f.prey = prey.as_ref().map(|p| p.0.clone());

        let Some((id, px, py, pz)) = prey else {
            self.roam(f, now_ms, dt);
            return None;
        };
        let (dx, dy) = (px - f.x, py - f.y);
        let d = dx.hypot(dy);
        let level = (pz - f.z).abs() < if great { 4.5 } else { 2.2 };
        let reach = k.radius + k.reach;
        let want = dy.atan2(dx);
        if let Some(t) = f.lands_ms {
            if now_ms < t {
                return None;
            }
            f.lands_ms = None;
            f.rests_until_ms = now_ms + k.rest_ms;
            // stepped back in time, or round its side?
            let facing = angle_diff(f.heading, want).abs() < 1.1 || d < k.radius;
            return (level && facing && d <= reach + 0.5).then_some(id);
        }
        let turn = angle_diff(f.heading, want);
        if d <= reach && level && turn.abs() < 0.5 && now_ms >= f.rests_until_ms {
            f.lands_ms = Some(now_ms + k.windup_ms);
            self.events.push(Event::FoeStrike(f.id));
            return None;
        }
        let max = 5.0 * dt;
        f.heading = wrap(f.heading + turn.clamp(-max, max));
        if d > reach * 0.8 {
            // round whatever it just walked into, for a moment
            let way = if now_ms < f.round.0 { want + f.round.1 } else { want };
            if great {
                self.trample(f, pz);
            }
            // spent after a blow, it only follows slowly
            let speed = if now_ms < f.rests_until_ms { k.speed * 0.4 } else { k.speed };
            let step = (speed * dt).min(d);
            if self.step_to(f, way, step, dt) && now_ms >= f.round.0 {
                let side = if self.rng.next() < 0.5 { 1.3 } else { -1.3 };
                f.round = (now_ms + 700, side);
            }
        }
        None
    }

    /// A frog's tick: a leap or two away from whoever's near (`scare`: how
    /// far off, and where), then it has to get its breath back.
    fn step_frog(&mut self, f: &mut Foe, now_ms: i64, dt: f64, scare: Option<(f64, f64, f64)>) {
        let k = f.kind;
        if now_ms < f.round.0 {
            self.step_to(f, f.heading, k.speed * dt, dt);
            return;
        }
        match scare.filter(|s| s.0 < k.sight) {
            Some((_, x, y)) if now_ms >= f.rests_until_ms => {
                let away = (f.y - y).atan2(f.x - x);
                f.heading = wrap(away + self.rng.next() * 1.6 - 0.8);
                f.round.0 = now_ms + 500;
                f.rests_until_ms = now_ms + 500 + k.rest_ms;
                f.wander = None;
                f.home = (f.x, f.y);
            }
            // sat still, hoping not to be seen
            Some(_) => {}
            None => self.roam(f, now_ms, dt),
        }
    }

    /// With nobody to chase, it ambles about where it lives.
    fn roam(&mut self, f: &mut Foe, now_ms: i64, dt: f64) {
        let Some((tx, ty)) = f.wander else {
            if now_ms >= f.idle_until_ms {
                let (a, r) = (
                    self.rng.next() * std::f64::consts::TAU,
                    self.rng.next().sqrt() * 7.0,
                );
                f.wander = Some((f.home.0 + a.cos() * r, f.home.1 + a.sin() * r));
                f.idle_until_ms = now_ms + 6_000;
            }
            return;
        };
        let (dx, dy) = (tx - f.x, ty - f.y);
        let d = dx.hypot(dy);
        if d < 0.3 || now_ms >= f.idle_until_ms {
            f.wander = None;
            f.idle_until_ms = now_ms + 1500 + (self.rng.next() * 4000.0) as i64;
            return;
        }
        let want = dy.atan2(dx);
        let turn = angle_diff(f.heading, want);
        let max = 3.0 * dt;
        f.heading = wrap(f.heading + turn.clamp(-max, max));
        if turn.abs() < 0.8 && self.step_to(f, f.heading, (1.1 * dt).min(d), dt) {
            f.wander = None;
        }
    }

    /// Walk `step` towards `way`; true if something was in it.
    fn step_to(&self, f: &mut Foe, way: f64, step: f64, dt: f64) -> bool {
        let mut body = (f.x, f.y, f.z, f.vz);
        let blocked = move_body(&self.terrain, &mut body, way.cos() * step, way.sin() * step, dt);
        (f.x, f.y, f.z, f.vz) = body;
        blocked
    }

    /// The beast goes through things: whatever stands in the cells about it
    /// is flattened, as high as whoever it's after has climbed.
    fn trample(&mut self, f: &Foe, up_to: f64) {
        let (cx, cy, z) = (cell(f.x), cell(f.y), f.z.round() as i32);
        let top = (up_to.ceil() as i32 + 1).clamp(z + 4, wild::WILD_Z.1);
        for y in cy - 2..=cy + 2 {
            for x in cx - 2..=cx + 2 {
                if (x as f64 - f.x).hypot(y as f64 - f.y) > 2.2 {
                    continue;
                }
                // over a step in the ground, not through it
                for z in z + 1..top {
                    let p = (x, y, z);
                    match self.terrain.get(x, y, z) {
                        None | Some(AIR) | Some(WATER) => {}
                        Some(_) if held_fast(p) => {}
                        Some(FURNITURE) => {
                            if let Some(id) = self.furniture_at(0, p) {
                                self.remove_furniture(id);
                            }
                        }
                        Some(SCAFFOLD) => {}
                        Some(_) => self.set_block(0, p, AIR),
                    }
                }
            }
        }
    }

    // -- what people do about it

    /// `user`, at `at`, hits animal `id` with the best weapon in `bag`. Dead,
    /// what it leaves goes in the bag, or a sack where it stood.
    pub fn strike(&mut self, user: &str, at: (f64, f64, f64), id: u32, bag: &mut Bag) -> R<Struck> {
        let now = self.last_ms.unwrap_or(0);
        let (damage, reach) = items::weapon_in(bag);
        let mut w = self.wild.take().ok_or("nothing_there")?;
        let r = (|| {
            let v = w.vitals.get_mut(user).filter(|v| v.hp > 0.0).ok_or("not_in_world")?;
            let f = w.foes.iter_mut().find(|f| f.id == id && f.kind.name != FROG.name);
            let f = f.ok_or("nothing_there")?;
            let (dx, dy) = (f.x - at.0, f.y - at.1);
            let d = dx.hypot(dy);
            if d > ARM + reach + f.kind.radius || (f.z - at.2).abs() > 3.5 {
                return Err("out_of_reach");
            }
            if now - v.swung_ms < SWING_MS {
                return Err("too_soon");
            }
            v.swung_ms = now;
            f.hp = f.hp.saturating_sub(damage);
            f.prey = Some(user.to_string());
            // it's knocked back a little, unless it's the beast
            if f.kind.name != GREAT.name && f.hp > 0 && d > 0.01 {
                self.step_to(f, dy.atan2(dx), 0.35, 0.0);
            }
            Ok((f.hp, f.kind, (f.x, f.y, f.z)))
        })();
        let (hp, kind, spot) = match r {
            Ok(x) => x,
            Err(e) => {
                self.wild = Some(w);
                return Err(e);
            }
        };
        if hp > 0 {
            self.wild = Some(w);
            self.events.push(Event::Foe(id));
            return Ok(Struck { damage, hp, loot: None });
        }
        w.foes.retain(|f| f.id != id);
        if kind.name == GREAT.name {
            w.beast_in_ms = Some(BEAST_MS);
            self.events.push(Event::Beast(Some(BEAST_MS)));
        }
        self.wild = Some(w);
        self.events.push(Event::FoeGone(id, true));
        let mut loot = Vec::new();
        for &(item, lo, hi, often) in kind.loot {
            if self.rng.next() < often {
                let n = lo + (self.rng.next() * (hi - lo + 1) as f64) as u16;
                if n > 0 {
                    loot.push((item.to_string(), n.min(hi)));
                }
            }
        }
        if kind.name == GREAT.name {
            items::add_marbles(bag, 500);
        }
        self.give_at_feet(bag, &loot, 0, spot);
        Ok(Struck { damage, hp: 0, loot: Some(loot) })
    }

    /// `user`, at `at`, catches frog `id`: into `bag` with it.
    pub fn catch(&mut self, user: &str, at: (f64, f64, f64), id: u32, bag: &mut Bag) -> R<()> {
        let w = self.wild.as_mut().ok_or("nothing_there")?;
        w.vitals.get(user).filter(|v| v.hp > 0.0).ok_or("not_in_world")?;
        let i = w
            .foes
            .iter()
            .position(|f| f.id == id && f.kind.name == FROG.name)
            .ok_or("nothing_there")?;
        let f = &w.foes[i];
        if (f.x - at.0).hypot(f.y - at.1) > ARM + f.kind.radius || (f.z - at.2).abs() > 2.5 {
            return Err("out_of_reach");
        }
        if items::add(bag, "frog", 1) > 0 {
            return Err("bag_full");
        }
        w.foes.remove(i);
        self.events.push(Event::FoeGone(id, false));
        Ok(())
    }

    /// Let a frog go at cell `p`, or as near as it can sit.
    pub(super) fn free_frog(&mut self, p: Pos) -> R<u32> {
        let spots = (-1..=1).flat_map(|y| (-1..=1).map(move |x| (x, y)));
        let mut spots: Vec<(i32, i32)> = spots.collect();
        spots.sort_by_key(|(x, y)| x.abs() + y.abs());
        for (dx, dy) in spots {
            let (x, y) = ((p.0 + dx) as f64, (p.1 + dy) as f64);
            if let Some(g) = self.terrain.ground(x, y, p.2 as f64) {
                if let Some(id) = self.put_foe_at(&FROG, x, y, g) {
                    return Ok(id);
                }
            }
        }
        Err("no_room_to_drop")
    }

    /// `user` eats one `item` from `bag`. Their health after.
    pub fn eat(&mut self, user: &str, item: &str, bag: &mut Bag) -> R<u32> {
        let gives = items::food(item).ok_or("not_food")?;
        let w = self.wild.as_mut().ok_or("not_hungry")?;
        let v = w.vitals.get_mut(user).filter(|v| v.hp > 0.0).ok_or("not_in_world")?;
        if v.hp >= HEALTH as f64 {
            return Err("not_hungry");
        }
        if !items::take(bag, item, 1) {
            return Err("none_left");
        }
        v.hp = (v.hp + gives as f64).min(HEALTH as f64);
        v.said = v.hp.ceil() as u32;
        self.events.push(Event::Health(user.to_string(), v.said, false));
        Ok(v.said)
    }

    /// Fell the tree whose trunk `p` is in, all of it, whatever height it's
    /// cut at: there's no time to take it block by block. What wood doesn't
    /// fit the bag is left in a sack where it stood; its crown drops a few
    /// sticks.
    pub(super) fn fell(&mut self, p: Pos, bag: &mut Bag) -> R<()> {
        if items::room_for(bag, "wood") == 0 {
            return Err("bag_full");
        }
        let tree = |s: &Self, z: i32| s.terrain.get(p.0, p.1, z).is_some_and(terrain::is_tree);
        let mut base = p.2;
        while tree(self, base - 1) {
            base -= 1;
        }
        let mut n = 0;
        while tree(self, base + n) {
            self.set_block(0, (p.0, p.1, base + n), AIR);
            n += 1;
        }
        self.leaf_sticks(12, bag);
        let at = (p.0 as f64, p.1 as f64, base as f64);
        self.give_at_feet(bag, &[("wood".to_string(), n as u16)], 0, at);
        Ok(())
    }

    /// Sticks among `n` leaves cut down: one in six. They're lost if there's
    /// no room.
    pub(super) fn leaf_sticks(&mut self, n: usize, bag: &mut Bag) {
        for _ in 0..n {
            if self.rng.next() < 1.0 / 6.0 {
                items::add(bag, "stick", 1);
            }
        }
    }
}
