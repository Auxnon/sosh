//! Golems: helpers somebody made (`recipes`, the `golem_*` items). One
//! placed from a bag wakes where it's put and belongs to whoever put it
//! there. It follows them or waits, holds things in its own pockets, takes
//! the other end of heavy furniture when called (`Sim::call_helper`) and
//! can be packed up again once its pockets are empty.
//!
//! What it's made of decides the rest (`KINDS`). Clay and grass with no
//! rune in it is the cheapest and the least use: now and then its mind
//! wanders, and it stops, or lets go of what it's carrying.
//!
//! One that's following goes where its owner goes, pocket rooms and other
//! universes included (`take_golems`, `put_golems`; the caller carries them
//! across). In the wilderness the animals go for golems as they do people.
//! One that falls leaves everything it held and most of what it was made
//! of: each part is lost one time in ten.

use super::*;

/// Most awake in one universe, for each owner.
pub const EACH: usize = 3;
/// How much of what one was made of is left when it falls.
const KEEPS: f64 = 0.9;
/// Further than this from its owner, it turns up beside them.
const LOST: f64 = 22.0;
/// So does one that hasn't got near them in this long.
const LOST_MS: i64 = 6_000;
/// How close it follows.
const HEEL: f64 = 1.8;

#[derive(Debug, PartialEq)]
pub struct GolemKind {
    /// The item it's woken from and packs into.
    pub item: &'static str,
    pub name: &'static str,
    pub hp: u32,
    pub slots: usize,
    /// Tiles a second. A player walks 4.2 (the client's AV_SPEED): this much
    /// and a hair over keeps at their heels.
    speed: f64,
    /// Its mind wanders.
    dim: bool,
}

pub const KINDS: &[GolemKind] = &[
    GolemKind { item: "golem_clay", name: "Clod", hp: 40, slots: 2, speed: 4.4, dim: true },
    GolemKind { item: "golem_porcelain", name: "Bisque", hp: 60, slots: 6, speed: 4.4, dim: false },
    GolemKind { item: "golem_stone", name: "Cairn", hp: 180, slots: 4, speed: 4.8, dim: false },
    GolemKind { item: "golem_metal", name: "Anvil", hp: 260, slots: 8, speed: 5.4, dim: false },
];

impl GolemKind {
    pub(super) fn speed(&self) -> f64 {
        self.speed
    }
}

pub fn kind(item: &str) -> Option<&'static GolemKind> {
    KINDS.iter().find(|k| k.item == item)
}

pub struct Golem {
    pub kind: &'static GolemKind,
    /// Whose, by name.
    pub owner: String,
    pub slots: Vec<Slot>,
    pub hp: u32,
    pub follow: bool,
    /// When its mind next wanders, and until when it's away.
    slip_ms: Option<i64>,
    away_until_ms: i64,
    /// Since when it's been too far behind.
    behind_ms: Option<i64>,
}

/// A golem put away: saved with its universe, or between two of them.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Packed {
    pub kind: String,
    pub owner: String,
    pub slots: Vec<Slot>,
    pub hp: u32,
    pub follow: bool,
    #[serde(default)]
    pub at: (f64, f64, f64),
    #[serde(default)]
    pub pen: Option<u32>,
}

/// What an animal knows a golem by, among the people.
pub(super) fn prey(id: u32) -> String {
    format!("golem:{id}")
}

pub(super) fn of_prey(prey: &str) -> Option<u32> {
    prey.strip_prefix("golem:")?.parse().ok()
}

/// Where an owner stands: the pocket room they're in, if any; whether
/// they're aboard something a golem can't walk on; feet in the world.
#[derive(Clone, Copy)]
pub(super) struct Lead {
    pen: Option<u32>,
    aboard: bool,
    at: (f64, f64, f64),
}

impl Sim {
    /// Connection `user` is `name`, whose golems it leads.
    pub fn keeper(&mut self, user: &str, name: &str) {
        self.keepers.insert(user.to_string(), name.to_string());
    }

    pub fn keeper_name(&self, user: &str) -> Option<&str> {
        self.keepers.get(user).map(String::as_str)
    }

    /// Is `name` here, on any connection?
    pub fn has_keeper(&self, name: &str) -> bool {
        self.keepers.values().any(|n| n == name)
    }

    fn golem_index(&self, id: u32) -> R<usize> {
        self.helpers
            .iter()
            .position(|h| h.id == id && h.golem.is_some())
            .ok_or("no_such_golem")
    }

    /// Whose golem `id` is, if it's one.
    pub fn golem_owner(&self, id: u32) -> Option<&str> {
        let g = self.helpers.iter().find(|h| h.id == id)?.golem.as_ref()?;
        Some(&g.owner)
    }

    /// Golem `id`, if it's `name`'s and within reach of `at`.
    fn my_golem(&self, name: &str, at: (f64, f64, f64), id: u32) -> R<usize> {
        let i = self.golem_index(id)?;
        let h = &self.helpers[i];
        if h.golem.as_ref().is_some_and(|g| g.owner != name) {
            return Err("not_yours");
        }
        if dist(at, (h.x, h.y, h.z)) > REACH {
            return Err("out_of_reach");
        }
        Ok(i)
    }

    fn add_golem(&mut self, p: Packed, at: (f64, f64, f64), pen: Option<u32>) -> Option<u32> {
        let kind = kind(&p.kind)?;
        let id = self.new_id();
        let mut slots = p.slots;
        // never fewer than it has things in
        slots.resize(kind.slots.max(slots.len()), None);
        self.helpers.push(Helper {
            id,
            name: kind.name,
            x: at.0,
            y: at.1,
            z: at.2,
            vz: 0.0,
            heading: 0.0,
            home: at,
            task: Task::Idle,
            task_ms: 0,
            sent: None,
            pen,
            golem: Some(Golem {
                kind,
                owner: p.owner,
                slots,
                hp: p.hp.clamp(1, kind.hp),
                follow: p.follow,
                slip_ms: None,
                away_until_ms: 0,
                behind_ms: None,
            }),
        });
        self.events.push(Event::Helper(id));
        Some(id)
    }

    /// `name` sets golem `item` from `bag` down at cell `p` of frame `on`,
    /// and it wakes, following them.
    pub fn wake_golem(&mut self, name: &str, on: u32, p: Pos, item: &str, bag: &mut Bag) -> R<u32> {
        let k = kind(item).ok_or("cannot_place")?;
        let pen = self.pocket(on).map(|_| on);
        if on != 0 && pen.is_none() {
            return Err("golems_need_ground");
        }
        if !self.free(on, p) {
            return Err("occupied");
        }
        let at = self
            .world_of(on, (p.0 as f64, p.1 as f64, p.2 as f64))
            .ok_or("edge_of_the_world")?;
        if !self.walkable_npc(pen, at.0, at.1, at.2) {
            return Err("golems_need_ground");
        }
        let mine = |h: &&Helper| h.golem.as_ref().is_some_and(|g| g.owner == name);
        if self.helpers.iter().filter(mine).count() >= EACH {
            return Err("too_many_golems");
        }
        if !items::take(bag, item, 1) {
            return Err("none_left");
        }
        let packed = Packed {
            kind: k.item.to_string(),
            owner: name.to_string(),
            slots: Vec::new(),
            hp: k.hp,
            follow: true,
            at,
            pen,
        };
        self.add_golem(packed, at, pen).ok_or("cannot_place")
    }

    /// `name` tells golem `id` to follow them, or wait where it is.
    pub fn bid_golem(&mut self, name: &str, at: (f64, f64, f64), id: u32, follow: bool) -> R<()> {
        let i = self.my_golem(name, at, id)?;
        if let Some(g) = self.helpers[i].golem.as_mut() {
            g.follow = follow;
            g.behind_ms = None;
        }
        self.events.push(Event::Helper(id));
        Ok(())
    }

    /// `name` packs golem `id`, its pockets empty, into `bag`.
    pub fn pack_golem(&mut self, name: &str, at: (f64, f64, f64), id: u32, bag: &mut Bag) -> R<()> {
        let i = self.my_golem(name, at, id)?;
        let Some(g) = self.helpers[i].golem.as_ref() else {
            return Err("no_such_golem");
        };
        // or a hurt one would come out whole
        if g.hp < g.kind.hp {
            return Err("golem_hurt");
        }
        if g.slots.iter().any(Option::is_some) {
            return Err("not_empty");
        }
        if !matches!(self.helpers[i].task, Task::Idle | Task::Home) {
            return Err("busy");
        }
        if items::add(bag, g.kind.item, 1) > 0 {
            return Err("bag_full");
        }
        self.helpers.remove(i);
        self.events.push(Event::HelperGone(id, false));
        Ok(())
    }

    /// `bag[slot]` into golem `id`'s pockets, or (`out`) its pocket `slot`
    /// into `bag`.
    pub fn golem_pocket(
        &mut self,
        name: &str,
        at: (f64, f64, f64),
        id: u32,
        bag: &mut Bag,
        slot: usize,
        out: bool,
    ) -> R<()> {
        let i = self.my_golem(name, at, id)?;
        let Some(g) = self.helpers[i].golem.as_mut() else {
            return Err("no_such_golem");
        };
        let moved = if out {
            items::shift(&mut g.slots, slot, bag)
        } else {
            items::shift(bag, slot, &mut g.slots)
        };
        if !moved {
            return Err("no_room");
        }
        self.events.push(Event::Helper(id));
        Ok(())
    }

    /// Golem `i` lets go of whatever it has hold of.
    fn golem_lets_go(&mut self, i: usize) {
        let id = self.helpers[i].id;
        if let Task::Carry(fid) = self.helpers[i].task {
            if self.furniture.get(&fid).is_some_and(|f| f.grips.contains(&Grip::Helper(id))) {
                self.drop_near(fid);
            }
        }
        self.helpers[i].task = Task::Idle;
    }

    /// The golems following `name`, who has left: gone from here, for
    /// `put_golems` where they went.
    pub fn take_golems(&mut self, name: &str) -> Vec<Packed> {
        let going: Vec<u32> = self
            .helpers
            .iter()
            .filter(|h| h.golem.as_ref().is_some_and(|g| g.follow && g.owner == name))
            .map(|h| h.id)
            .collect();
        let mut out = Vec::new();
        for id in going {
            let Ok(i) = self.golem_index(id) else {
                continue;
            };
            self.golem_lets_go(i);
            out.extend(pack(&self.helpers.remove(i)));
            self.events.push(Event::HelperGone(id, false));
        }
        out
    }

    /// Golems come in with their owner, who stands at `at`.
    pub fn put_golems(&mut self, golems: Vec<Packed>, at: (f64, f64, f64)) {
        for (n, mut p) in golems.into_iter().enumerate() {
            // out of the wilderness, they mend
            if self.wild.is_none() {
                p.hp = u32::MAX;
            }
            let spot = self.beside(at, n);
            self.add_golem(p, spot, None);
        }
    }

    /// `name` died in the wilderness: their golems put down what they were
    /// carrying for them, or it would be a way to keep it.
    pub fn golems_unload(&mut self, name: &str) {
        for i in 0..self.helpers.len() {
            let h = &mut self.helpers[i];
            let at = (h.x, h.y, h.z);
            let Some(g) = h.golem.as_mut().filter(|g| g.follow && g.owner == name) else {
                continue;
            };
            let load: Vec<(String, u16)> =
                g.slots.iter_mut().filter_map(Option::take).map(|s| (s.item, s.n)).collect();
            let id = h.id;
            if !load.is_empty() {
                self.give_at_feet(&mut Vec::new(), &load, 0, at);
                self.events.push(Event::Helper(id));
            }
        }
    }

    pub(super) fn packed_golems(&self) -> Vec<Packed> {
        self.helpers.iter().filter_map(pack).collect()
    }

    pub(super) fn restore_golems(&mut self, golems: Vec<Packed>) {
        for p in golems {
            let pen = p.pen.filter(|&s| self.pocket(s).is_some());
            let at = p.at;
            self.add_golem(p, at, pen);
        }
    }

    /// Somewhere to stand by `at`, in the world: the `n`th to ask.
    fn beside(&self, at: (f64, f64, f64), n: usize) -> (f64, f64, f64) {
        for k in 0..8 {
            let a = (n * 3 + k) as f64 * std::f64::consts::FRAC_PI_4;
            let (x, y) = (at.0 + a.cos() * HEEL, at.1 + a.sin() * HEEL);
            if self.terrain.walkable(x, y, at.2) {
                return (x, y, self.terrain.ground(x, y, at.2).unwrap_or(at.2));
            }
        }
        at
    }

    /// Where every owner here is standing.
    pub(super) fn leads(&self, players: &[Walker], feet: &[(String, f64, f64, f64)]) -> HashMap<String, Lead> {
        let mut out = HashMap::new();
        for (w, f) in players.iter().zip(feet) {
            if let Some(name) = self.keepers.get(&w.id) {
                let pen = self.pocket(w.on).map(|_| w.on);
                let aboard = w.on != 0 && pen.is_none();
                out.insert(name.clone(), Lead { pen, aboard, at: (f.1, f.2, f.3) });
            }
        }
        out
    }

    /// A golem's tick, before what any helper does. True if that's all it
    /// does this time.
    pub(super) fn step_golem(&mut self, i: usize, now_ms: i64, dt: f64, leads: &HashMap<String, Lead>) -> bool {
        let h = &self.helpers[i];
        let Some(g) = h.golem.as_ref() else {
            return false;
        };
        let (kind, follow, slip, away) = (g.kind, g.follow, g.slip_ms, g.away_until_ms);
        let lead = leads.get(&g.owner).copied();
        let (pos, pen, task, id) = ((h.x, h.y, h.z), h.pen, h.task, h.id);
        // it has no home but where it is
        self.helpers[i].home = pos;
        if task == Task::Home {
            self.helpers[i].task = Task::Idle;
        }

        if kind.dim {
            if slip.is_none_or(|t| now_ms >= t) {
                let next = now_ms + 20_000 + (self.rng.next() * 30_000.0) as i64;
                let pause = 2_000 + (self.rng.next() * 3_000.0) as i64;
                if slip.is_some() && (follow || task != Task::Idle) {
                    if matches!(task, Task::Carry(_)) {
                        self.golem_lets_go(i);
                    }
                    self.golem_mut(i).away_until_ms = now_ms + pause;
                }
                self.golem_mut(i).slip_ms = Some(next);
            }
            if now_ms < away {
                return true;
            }
        }
        if !matches!(task, Task::Idle | Task::Home) {
            return false;
        }
        let Some(lead) = lead.filter(|l| follow && !l.aboard) else {
            return true;
        };
        let (dx, dy) = (lead.at.0 - pos.0, lead.at.1 - pos.1);
        let d = dx.hypot(dy);
        // each at its own distance, so they don't stand in one another
        let heel = HEEL + (id % 3) as f64 * 0.7;
        let near = d <= heel + 2.0 && (lead.at.2 - pos.2).abs() < 2.5;
        let since = self.golem_mut(i).behind_ms;
        let behind = if near { None } else { Some(since.unwrap_or(now_ms)) };
        self.golem_mut(i).behind_ms = behind;
        if lead.pen != pen || d > LOST || behind.is_some_and(|t| now_ms - t > LOST_MS) {
            let to = if lead.pen.is_some() { lead.at } else { self.beside(lead.at, id as usize) };
            let h = &mut self.helpers[i];
            (h.x, h.y, h.z) = to;
            h.vz = 0.0;
            h.pen = lead.pen;
            self.golem_mut(i).behind_ms = None;
            return true;
        }
        if d > heel {
            self.walk_helper(i, lead.at.0, lead.at.1, kind.speed, dt);
        }
        true
    }

    fn golem_mut(&mut self, i: usize) -> &mut Golem {
        self.helpers[i].golem.as_mut().expect("asked of a golem")
    }

    /// An animal's blow lands on golem `id`.
    pub(super) fn hurt_golem(&mut self, id: u32, hit: u32) {
        let Ok(i) = self.golem_index(id) else {
            return;
        };
        let g = self.golem_mut(i);
        g.hp = g.hp.saturating_sub(hit);
        if g.hp > 0 {
            self.events.push(Event::Helper(id));
            return;
        }
        self.golem_lets_go(i);
        let h = self.helpers.remove(i);
        let at = (h.x, h.y, h.z);
        let g = h.golem.expect("it's a golem");
        let mut left: Vec<(String, u16)> = g.slots.into_iter().flatten().map(|s| (s.item, s.n)).collect();
        for &(item, n) in recipes::making(g.kind.item).map_or(&[][..], |s| s.inputs) {
            let n = (0..n).filter(|_| self.rng.next() < KEEPS).count() as u16;
            if n > 0 {
                left.push((item.to_string(), n));
            }
        }
        self.give_at_feet(&mut Vec::new(), &left, 0, at);
        self.events.push(Event::HelperGone(id, true));
    }

    /// The golems an animal might go for, as `step_wild` has people.
    pub(super) fn golem_feet(&self) -> Vec<(String, f64, f64, f64)> {
        self.helpers
            .iter()
            .filter(|h| h.golem.is_some() && h.pen.is_none())
            .map(|h| (prey(h.id), h.x, h.y, h.z))
            .collect()
    }
}

fn pack(h: &Helper) -> Option<Packed> {
    let g = h.golem.as_ref()?;
    Some(Packed {
        kind: g.kind.item.to_string(),
        owner: g.owner.clone(),
        slots: g.slots.clone(),
        hp: g.hp,
        follow: g.follow,
        at: (h.x, h.y, h.z),
        pen: h.pen,
    })
}
