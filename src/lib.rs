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
    day: u32,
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
        // Never join images across day boundaries. Day zero is a manual batch.
        // Within each day a PhotoKit burst takes precedence over similarity.
        let mut buckets: BTreeMap<(u32, u32), Vec<usize>> = BTreeMap::new();
        for (idx, item) in self.items.iter_mut().enumerate() {
            if let Some(features) = &item.features {
                item.score = features.quality().round() as u32;
                buckets.entry((item.day, item.burst)).or_default().push(idx);
            }
        }
        let mut last = 0;
        for ((_, burst), members) in buckets {
            if members.len() < 2 {
                continue;
            }
            if burst != 0 {
                last += 1;
                let mut best = members[0];
                for idx in members {
                    self.items[idx].series = last;
                    if self.items[idx].features.unwrap().quality()
                        > self.items[best].features.unwrap().quality()
                    {
                        best = idx;
                    }
                }
                self.items[best].best = true;
                continue;
            }
            let photos: Vec<_> = members.iter().map(|&i| self.items[i].features).collect();
            let offset = last;
            for (idx, (series, _, best)) in members.into_iter().zip(group(&photos)) {
                if series != 0 {
                    self.items[idx].series = offset + series;
                    self.items[idx].best = best;
                    last = last.max(offset + series);
                }
            }
        }
    }

    fn pair(&mut self, a: usize, b: usize, keep: u32) -> u32 {
        let eligible = |i| {
            self.items.get(i).is_some_and(|item: &Item| {
                item.state == PENDING
                    && item.features.is_some()
                    && !item.locked
                    && (item.series == 0
                        || !self.items.iter().enumerate().any(|(j, other)| {
                            i != j && other.series == item.series && other.state == PENDING
                        }))
            })
        };
        if a == b
            || !(1..=3).contains(&keep)
            || !eligible(a)
            || !eligible(b)
            || self.items[a].day != self.items[b].day
        {
            return 0;
        }
        let decision = |bit| if keep & bit != 0 { KEEP } else { BIN };
        self.change(vec![(a, decision(1)), (b, decision(2))])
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
    kad_add_day(image, locked, burst, 0)
}
#[no_mangle]
pub extern "C" fn kad_add_day(image: u32, locked: u32, burst: u32, day: u32) {
    let features = (image != 0).then(|| PIXELS.with_borrow(|p| analyze(p)));
    SESSION.with_borrow_mut(|s| {
        s.items.push(Item {
            features,
            locked: locked != 0,
            burst,
            day,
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
fn metric(index: u32, f: impl FnOnce(&Features) -> f32) -> u32 {
    SESSION.with_borrow(|s| {
        s.items
            .get(index as usize)
            .and_then(|item| item.features.as_ref())
            .map_or(0, |x| f(x).round() as u32)
    })
}
#[no_mangle]
pub extern "C" fn kad_focus(index: u32) -> u32 {
    metric(index, |x| x.focus)
}
#[no_mangle]
pub extern "C" fn kad_light(index: u32) -> u32 {
    metric(index, |x| x.light)
}
#[no_mangle]
pub extern "C" fn kad_analyzed(index: u32) -> u32 {
    SESSION.with_borrow(|s| {
        s.items
            .get(index as usize)
            .is_some_and(|item| item.features.is_some()) as u32
    })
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
pub extern "C" fn kad_pair(first: u32, second: u32, keep: u32) -> u32 {
    SESSION.with_borrow_mut(|s| s.pair(first as usize, second as usize, keep))
}
/// Web shuffle mode only. Roll the transition into the last decision, so one
/// undo restores the exact state before the last swipe of the previous pass.
#[no_mangle]
pub extern "C" fn kad_cycle_kept() -> u32 {
    SESSION.with_borrow_mut(|s| {
        if s.items.iter().any(|i| i.state == PENDING)
            || s.items.iter().filter(|i| i.state == KEEP).count() < 2
        {
            return 0;
        }
        let Some(mut boundary) = s.undo.pop() else {
            return 0;
        };
        for (i, item) in s.items.iter_mut().enumerate() {
            if item.state == KEEP {
                if !boundary.iter().any(|&(j, _)| i == j) {
                    boundary.push((i, KEEP));
                }
                item.state = PENDING;
            }
        }
        // Bound history to the boundary decision plus the new pass.
        s.undo.clear();
        s.undo.push(boundary);
        1
    })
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

    #[test]
    fn shuffle_cycles_keep_the_bin_and_undo_across_the_boundary() {
        kad_reset();
        for _ in 0..4 {
            kad_add(0, 0, 0);
        }
        kad_mark(0, BIN);
        kad_commit();
        kad_mark(1, BIN);
        kad_mark(2, KEEP);
        assert_eq!(kad_cycle_kept(), 0);
        kad_mark(3, KEEP);
        assert_eq!(kad_cycle_kept(), 1);
        assert_eq!([kad_state(0), kad_state(1)], [DONE, BIN]);
        assert_eq!([kad_state(2), kad_state(3)], [PENDING, PENDING]);
        kad_mark(3, BIN);
        kad_undo();
        kad_undo();
        assert_eq!([kad_state(2), kad_state(3)], [KEEP, PENDING]);
        assert_eq!(kad_can_undo(), 0);
        kad_mark(3, BIN);
        assert_eq!(kad_cycle_kept(), 0);
    }

    #[test]
    fn identical_photos_and_bursts_never_merge_across_days() {
        kad_reset();
        for day in [1, 2] {
            for burst in [0, 7, 0, 7] {
                kad_add_day(1, 0, burst, day);
            }
        }
        kad_prepare();
        let groups = std::array::from_fn(|i| kad_group(i as u32));
        assert_eq!(groups, [1, 2, 1, 2, 3, 4, 3, 4]);
        assert_eq!((0..8).map(kad_best_rust).sum::<u32>(), 4);
        assert_eq!(kad_choose(1), 1);
        assert_eq!(
            [kad_state(1), kad_state(3), kad_state(5)],
            [KEEP, BIN, PENDING]
        );
    }

    #[test]
    fn pairs_require_two_available_single_photos_of_one_day_and_undo_together() {
        kad_reset();
        for (image, locked, burst, day) in [
            (1, 0, 1, 1),
            (1, 0, 2, 1),
            (1, 0, 1, 2),
            (1, 1, 3, 1),
            (0, 0, 0, 1),
            (1, 0, 4, 1),
            (1, 0, 4, 1),
        ] {
            kad_add_day(image, locked, burst, day);
        }
        kad_prepare();
        assert_eq!(
            [kad_analyzed(0), kad_analyzed(4), kad_analyzed(9)],
            [1, 0, 0]
        );
        for invalid in [0, 2, 3, 4, 5, 6, 7] {
            assert_eq!(kad_pair(0, invalid, 1), 0);
        }
        assert_eq!(kad_pair(0, 1, 0), 0);
        assert_eq!(kad_pair(0, 1, 4), 0);
        assert_eq!(kad_can_undo(), 0);
        for (mask, expected) in [(1, [KEEP, BIN]), (2, [BIN, KEEP]), (3, [KEEP, KEEP])] {
            assert_eq!(kad_pair(0, 1, mask), 1);
            assert_eq!([kad_state(0), kad_state(1)], expected);
            assert_eq!(kad_pair(0, 1, 3), 0);
            kad_undo();
            assert_eq!([kad_state(0), kad_state(1)], [PENDING, PENDING]);
        }
    }
}
