//! Shared main-thread review session. WebAssembly and Swift use the same ABI.
//! No filesystem, network or deletion APIs here. Commit only after host success.
mod analysis;

use analysis::{analyze, group, Features};
use std::cell::RefCell;
use std::collections::BTreeMap;

const PENDING: u32 = 0;
const KEEP: u32 = 1;
const BIN: u32 = 2;
const DONE: u32 = 3;

#[derive(Default)]
struct Item {
    features: Option<Features>,
    locked: bool,
    burst: u32,
    series: u32,
    score: u32,
    best: bool,
    state: u32,
}

#[derive(Default)]
struct Session {
    items: Vec<Item>,
    undo: Vec<Vec<(usize, u32)>>,
}

impl Session {
    fn prepare(&mut self) {
        // Explicit PhotoKit burst IDs take precedence over visual similarity.
        let mut bursts: BTreeMap<u32, Vec<usize>> = BTreeMap::new();
        let photos = self
            .items
            .iter()
            .map(|i| if i.burst == 0 { i.features } else { None })
            .collect::<Vec<_>>();
        let mut last = 0;
        for (idx, (series, score, best)) in group(&photos).into_iter().enumerate() {
            let item = &mut self.items[idx];
            item.series = series;
            item.score = score;
            item.best = best;
            last = last.max(series);
            if item.burst != 0 && item.features.is_some() {
                bursts.entry(item.burst).or_default().push(idx);
            }
        }
        for members in bursts.values() {
            let ranks = group(
                &members
                    .iter()
                    .map(|&i| self.items[i].features)
                    .collect::<Vec<_>>(),
            );
            last += 1;
            let mut first = members[0];
            for (&idx, (_, score, _)) in members.iter().zip(ranks) {
                self.items[idx].score = score;
                if members.len() >= 2 {
                    self.items[idx].series = last;
                }
                if score > self.items[first].score {
                    first = idx;
                }
            }
            self.items[first].best = members.len() >= 2;
        }
    }

    fn change(&mut self, actions: Vec<(usize, u32)>) -> u32 {
        if actions.is_empty()
            || actions.iter().any(|&(i, state)| {
                !matches!(state, KEEP | BIN)
                    || self
                        .items
                        .get(i)
                        .is_none_or(|item| item.state == DONE || (state == BIN && item.locked))
            })
        {
            return 0;
        }
        let mut undo = Vec::new();
        for (i, state) in actions {
            if state != self.items[i].state {
                undo.push((i, self.items[i].state));
                self.items[i].state = state;
            }
        }
        if undo.is_empty() {
            return 0;
        }
        self.undo.push(undo);
        1
    }

    fn choose(&mut self, index: usize) -> u32 {
        let Some(chosen) = self.items.get(index) else {
            return 0;
        };
        if chosen.series == 0 || chosen.state != PENDING {
            return 0;
        }
        // Never overwrite explicit decisions or move protected assets to the bin.
        let moves = self
            .items
            .iter()
            .enumerate()
            .filter(|(_, item)| item.series == chosen.series && item.state == PENDING)
            .map(|(i, item)| (i, if i == index || item.locked { KEEP } else { BIN }))
            .collect();
        self.change(moves)
    }

    fn commit(&mut self) {
        for item in &mut self.items {
            if item.state == BIN {
                item.state = DONE;
            }
        }
        self.undo.clear();
    }
}

thread_local! {
    static SESSION: RefCell<Session> = RefCell::default();
    static PIXELS: RefCell<[u8; 96 * 96 * 4]> = const { RefCell::new([0; 96 * 96 * 4]) };
}

#[no_mangle]
pub extern "C" fn kad_reset() {
    SESSION.with_borrow_mut(|s| *s = Session::default());
}
#[no_mangle]
pub extern "C" fn kad_pixels() -> *mut u8 {
    PIXELS.with_borrow_mut(|p| p.as_mut_ptr())
}
#[no_mangle]
pub extern "C" fn kad_add(image: u32, locked: u32, burst: u32) {
    let features = (image != 0).then(|| PIXELS.with_borrow(|p| analyze(p)));
    SESSION.with_borrow_mut(|s| {
        s.items.push(Item {
            features,
            locked: locked != 0,
            burst,
            ..Item::default()
        })
    });
}
#[no_mangle]
pub extern "C" fn kad_prepare() {
    SESSION.with_borrow_mut(Session::prepare);
}
#[no_mangle]
pub extern "C" fn kad_state(index: u32) -> u32 {
    SESSION.with_borrow(|s| s.items.get(index as usize).map_or(DONE, |i| i.state))
}
#[no_mangle]
pub extern "C" fn kad_group(index: u32) -> u32 {
    SESSION.with_borrow(|s| s.items.get(index as usize).map_or(0, |i| i.series))
}
#[no_mangle]
pub extern "C" fn kad_score(index: u32) -> u32 {
    SESSION.with_borrow(|s| s.items.get(index as usize).map_or(0, |i| i.score))
}
#[no_mangle]
pub extern "C" fn kad_best(index: u32) -> u32 {
    SESSION.with_borrow(|s| s.items.get(index as usize).is_some_and(|i| i.best) as u32)
}
#[no_mangle]
pub extern "C" fn kad_current() -> u32 {
    SESSION.with_borrow(|s| {
        s.items
            .iter()
            .position(|i| i.state == PENDING)
            .unwrap_or(s.items.len()) as u32
    })
}
#[no_mangle]
pub extern "C" fn kad_mark(index: u32, state: u32) -> u32 {
    SESSION.with_borrow_mut(|s| s.change(vec![(index as usize, state)]))
}
#[no_mangle]
pub extern "C" fn kad_choose(index: u32) -> u32 {
    SESSION.with_borrow_mut(|s| s.choose(index as usize))
}
#[no_mangle]
pub extern "C" fn kad_can_undo() -> u32 {
    SESSION.with_borrow(|s| (!s.undo.is_empty()) as u32)
}
#[no_mangle]
pub extern "C" fn kad_undo() {
    SESSION.with_borrow_mut(|s| {
        if let Some(changes) = s.undo.pop() {
            for (i, previous) in changes {
                s.items[i].state = previous;
            }
        }
    });
}
#[no_mangle]
pub extern "C" fn kad_commit() {
    SESSION.with_borrow_mut(Session::commit);
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_invalid_changes_and_stale_undo() {
        kad_reset();
        kad_add(0, 0, 0);
        kad_add(0, 1, 0);
        assert_eq!(kad_mark(1, BIN), 0);
        assert_eq!(kad_mark(2, BIN), 0);
        assert_eq!(kad_mark(0, DONE), 0);
        assert_eq!(kad_mark(0, BIN), 1);
        assert_eq!(kad_current(), 1);
        assert_eq!(kad_mark(0, KEEP), 1);
        kad_undo();
        assert_eq!(kad_state(0), BIN);
        kad_commit();
        kad_undo();
        assert_eq!(kad_state(0), DONE);
        assert_eq!(kad_mark(0, KEEP), 0);
        assert_eq!(kad_can_undo(), 0);
    }
    #[test]
    fn burst_is_one_undoable_action_and_respects_protection() {
        kad_reset();
        for i in 0..5 {
            kad_add(1, u32::from(i == 3), if i < 4 { 42 } else { 23 });
        }
        kad_prepare();
        assert_eq!((0..4).map(kad_best_rust).sum::<u32>(), 1);
        assert_eq!(kad_group(4), 0);
        kad_mark(0, KEEP);
        assert_eq!(kad_choose(1), 1);
        assert_eq!(
            [kad_state(0), kad_state(1), kad_state(2), kad_state(3)],
            [KEEP, KEEP, BIN, KEEP]
        );
        assert_eq!(kad_current(), 4);
        kad_undo();
        assert_eq!(kad_current(), 1);
        assert_eq!(kad_state(0), KEEP);
        assert_eq!(kad_state(2), PENDING);
    }
    fn kad_best_rust(index: u32) -> u32 {
        kad_best(index)
    }
}
