//! Which phones are plugged in and what to do about each, without touching USB.
//!
//! [`crate::host`] feeds this what happens on the ports, what the user asks and what the links
//! report, and carries out the [`Action`]s it gets back. The decisions are kept apart from the
//! USB calls so that they can be tested: every sequence in the tests below runs without a phone.

use crate::{
    host::{Event, PhoneState, Policy},
    link::State,
};
use std::{
    collections::HashMap,
    hash::Hash,
    time::{Duration, Instant},
};

/// A phone asked to switch is given this long to come back as an accessory.
const BACK_WITHIN: Duration = Duration::from_secs(8);
/// A request the phone did not take is made again after this long.
const RETRY_AFTER: Duration = Duration::from_secs(2);
/// A link that closes usually means the phone was unplugged, which the port says a moment later.
/// Only a phone still there after this long is opened again. A link that keeps closing is opened
/// again after longer and longer, for as long as the phone is plugged in: opening it sends the
/// phone nothing it has to act on, and a cable that fails for a while is not a reason to stop for
/// good.
const REOPEN_AFTER: [Duration; 6] = [
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
    Duration::from_secs(15),
    Duration::from_secs(30),
];
/// A phone is asked to switch this many times within [`TRIES_WITHIN`], then left alone until the
/// user asks: the request makes the phone leave the bus, and one that keeps coming back in its
/// normal mode is not made to for ever.
const TRIES: usize = 3;
const TRIES_WITHIN: Duration = Duration::from_secs(30);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action<I> {
    /// Ask this phone to come back as an accessory.
    Switch(I),
    /// Open the link to this phone, which is in accessory mode.
    Open(I),
    /// Tell this phone to drop its tunnel and close its link.
    Close(I),
    /// Report this to whoever shows the phones.
    Tell(Event),
}

/// How a link ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum End {
    /// The accessory never opened.
    Unopened,
    /// The cable failed, or the phone was unplugged.
    Closed,
    /// It was told to stop.
    Stopped,
}

/// A phone in its normal USB mode.
struct Phone {
    key: String,
    name: String,
    /// When to ask it again, after a request it did not take.
    retry_at: Option<Instant>,
}

/// A phone in accessory mode.
struct Accessory {
    key: String,
    name: String,
    link: Link,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Link {
    /// Not shared with.
    None,
    Open,
    /// Told to stop, not closed yet. `reopen`: the user asked to share again in the meantime.
    Closing { reopen: bool },
    /// Closed on its own while the phone is still there: opened again at that time.
    RetryAt(Instant),
}

pub struct Ports<I> {
    policy: Policy,
    phones: HashMap<I, Phone>,
    accessories: HashMap<I, Accessory>,
    /// The name each phone gave in its normal mode, kept for when it comes back as an accessory.
    names: HashMap<String, String>,
    /// Phones asked to switch and not back yet, with the time they have.
    awaited: HashMap<String, Instant>,
    /// When each phone was asked to switch lately.
    tried: HashMap<String, Vec<Instant>>,
    /// How many times in a row the link to each phone closed without having shared.
    closed: HashMap<String, usize>,
}

fn tell<I>(key: &str, name: &str, state: PhoneState) -> Action<I> {
    Action::Tell(Event::Phone { key: key.to_owned(), name: name.to_owned(), state })
}

impl<I: Copy + Eq + Hash> Ports<I> {
    pub fn new(policy: Policy) -> Self {
        Self { policy, phones: HashMap::new(), accessories: HashMap::new(), names: HashMap::new(), awaited: HashMap::new(), tried: HashMap::new(), closed: HashMap::new() }
    }

    /// Whether this phone may be asked to switch once more without the user asking. Counts it.
    fn may_try(&mut self, key: &str, now: Instant) -> bool {
        let tried = self.tried.entry(key.to_owned()).or_default();
        tried.retain(|at| now.duration_since(*at) < TRIES_WITHIN);
        if tried.len() >= TRIES {
            return false;
        }
        tried.push(now);
        true
    }

    /// A device appeared on a port: a phone in its normal mode, or one in accessory mode.
    pub fn plugged(&mut self, id: I, key: String, name: String, accessory: bool, now: Instant) -> Vec<Action<I>> {
        let mut actions = Vec::new();
        if accessory {
            let name = self.names.get(&key).cloned().unwrap_or(name);
            self.awaited.remove(&key);
            // A phone can already be in accessory mode when this program starts. It is shared
            // with on the same condition as any other: the user said yes.
            let link = if self.policy.allows(&key) {
                actions.push(Action::Open(id));
                actions.push(tell(&key, &name, PhoneState::Asking));
                Link::Open
            } else {
                actions.push(tell(&key, &name, PhoneState::Found));
                Link::None
            };
            self.accessories.insert(id, Accessory { key, name, link });
        } else {
            self.names.insert(key.clone(), name.clone());
            if self.policy.allows(&key) && self.may_try(&key, now) {
                self.awaited.insert(key.clone(), now + BACK_WITHIN);
                actions.push(Action::Switch(id));
                actions.push(tell(&key, &name, PhoneState::Asking));
            } else {
                actions.push(tell(&key, &name, PhoneState::Found));
            }
            self.phones.insert(id, Phone { key, name, retry_at: None });
        }
        actions
    }

    /// A device left its port.
    pub fn unplugged(&mut self, id: I, now: Instant) -> Vec<Action<I>> {
        let mut actions = Vec::new();
        if let Some(accessory) = self.accessories.remove(&id) {
            if matches!(accessory.link, Link::Open | Link::Closing { .. }) {
                actions.push(Action::Close(id));
            }
            self.closed.remove(&accessory.key);
            actions.push(tell(&accessory.key, &accessory.name, PhoneState::Gone));
        }
        if let Some(phone) = self.phones.remove(&id) {
            // A phone that was just asked to switch leaves to come back as an accessory, and may
            // already be back.
            let expected_back = self.awaited.get(&phone.key).is_some_and(|until| now < *until);
            let back = self.accessories.values().any(|accessory| accessory.key == phone.key);
            if !expected_back && !back {
                self.awaited.remove(&phone.key);
                actions.push(tell(&phone.key, &phone.name, PhoneState::Gone));
            }
        }
        actions
    }

    /// The user said yes for this phone: share with it from now on, starting now if it is there.
    pub fn allow(&mut self, key: &str, now: Instant) -> Vec<Action<I>> {
        if let Policy::Only(keys) = &mut self.policy {
            keys.insert(key.to_owned());
        }
        // The user asked: what was tried before no longer counts.
        self.tried.insert(key.to_owned(), vec![now]);
        self.closed.remove(key);
        let mut actions = Vec::new();
        for (id, phone) in self.phones.iter_mut().filter(|(_, phone)| phone.key == key) {
            phone.retry_at = None;
            self.awaited.insert(key.to_owned(), now + BACK_WITHIN);
            actions.push(Action::Switch(*id));
            actions.push(tell(key, &phone.name, PhoneState::Asking));
        }
        for (id, accessory) in self.accessories.iter_mut().filter(|(_, accessory)| accessory.key == key) {
            match accessory.link {
                Link::None | Link::RetryAt(_) => {
                    accessory.link = Link::Open;
                    actions.push(Action::Open(*id));
                    actions.push(tell(key, &accessory.name, PhoneState::Asking));
                }
                // Its link is closing: it is opened again once that is done.
                Link::Closing { .. } => accessory.link = Link::Closing { reopen: true },
                Link::Open => {}
            }
        }
        actions
    }

    /// The user said no for this phone: stop sharing with it and do not start again.
    pub fn forget(&mut self, key: &str) -> Vec<Action<I>> {
        if let Policy::Only(keys) = &mut self.policy {
            keys.remove(key);
        }
        let mut actions = Vec::new();
        for (id, accessory) in self.accessories.iter_mut().filter(|(_, accessory)| accessory.key == key) {
            match accessory.link {
                // The phone is shown as found once its link has closed.
                Link::Open => {
                    accessory.link = Link::Closing { reopen: false };
                    actions.push(Action::Close(*id));
                }
                Link::Closing { .. } => accessory.link = Link::Closing { reopen: false },
                Link::RetryAt(_) => {
                    accessory.link = Link::None;
                    actions.push(tell(key, &accessory.name, PhoneState::Found));
                }
                Link::None => {}
            }
        }
        for phone in self.phones.values_mut().filter(|phone| phone.key == key) {
            phone.retry_at = None;
            actions.push(tell(key, &phone.name, PhoneState::Found));
        }
        actions
    }

    /// The phone did not take the request to switch.
    pub fn switch_failed(&mut self, id: I, now: Instant) -> Vec<Action<I>> {
        if let Some(phone) = self.phones.get_mut(&id) {
            self.awaited.remove(&phone.key);
            phone.retry_at = Some(now + RETRY_AFTER);
        }
        Vec::new()
    }

    /// The link to this phone says where it stands.
    pub fn link_state(&mut self, id: I, state: State) -> Vec<Action<I>> {
        let Some(accessory) = self.accessories.get(&id) else {
            return Vec::new();
        };
        // A link that is closing has nothing more to say.
        if accessory.link != Link::Open {
            return Vec::new();
        }
        let state = match state {
            State::Waiting => PhoneState::Waiting,
            State::Sharing { app } => {
                self.tried.remove(&accessory.key);
                self.closed.remove(&accessory.key);
                PhoneState::Sharing { app }
            }
        };
        vec![tell(&accessory.key, &accessory.name, state)]
    }

    /// The link to this phone is over.
    pub fn link_ended(&mut self, id: I, end: End, now: Instant) -> Vec<Action<I>> {
        // An unplugged phone was reported as gone when it left.
        let Some(accessory) = self.accessories.get_mut(&id) else {
            return Vec::new();
        };
        match (accessory.link, end) {
            // No link was open: a report that comes late.
            (Link::None | Link::RetryAt(_), _) => Vec::new(),
            (Link::Closing { reopen: true }, _) => {
                accessory.link = Link::Open;
                vec![Action::Open(id), tell(&accessory.key, &accessory.name, PhoneState::Asking)]
            }
            (Link::Closing { reopen: false }, _) | (Link::Open, End::Stopped) => {
                accessory.link = Link::None;
                vec![tell(&accessory.key, &accessory.name, PhoneState::Found)]
            }
            (Link::Open, End::Closed | End::Unopened) => {
                let closed = self.closed.entry(accessory.key.clone()).or_default();
                let wait = REOPEN_AFTER[(*closed).min(REOPEN_AFTER.len() - 1)];
                *closed += 1;
                accessory.link = Link::RetryAt(now + wait);
                // The first time, the phone was most likely unplugged, which the port says in a
                // moment. A link that closed again is shown for what it is: not shared with yet.
                if *closed > 1 { vec![tell(&accessory.key, &accessory.name, PhoneState::Asking)] } else { Vec::new() }
            }
        }
    }

    /// When [`Self::tick`] has something to do next, if ever.
    pub fn deadline(&self) -> Option<Instant> {
        let awaited = self.awaited.values().copied();
        let phones = self.phones.values().filter_map(|phone| phone.retry_at);
        let accessories = self.accessories.values().filter_map(|accessory| match accessory.link {
            Link::RetryAt(at) => Some(at),
            _ => None,
        });
        awaited.chain(phones).chain(accessories).min()
    }

    /// Time passed: what was waiting for `now` is done. Nothing is left that is due.
    pub fn tick(&mut self, now: Instant) -> Vec<Action<I>> {
        let mut actions = Vec::new();

        // Phones asked to switch that did not come back in time.
        let overdue: Vec<String> = self.awaited.iter().filter(|(_, until)| **until <= now).map(|(key, _)| key.clone()).collect();
        for key in overdue {
            self.awaited.remove(&key);
            if self.accessories.values().any(|accessory| accessory.key == key) {
                continue;
            }
            match self.phones.values_mut().find(|phone| phone.key == key) {
                // Still there in its normal mode: the request was lost, like one it did not take.
                Some(phone) => phone.retry_at = Some(now),
                None => {
                    let name = self.names.get(&key).cloned().unwrap_or_default();
                    actions.push(tell(&key, &name, PhoneState::Gone));
                }
            }
        }

        let due: Vec<I> = self.phones.iter().filter(|(_, phone)| phone.retry_at.is_some_and(|at| at <= now)).map(|(id, _)| *id).collect();
        for id in due {
            let Some(phone) = self.phones.get_mut(&id) else { continue };
            phone.retry_at = None;
            let (key, name) = (phone.key.clone(), phone.name.clone());
            // Forgotten in the meantime: it was shown as found then.
            if !self.policy.allows(&key) {
                continue;
            }
            if self.may_try(&key, now) {
                self.awaited.insert(key.clone(), now + BACK_WITHIN);
                actions.push(Action::Switch(id));
                actions.push(tell(&key, &name, PhoneState::Asking));
            } else {
                actions.push(tell(&key, &name, PhoneState::Found));
            }
        }

        let due: Vec<I> = self.accessories.iter().filter(|(_, accessory)| matches!(accessory.link, Link::RetryAt(at) if at <= now)).map(|(id, _)| *id).collect();
        for id in due {
            let Some(accessory) = self.accessories.get(&id) else { continue };
            let (key, name) = (accessory.key.clone(), accessory.name.clone());
            let again = self.policy.allows(&key);
            let Some(accessory) = self.accessories.get_mut(&id) else { continue };
            if again {
                accessory.link = Link::Open;
                actions.push(Action::Open(id));
                actions.push(tell(&key, &name, PhoneState::Asking));
            } else {
                accessory.link = Link::None;
                actions.push(tell(&key, &name, PhoneState::Found));
            }
        }
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    const PHONE: u32 = 1;
    const ACCESSORY: u32 = 2;

    fn nobody() -> Ports<u32> {
        Ports::new(Policy::Only(HashSet::new()))
    }

    fn only(key: &str) -> Ports<u32> {
        Ports::new(Policy::Only(HashSet::from([key.to_owned()])))
    }

    fn said(state: PhoneState) -> Action<u32> {
        tell("K", "Pixel", state)
    }

    fn sharing() -> State {
        State::Sharing { app: "0.1.0".into() }
    }

    fn plug(ports: &mut Ports<u32>, id: u32, accessory: bool, now: Instant) -> Vec<Action<u32>> {
        ports.plugged(id, "K".into(), "Pixel".into(), accessory, now)
    }

    /// A phone the user said yes to, from the plug to the tunnel.
    fn shared(ports: &mut Ports<u32>, now: Instant) {
        plug(ports, PHONE, false, now);
        ports.unplugged(PHONE, now);
        plug(ports, ACCESSORY, true, now);
        ports.link_state(ACCESSORY, sharing());
    }

    #[test]
    fn a_phone_nobody_said_yes_to_is_only_reported() {
        let now = Instant::now();
        let mut ports = nobody();
        assert_eq!(plug(&mut ports, PHONE, false, now), vec![said(PhoneState::Found)]);
        assert_eq!(ports.deadline(), None);
        assert_eq!(ports.unplugged(PHONE, now), vec![said(PhoneState::Gone)]);
    }

    #[test]
    fn saying_yes_takes_a_phone_all_the_way_to_sharing() {
        let now = Instant::now();
        let mut ports = nobody();
        plug(&mut ports, PHONE, false, now);
        assert_eq!(ports.allow("K", now), vec![Action::Switch(PHONE), said(PhoneState::Asking)]);
        // It leaves the bus to come back as an accessory: not gone.
        assert_eq!(ports.unplugged(PHONE, now), vec![]);
        assert_eq!(plug(&mut ports, ACCESSORY, true, now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
        assert_eq!(ports.link_state(ACCESSORY, State::Waiting), vec![said(PhoneState::Waiting)]);
        assert_eq!(ports.link_state(ACCESSORY, sharing()), vec![said(PhoneState::Sharing { app: "0.1.0".into() })]);
        assert_eq!(ports.deadline(), None);
    }

    #[test]
    fn a_phone_already_said_yes_to_is_shared_with_as_soon_as_plugged() {
        let now = Instant::now();
        let mut ports = only("K");
        assert_eq!(plug(&mut ports, PHONE, false, now), vec![Action::Switch(PHONE), said(PhoneState::Asking)]);
    }

    #[test]
    fn unplugging_is_reported_once_and_closes_the_link() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        assert_eq!(ports.unplugged(ACCESSORY, now), vec![Action::Close(ACCESSORY), said(PhoneState::Gone)]);
        // What its link says afterwards is not passed on: the phone would come back as a ghost.
        assert_eq!(ports.link_state(ACCESSORY, State::Waiting), vec![]);
        assert_eq!(ports.link_ended(ACCESSORY, End::Closed, now), vec![]);
        assert_eq!(ports.deadline(), None);
    }

    #[test]
    fn a_link_that_closes_just_before_the_unplugging_shows_nothing_in_between() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        assert_eq!(ports.link_ended(ACCESSORY, End::Closed, now), vec![]);
        assert_eq!(ports.unplugged(ACCESSORY, now + Duration::from_millis(50)), vec![said(PhoneState::Gone)]);
        assert_eq!(ports.tick(now + REOPEN_AFTER[0]), vec![]);
    }

    #[test]
    fn a_link_that_closes_with_the_phone_still_there_is_opened_again() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        assert_eq!(ports.link_ended(ACCESSORY, End::Closed, now), vec![]);
        assert_eq!(ports.deadline(), Some(now + REOPEN_AFTER[0]));
        assert_eq!(ports.tick(now + REOPEN_AFTER[0]), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
        assert_eq!(ports.deadline(), None);
    }

    #[test]
    fn a_link_that_keeps_closing_is_opened_again_less_and_less_often_and_for_ever() {
        let start = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, start);
        ports.unplugged(PHONE, start);
        plug(&mut ports, ACCESSORY, true, start);
        let mut now = start;
        let mut waits = Vec::new();
        for round in 0..40 {
            let end = if round % 2 == 0 { End::Unopened } else { End::Closed };
            // After the first time, the phone is shown as not shared with yet while it waits.
            let shown = if round == 0 { vec![] } else { vec![said(PhoneState::Asking)] };
            assert_eq!(ports.link_ended(ACCESSORY, end, now), shown, "round {round}");
            let next = ports.deadline().expect("it is opened again");
            waits.push(next - now);
            now = next;
            assert_eq!(ports.tick(now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)], "round {round}");
            assert_eq!(ports.deadline(), None);
        }
        assert_eq!(waits[..REOPEN_AFTER.len()], REOPEN_AFTER);
        assert!(waits[REOPEN_AFTER.len()..].iter().all(|wait| *wait == REOPEN_AFTER[REOPEN_AFTER.len() - 1]));
        // The user asks: it is opened at once, and the waits start short again.
        ports.link_ended(ACCESSORY, End::Closed, now);
        assert_eq!(ports.allow("K", now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
        assert_eq!(ports.link_ended(ACCESSORY, End::Closed, now), vec![]);
        assert_eq!(ports.deadline(), Some(now + REOPEN_AFTER[0]));
    }

    #[test]
    fn a_link_that_shared_starts_over_with_the_short_wait() {
        let start = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, start);
        let mut now = start;
        for round in 0..20 {
            assert_eq!(ports.link_ended(ACCESSORY, End::Closed, now), vec![], "round {round}");
            assert_eq!(ports.deadline(), Some(now + REOPEN_AFTER[0]), "round {round}");
            now += REOPEN_AFTER[0];
            assert_eq!(ports.tick(now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
            assert_eq!(ports.link_state(ACCESSORY, sharing()), vec![said(PhoneState::Sharing { app: "0.1.0".into() })]);
        }
    }

    #[test]
    fn a_link_that_waits_to_be_opened_again_is_dropped_with_a_no() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        ports.link_ended(ACCESSORY, End::Closed, now);
        assert_eq!(ports.forget("K"), vec![said(PhoneState::Found)]);
        assert_eq!(ports.deadline(), None);
        assert_eq!(ports.tick(now + REOPEN_AFTER[0]), vec![]);
    }

    #[test]
    fn a_request_the_phone_does_not_take_is_made_again() {
        let now = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, now);
        assert_eq!(ports.switch_failed(PHONE, now), vec![]);
        assert_eq!(ports.deadline(), Some(now + RETRY_AFTER));
        assert_eq!(ports.tick(now + RETRY_AFTER), vec![Action::Switch(PHONE), said(PhoneState::Asking)]);
    }

    #[test]
    fn a_phone_that_stays_in_its_normal_mode_is_asked_again_then_left_alone() {
        let start = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, start);
        let mut asked = 1;
        let mut last = Vec::new();
        while let Some(deadline) = ports.deadline() {
            last = ports.tick(deadline);
            if last.contains(&Action::Switch(PHONE)) {
                asked += 1;
            }
            assert!(asked <= TRIES, "asked {asked} times");
        }
        assert_eq!(asked, TRIES);
        assert_eq!(last, vec![said(PhoneState::Found)]);
    }

    #[test]
    fn a_phone_that_never_comes_back_is_gone() {
        let now = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, now);
        assert_eq!(ports.unplugged(PHONE, now + Duration::from_secs(1)), vec![]);
        assert_eq!(ports.deadline(), Some(now + BACK_WITHIN));
        assert_eq!(ports.tick(now + BACK_WITHIN), vec![said(PhoneState::Gone)]);
        assert_eq!(ports.deadline(), None);
    }

    #[test]
    fn a_phone_that_keeps_leaving_accessory_mode_is_not_asked_for_ever() {
        let start = Instant::now();
        let mut ports = only("K");
        let mut asked = 0;
        for round in 0..6u64 {
            let now = start + Duration::from_secs(round * 2);
            let actions = plug(&mut ports, PHONE, false, now);
            if !actions.contains(&Action::Switch(PHONE)) {
                assert_eq!(actions, vec![said(PhoneState::Found)]);
                break;
            }
            asked += 1;
            ports.unplugged(PHONE, now);
            plug(&mut ports, ACCESSORY, true, now);
            // Something sends it back to its normal mode before its app speaks.
            ports.unplugged(ACCESSORY, now);
        }
        assert_eq!(asked, TRIES);
        // Later, it is tried again.
        ports.unplugged(PHONE, start + Duration::from_secs(20));
        let later = start + Duration::from_secs(60);
        assert_eq!(plug(&mut ports, PHONE, false, later), vec![Action::Switch(PHONE), said(PhoneState::Asking)]);
    }

    #[test]
    fn a_phone_that_shares_is_not_held_back_the_next_times() {
        let start = Instant::now();
        let mut ports = only("K");
        for round in 0..8u64 {
            let now = start + Duration::from_secs(round);
            assert!(plug(&mut ports, PHONE, false, now).contains(&Action::Switch(PHONE)), "round {round}");
            ports.unplugged(PHONE, now);
            plug(&mut ports, ACCESSORY, true, now);
            ports.link_state(ACCESSORY, sharing());
            ports.unplugged(ACCESSORY, now);
        }
    }

    #[test]
    fn saying_no_closes_the_link_and_shows_the_phone_as_found() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        assert_eq!(ports.forget("K"), vec![Action::Close(ACCESSORY)]);
        // Nothing its link still says is passed on.
        assert_eq!(ports.link_state(ACCESSORY, State::Waiting), vec![]);
        assert_eq!(ports.link_ended(ACCESSORY, End::Stopped, now), vec![said(PhoneState::Found)]);
        assert_eq!(ports.deadline(), None);
        // Plugged in again later, it is not shared with.
        ports.unplugged(ACCESSORY, now);
        assert_eq!(plug(&mut ports, PHONE, false, now), vec![said(PhoneState::Found)]);
    }

    #[test]
    fn saying_yes_again_shares_without_replugging() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        ports.forget("K");
        ports.link_ended(ACCESSORY, End::Stopped, now);
        assert_eq!(ports.allow("K", now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
    }

    #[test]
    fn saying_yes_while_the_link_closes_opens_it_again_afterwards() {
        let now = Instant::now();
        let mut ports = only("K");
        shared(&mut ports, now);
        ports.forget("K");
        assert_eq!(ports.allow("K", now), vec![]);
        assert_eq!(ports.link_ended(ACCESSORY, End::Stopped, now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
        // And no again before it closed: it stays closed.
        ports.forget("K");
        ports.allow("K", now);
        ports.forget("K");
        assert_eq!(ports.link_ended(ACCESSORY, End::Stopped, now), vec![said(PhoneState::Found)]);
    }

    #[test]
    fn a_phone_already_in_accessory_mode_is_shared_with_only_after_a_yes() {
        let now = Instant::now();
        let mut ports = nobody();
        assert_eq!(plug(&mut ports, ACCESSORY, true, now), vec![said(PhoneState::Found)]);
        assert_eq!(ports.allow("K", now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);

        let mut ports = only("K");
        assert_eq!(plug(&mut ports, ACCESSORY, true, now), vec![Action::Open(ACCESSORY), said(PhoneState::Asking)]);
    }

    #[test]
    fn the_accessory_seen_before_the_phone_left_does_not_make_it_gone() {
        let now = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, now);
        plug(&mut ports, ACCESSORY, true, now);
        assert_eq!(ports.unplugged(PHONE, now), vec![]);
    }

    #[test]
    fn everyone_is_shared_with_when_no_list_is_given() {
        let now = Instant::now();
        let mut ports: Ports<u32> = Ports::new(Policy::Everyone);
        assert_eq!(plug(&mut ports, PHONE, false, now), vec![Action::Switch(PHONE), said(PhoneState::Asking)]);
    }

    #[test]
    fn two_phones_do_not_get_mixed_up() {
        let now = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, now);
        assert_eq!(ports.plugged(7, "Other".into(), "Galaxy".into(), false, now), vec![tell("Other", "Galaxy", PhoneState::Found)]);
        assert_eq!(ports.unplugged(7, now), vec![tell("Other", "Galaxy", PhoneState::Gone)]);
        assert_eq!(ports.forget("Other"), vec![]);
    }

    #[test]
    fn nothing_is_left_due_after_a_tick() {
        let start = Instant::now();
        let mut ports = only("K");
        plug(&mut ports, PHONE, false, start);
        ports.switch_failed(PHONE, start);
        let mut now = start;
        for _ in 0..50 {
            let Some(deadline) = ports.deadline() else { return };
            assert!(deadline > now, "a deadline in the past would spin");
            now = deadline;
            ports.tick(now);
        }
        panic!("still something to do after 50 ticks");
    }

    #[derive(Clone, Copy, PartialEq)]
    enum Mode {
        Unplugged,
        Normal(u32),
        Accessory(u32),
    }

    const KEYS: [&str; 2] = ["A", "B"];

    /// Two phones and everything that can happen to them, in any order, with what the rest of
    /// the program would do in answer: the tasks of `host.rs` and the list the user sees.
    struct Walk {
        ports: Ports<u32>,
        now: Instant,
        random: u64,
        last_id: u32,
        modes: [Mode; 2],
        allowed: [bool; 2],
        /// Requests to switch that nothing has answered yet.
        asked: HashSet<u32>,
        /// Links that are running, and those among them that were told to stop.
        open: HashSet<u32>,
        closing: HashSet<u32>,
        /// What the user sees, as the Mac app keeps it.
        shown: HashMap<String, PhoneState>,
    }

    impl Walk {
        fn new(seed: u64) -> Self {
            Self {
                ports: nobody(),
                now: Instant::now(),
                random: seed.wrapping_mul(0x9e37_79b9_7f4a_7c15) | 1,
                last_id: 0,
                modes: [Mode::Unplugged; 2],
                allowed: [false; 2],
                asked: HashSet::new(),
                open: HashSet::new(),
                closing: HashSet::new(),
                shown: HashMap::new(),
            }
        }

        fn pick(&mut self, below: u64) -> u64 {
            self.random ^= self.random << 13;
            self.random ^= self.random >> 7;
            self.random ^= self.random << 17;
            self.random % below
        }

        fn new_id(&mut self) -> u32 {
            self.last_id += 1;
            self.last_id
        }

        fn phone_of(&self, id: u32) -> Option<usize> {
            self.modes.iter().position(|mode| matches!(mode, Mode::Normal(i) | Mode::Accessory(i) if *i == id))
        }

        /// Does what `host.rs` does with the actions, and checks that each one makes sense.
        fn apply(&mut self, actions: Vec<Action<u32>>) {
            for action in actions {
                match action {
                    Action::Switch(id) => {
                        let phone = self.phone_of(id).expect("a request to a phone that is there");
                        assert!(matches!(self.modes[phone], Mode::Normal(_)), "a request to switch, to an accessory");
                        assert!(self.allowed[phone], "a phone was sent a request before its user said yes");
                        self.asked.insert(id);
                    }
                    Action::Open(id) => {
                        let phone = self.phone_of(id).expect("a link to a phone that is there");
                        assert!(matches!(self.modes[phone], Mode::Accessory(_)), "a link to a phone in its normal mode");
                        assert!(self.allowed[phone], "a link was opened before the user said yes");
                        assert!(self.open.insert(id), "a second link to the same phone");
                    }
                    Action::Close(id) => {
                        assert!(self.open.contains(&id), "a link that is not open was told to stop");
                        self.closing.insert(id);
                    }
                    Action::Tell(Event::Phone { key, state, .. }) => {
                        if state == PhoneState::Gone {
                            self.shown.remove(&key);
                        } else {
                            self.shown.insert(key, state);
                        }
                    }
                    Action::Tell(Event::Traffic { .. }) => unreachable!(),
                }
            }
        }

        fn unplug(&mut self, phone: usize, id: u32) {
            self.modes[phone] = Mode::Unplugged;
            self.asked.remove(&id);
            let actions = self.ports.unplugged(id, self.now);
            self.apply(actions);
            assert!(!self.open.contains(&id) || self.closing.contains(&id), "the link of an unplugged phone was left running");
        }

        fn pass(&mut self, time: Duration) {
            self.now += time;
            if self.ports.deadline().is_some_and(|deadline| deadline <= self.now) {
                let actions = self.ports.tick(self.now);
                self.apply(actions);
                assert!(self.ports.deadline().is_none_or(|next| next > self.now), "a deadline in the past would spin");
            }
        }

        fn step(&mut self) {
            let phone = self.pick(2) as usize;
            let key = KEYS[phone];
            match self.pick(11) {
                0 | 1 => match self.modes[phone] {
                    Mode::Unplugged => {
                        let id = self.new_id();
                        self.modes[phone] = Mode::Normal(id);
                        let actions = self.ports.plugged(id, key.into(), "Phone".into(), false, self.now);
                        self.apply(actions);
                    }
                    Mode::Normal(id) | Mode::Accessory(id) => self.unplug(phone, id),
                },
                // The phone does as asked and comes back as an accessory. The port may say so
                // before it says that the phone left.
                2 | 3 => {
                    if let Mode::Normal(id) = self.modes[phone] {
                        if self.asked.remove(&id) {
                            let accessory = self.new_id();
                            if self.pick(4) == 0 {
                                self.modes[phone] = Mode::Accessory(accessory);
                                let actions = self.ports.plugged(accessory, key.into(), "Phone".into(), true, self.now);
                                self.apply(actions);
                                let actions = self.ports.unplugged(id, self.now);
                                self.apply(actions);
                            } else {
                                let actions = self.ports.unplugged(id, self.now);
                                self.apply(actions);
                                self.modes[phone] = Mode::Accessory(accessory);
                                let actions = self.ports.plugged(accessory, key.into(), "Phone".into(), true, self.now);
                                self.apply(actions);
                            }
                        }
                    }
                }
                4 => {
                    if let Mode::Normal(id) = self.modes[phone] {
                        if self.asked.remove(&id) {
                            let actions = self.ports.switch_failed(id, self.now);
                            self.apply(actions);
                        }
                    }
                }
                5 => {
                    self.allowed[phone] = true;
                    let actions = self.ports.allow(key, self.now);
                    self.apply(actions);
                }
                6 => {
                    self.allowed[phone] = false;
                    let actions = self.ports.forget(key);
                    self.apply(actions);
                }
                7 => {
                    if let Mode::Accessory(id) = self.modes[phone] {
                        if self.open.contains(&id) {
                            let state = if self.pick(2) == 0 { State::Waiting } else { sharing() };
                            let actions = self.ports.link_state(id, state);
                            self.apply(actions);
                        }
                    }
                }
                // A link ends: because it was told to, or on its own.
                8 => {
                    if let Some(id) = self.open.iter().copied().min() {
                        self.open.remove(&id);
                        let end = if self.closing.remove(&id) {
                            End::Stopped
                        } else if self.pick(2) == 0 {
                            End::Closed
                        } else {
                            End::Unopened
                        };
                        let actions = self.ports.link_ended(id, end, self.now);
                        self.apply(actions);
                    }
                }
                _ => {
                    let time = Duration::from_millis(self.pick(3000));
                    self.pass(time);
                }
            }
        }

        /// Lets everything that is under way come to its end: links told to stop do stop,
        /// requests nobody answers time out.
        fn settle(&mut self) {
            for _ in 0..200 {
                for id in self.closing.drain().collect::<Vec<_>>() {
                    self.open.remove(&id);
                    let actions = self.ports.link_ended(id, End::Stopped, self.now);
                    self.apply(actions);
                }
                match self.ports.deadline() {
                    Some(deadline) => self.pass(deadline.saturating_duration_since(self.now)),
                    None if self.closing.is_empty() => return,
                    None => {}
                }
            }
            panic!("it never comes to rest");
        }

        /// At rest, what the user sees is what is true.
        fn check(&self) {
            for (phone, key) in KEYS.iter().enumerate() {
                let shown = self.shown.get(*key);
                match self.modes[phone] {
                    Mode::Unplugged => assert_eq!(shown, None, "{key} left and is still shown"),
                    Mode::Accessory(id) if self.open.contains(&id) => {
                        assert!(self.allowed[phone], "{key} is shared with after a no");
                        assert!(matches!(shown, Some(PhoneState::Asking | PhoneState::Waiting | PhoneState::Sharing { .. })), "{key} has a link and is shown as {shown:?}");
                    }
                    Mode::Normal(_) | Mode::Accessory(_) => assert_eq!(shown, Some(&PhoneState::Found), "{key} is plugged in with no link"),
                }
            }
        }
    }

    #[test]
    fn whatever_happens_in_whatever_order_the_promises_hold() {
        for seed in 1..=60 {
            let mut walk = Walk::new(seed);
            for round in 0..60 {
                for _ in 0..40 {
                    walk.step();
                }
                walk.settle();
                walk.check();
                // Nothing is due once at rest: the program sleeps until something happens.
                assert_eq!(walk.ports.deadline(), None, "seed {seed}, round {round}");
            }
        }
    }
}
